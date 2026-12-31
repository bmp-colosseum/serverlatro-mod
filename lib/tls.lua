-- An encrypted (TLS) connection for the game socket, using OpenSSL from the mod folder or the system libcurl.
-- A plain library; it knows nothing about the game. transport.lua uses it.
--
-- Technical notes:
-- A verified TLS client for the game socket over LuaJIT FFI, with two backends behind one wrapper API (OpenSSL 3 from the mod folder, or
-- the system libcurl on macOS / Linux). The load log names the one in use. A library, not a module: pure Lua + FFI, no S / F, no G, no
-- SMODS. The bootstrap builds it and hands it to transport.lua as ctx.tls.
--
-- Public API (the contract transport.lua is written against):
--   tls.load(mod_dir, log)            -> handle, info {version, version_num, path, backend, kind} | nil, "cannot load OpenSSL from <path>: <why>"
--                                        (macOS / Linux: "cannot load a TLS backend (tried: ...)")
--   tls.new{ mod_dir, host, port, ca_file, sock, log }
--                                     -> wrapper | nil, err.  `sock` is a connected luasocket-shaped tcp socket already
--                                        in non-blocking mode (settimeout(0)); on failure the caller still owns `sock`.
--   wrapper:handshake()               -> true | false, "wantread"|"wantwrite" | nil, "TLS: <reason>"   (one SSL_connect step)
--   wrapper:send(data, i, j)          -> last_byte_index_sent | nil, err, last_byte_index_sent   (luasocket's contract)
--   wrapper:receive("*l")             -> line | nil, "timeout"|"closed"|"TLS: <why>", partial
--   wrapper:close()                   -- SSL_shutdown, SSL_free, SSL_CTX_free, sock:close; idempotent; ffi.gc backstop
--   tls.is_ip_literal(host), tls.describe_error(verify_code, openssl_text), tls.lib_paths(mod_dir, osname),
--   tls.backend_list(mod_dir, osname) (the list of backends to try, in order), tls.curl_describe, tls.curl_url,
--   tls.curl_io_error, tls.curl_connect_error, tls.io_error(code, text), tls.send_result(ret, code, i, text), tls.take_line(buf),
--   tls.map_ssl_error(code)
--
-- `log` is an injected { info = fn, warn = fn } (missing fields are no-ops); this file never requires a logger. Verification is not
-- optional: SSL_VERIFY_PEER always, chain against ca_file or the bundled isrg-roots.pem, hostname via SSL_set1_host (DNS names, with SNI)
-- or X509_VERIFY_PARAM_set1_ip_asc (IP literals, no SNI). TLS 1.2 or newer. ASCII only.
--

local M = {}

-- ---------------------------------------------------------------------------------------------------------------
-- Pure helpers (no ffi, no network): covered by test/tls_spec.lua without OpenSSL
-- ---------------------------------------------------------------------------------------------------------------

M.SSL_ERROR = {
	NONE = 0, SSL = 1, WANT_READ = 2, WANT_WRITE = 3, WANT_X509_LOOKUP = 4, SYSCALL = 5, ZERO_RETURN = 6,
	WANT_CONNECT = 7, WANT_ACCEPT = 8,
}

-- true for an IPv4 dotted quad or anything containing ':' (an IPv6 literal). DNS names never contain ':'.
function M.is_ip_literal(host)
	if type(host) ~= "string" or host == "" then return false end
	if host:find(":", 1, true) then return true end
	local a, b, c, d = host:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then return false end
	for _, p in ipairs({ a, b, c, d }) do
		if tonumber(p) > 255 then return false end
	end
	return true
end

local VERIFY_TEXT = {
	[10] = "TLS: certificate has expired",
	[9] = "TLS: certificate is not yet valid (check your clock)",
	[62] = "TLS: hostname mismatch",
	[64] = "TLS: hostname mismatch", -- X509_V_ERR_IP_ADDRESS_MISMATCH: the same failure for an IP-literal host
	[20] = "TLS: unable to get local issuer certificate",
}

-- X509 verify result code -> the line shown on screen and logged. 0 (verified) -> nil. Unknown codes use OpenSSL's own
-- text when the caller has it (X509_verify_cert_error_string), else the number.
function M.describe_error(code, text)
	if code == nil or code == 0 then return nil end
	local known = VERIFY_TEXT[code]
	if known then return known end
	if type(text) == "string" and text ~= "" then return "TLS: " .. text end
	return "TLS: certificate verification failed (code " .. tostring(code) .. ")"
end

-- SSL_get_error() code -> "wantread" | "wantwrite" | "timeout" | "closed" | "tls" | "error" (handshake driver states).
function M.map_ssl_error(code)
	local E = M.SSL_ERROR
	if code == E.WANT_READ then return "wantread" end
	if code == E.WANT_WRITE then return "wantwrite" end
	if code == E.WANT_X509_LOOKUP or code == E.WANT_CONNECT or code == E.WANT_ACCEPT then return "timeout" end
	if code == E.ZERO_RETURN or code == E.SYSCALL then return "closed" end
	if code == E.SSL then return "tls" end
	return "error"
end

-- After a failed SSL_read / SSL_write: the luasocket-style error string. WANT_READ / WANT_WRITE are "timeout" (nothing
-- to do right now, retry next frame); SYSCALL / ZERO_RETURN (reset, EOF, close_notify) are "closed"; anything else is
-- a protocol failure with OpenSSL's text.
function M.io_error(code, text)
	local E = M.SSL_ERROR
	if code == E.WANT_READ or code == E.WANT_WRITE or code == E.WANT_X509_LOOKUP
		or code == E.WANT_CONNECT or code == E.WANT_ACCEPT then
		return "timeout"
	end
	if code == E.SYSCALL or code == E.ZERO_RETURN then return "closed" end
	if type(text) == "string" and text ~= "" then return "TLS: " .. text end
	return "TLS: error " .. tostring(code)
end

-- luasocket send(data, i, j) result from one SSL_write: ret > 0 bytes were taken starting at byte i, so the answer is
-- the index of the last byte sent; otherwise (nil, err, last byte sent so far = i - 1).
function M.send_result(ret, code, i, text)
	i = i or 1
	if ret > 0 then return i - 1 + ret end
	return nil, M.io_error(code, text), i - 1
end

-- Split one line off the front of buf: line (no trailing CR or LF), rest | nil when buf holds no complete line yet.
function M.take_line(buf)
	local nl = buf:find("\n", 1, true)
	if not nl then return nil end
	local line = buf:sub(1, nl - 1)
	if line:sub(-1) == "\r" then line = line:sub(1, -2) end
	return line, buf:sub(nl + 1)
end

-- true when the path has bytes >= 0x80: on Windows ffi.load (LoadLibraryExA) and io.open (ANSI fopen) cannot be trusted
-- with it (a user name with non-ASCII characters in the mod folder path).
function M.needs_wide(path)
	return type(path) == "string" and path:find("[\128-\255]") ~= nil
end

-- UTF-8 string -> list of UTF-16 code units (surrogate pairs above U+FFFF); malformed bytes become U+FFFD.
function M.utf8_to_utf16(s)
	local out, i, n = {}, 1, #s
	while i <= n do
		local c = s:byte(i)
		local cp, len
		if c < 0x80 then cp, len = c, 1
		elseif c >= 0xC2 and c < 0xE0 then cp, len = c % 0x20, 2
		elseif c >= 0xE0 and c < 0xF0 then cp, len = c % 0x10, 3
		elseif c >= 0xF0 and c < 0xF5 then cp, len = c % 0x08, 4
		else cp, len = 0xFFFD, 1 end
		if len > 1 then
			for k = 1, len - 1 do
				local b = s:byte(i + k)
				if b and b >= 0x80 and b < 0xC0 then
					cp = cp * 0x40 + (b - 0x80)
				else
					cp, len = 0xFFFD, k
					break
				end
			end
		end
		i = i + len
		if cp >= 0x10000 then
			cp = cp - 0x10000
			out[#out + 1] = 0xD800 + math.floor(cp / 0x400)
			out[#out + 1] = 0xDC00 + cp % 0x400
		else
			out[#out + 1] = cp
		end
	end
	return out
end

local function join(dir, name, osname)
	if dir == nil or dir == "" then return name end
	local sep = (osname == "Windows") and "\\" or "/"
	local last = dir:sub(-1)
	if last == "/" or last == "\\" then dir = dir:sub(1, -2) end
	if osname == "Windows" then dir = dir:gsub("/", "\\") end
	return dir .. sep .. name
end

-- Absolute library paths inside <mod_dir>/bin/<platform>/. osname is ffi.os ("Windows", "OSX"). Never a bare name:
-- on macOS a bare libssl resolves to Apple's LibreSSL stub, which aborts.
function M.lib_paths(mod_dir, osname)
	local sub, names
	if osname == "Windows" then
		sub, names = "win-x64", { crypto = "libcrypto-3-x64.dll", ssl = "libssl-3-x64.dll" }
	elseif osname == "OSX" then
		sub, names = "macos", { crypto = "libcrypto.3.dylib", ssl = "libssl.3.dylib" }
	else
		sub, names = "linux", { crypto = "libcrypto.so.3", ssl = "libssl.so.3" }
	end
	local dir = join(join(mod_dir, "bin", osname), sub, osname)
	return { dir = dir, crypto = join(dir, names.crypto, osname), ssl = join(dir, names.ssl, osname),
		pem = join(join(mod_dir, "bin", osname), "isrg-roots.pem", osname) }
end

-- Homebrew's openssl@3 lib folders (Apple Silicon, then Intel): a last-resort OpenSSL on macOS for a machine that happens
-- to have it. Nothing requires it. Never /usr/lib: its libcrypto/libssl are LibreSSL stubs that abort the process.
local MACOS_FALLBACK_DIRS = { "/opt/homebrew/opt/openssl@3/lib", "/usr/local/opt/openssl@3/lib" }

-- The system libcurl: macOS ships /usr/lib/libcurl.4.dylib (Apple TLS, system trust store), Linux has libcurl.so.4.
local CURL_NAMES = {
	OSX = { "/usr/lib/libcurl.4.dylib", "libcurl.4.dylib" },
	Linux = { "libcurl.so.4", "libcurl.so" },
}

-- Ordered backends that load() tries, first one that loads wins. An entry is
--   { kind = "openssl", label = "bundled"|"homebrew", dir, crypto, ssl }  |  { kind = "curl", label = "system", names = {...} }.
--   Windows: the mod's bundled OpenSSL only.
--   macOS:   bundled bin/macos OpenSSL (if the package ever ships one) -> Homebrew OpenSSL -> system libcurl.
--   Linux:   bundled bin/linux OpenSSL -> system libcurl.
-- No entry ever names a libcrypto / libssl under /usr/lib.
function M.backend_list(mod_dir, osname)
	local own = M.lib_paths(mod_dir, osname)
	local backends = { { kind = "openssl", label = "bundled", dir = own.dir, crypto = own.crypto, ssl = own.ssl } }
	-- Homebrew OpenSSL BEFORE the system libcurl: macOS libcurl 8.7.1 (SecureTransport) verifies the server and then
	-- fails the first curl_easy_send with CURLE_SEND_ERROR (seen on macOS), while the OpenSSL path is the one
	-- every Windows player runs. libcurl stays the no-install fallback.
	if osname == "OSX" then
		for _, dir in ipairs(MACOS_FALLBACK_DIRS) do
			backends[#backends + 1] = { kind = "openssl", label = "homebrew", dir = dir,
				crypto = join(dir, "libcrypto.3.dylib", osname), ssl = join(dir, "libssl.3.dylib", osname) }
		end
	end
	if CURL_NAMES[osname] then backends[#backends + 1] = { kind = "curl", label = "system", names = CURL_NAMES[osname] } end
	return backends
end

-- curl_version() text ("libcurl/8.7.1 (SecureTransport) LibreSSL/3.3.6 ...") + origin -> "libcurl 8.7.1 (system)".
function M.curl_describe(vstr, label)
	local ver = type(vstr) == "string" and vstr:match("^libcurl/([%w%.%-]+)") or nil
	return "libcurl " .. (ver or "?") .. " (" .. tostring(label) .. ")"
end

-- "https://host:port" for CURLOPT_URL; an IPv6 literal needs brackets.
function M.curl_url(host, port)
	if host:find(":", 1, true) and host:sub(1, 1) ~= "[" then host = "[" .. host .. "]" end
	return "https://" .. host .. ":" .. tostring(port)
end

-- CURLcode values this backend branches on (curl.h).
M.CURLE = {
	OK = 0, COULDNT_RESOLVE_HOST = 6, COULDNT_CONNECT = 7, OPERATION_TIMEDOUT = 28, SSL_CONNECT_ERROR = 35,
	SSL_PEER_CERTIFICATE_LEGACY = 51, GOT_NOTHING = 52, SEND_ERROR = 55, RECV_ERROR = 56, SSL_CERTPROBLEM = 58,
	PEER_FAILED_VERIFICATION = 60, AGAIN = 81, SSL_CACERT_BADFILE = 77, SSL_ISSUER_ERROR = 83,
}

-- CURLcode from curl_easy_send / curl_easy_recv -> "timeout" (CURLE_AGAIN: nothing to do now, retry next frame) |
-- "closed" (the peer or the socket is gone) | "TLS: libcurl: <why>". `text` is curl_easy_strerror / the error buffer.
function M.curl_io_error(code, text)
	local E = M.CURLE
	if code == E.AGAIN then return "timeout" end
	if code == E.SEND_ERROR or code == E.RECV_ERROR or code == E.GOT_NOTHING then return "closed" end
	if type(text) == "string" and text ~= "" then return "TLS: libcurl: " .. text end
	return "TLS: libcurl: error " .. tostring(code)
end

-- A CURLcode from the connect-only transfer (TCP + TLS handshake) -> the on-screen line. Names the backend and the reason.
function M.curl_connect_error(code, text)
	local E = M.CURLE
	local detail = (type(text) == "string" and text ~= "") and (": " .. text) or ""
	if code == E.PEER_FAILED_VERIFICATION or code == E.SSL_PEER_CERTIFICATE_LEGACY or code == E.SSL_ISSUER_ERROR
		or code == E.SSL_CERTPROBLEM then
		return "TLS: libcurl: certificate verification failed" .. detail
	end
	if code == E.SSL_CACERT_BADFILE then return "TLS: libcurl: cannot use the CA bundle" .. detail end
	if code == E.COULDNT_RESOLVE_HOST then return "TLS: libcurl: cannot resolve the host" .. detail end
	if code == E.COULDNT_CONNECT then return "TLS: libcurl: cannot connect" .. detail end
	if code == E.OPERATION_TIMEDOUT then return "TLS: libcurl: connect / handshake timed out" .. detail end
	if code == E.SSL_CONNECT_ERROR then return "TLS: libcurl: TLS handshake failed" .. detail end
	if detail == "" then detail = ": error " .. tostring(code) end
	return "TLS: libcurl" .. detail
end

local function logger(log)
	log = log or {}
	return { info = log.info or function() end, warn = log.warn or function() end }
end

-- ---------------------------------------------------------------------------------------------------------------
-- OpenSSL binding (lazy: nothing touches ffi until M.load)
-- ---------------------------------------------------------------------------------------------------------------

local CDEF_TYPES = {
	"typedef struct ssl_st SSL;",
	"typedef struct ssl_ctx_st SSL_CTX;",
	"typedef struct ssl_method_st SSL_METHOD;",
	"typedef struct x509_st X509;",
	"typedef struct X509_VERIFY_PARAM_st X509_VERIFY_PARAM;",
}

-- One declaration per entry: another mod in the same process (BalatroMultiplayerAPI) may have declared a name already.
-- LuaJIT accepts a redeclaration silently, even a differing one; the warn path below only fires for a hard cdef error.
local CDEF_FUNCS = {
	"const SSL_METHOD *TLS_client_method(void);",
	"SSL_CTX *SSL_CTX_new(const SSL_METHOD *method);",
	"void SSL_CTX_free(SSL_CTX *ctx);",
	"uint64_t SSL_CTX_set_options(SSL_CTX *ctx, uint64_t options);",
	"int SSL_CTX_load_verify_locations(SSL_CTX *ctx, const char *CAfile, const char *CApath);",
	"void SSL_CTX_set_verify(SSL_CTX *ctx, int mode, void *callback);",
	"long SSL_CTX_ctrl(SSL_CTX *ctx, int cmd, long larg, void *parg);",
	"SSL *SSL_new(SSL_CTX *ctx);",
	"void SSL_free(SSL *ssl);",
	"int SSL_set_fd(SSL *ssl, int fd);",
	"int SSL_connect(SSL *ssl);",
	"int SSL_read(SSL *ssl, void *buf, int num);",
	"int SSL_write(SSL *ssl, const void *buf, int num);",
	"int SSL_shutdown(SSL *ssl);",
	"int SSL_get_error(const SSL *ssl, int ret);",
	"long SSL_ctrl(SSL *ssl, int cmd, long larg, void *parg);",
	"int SSL_set1_host(SSL *ssl, const char *hostname);",
	"X509_VERIFY_PARAM *SSL_get0_param(SSL *ssl);",
	"long SSL_get_verify_result(const SSL *ssl);",
	"const char *SSL_get_version(const SSL *ssl);",
	"int OPENSSL_init_ssl(uint64_t opts, const void *settings);",
	"const char *OpenSSL_version(int type);",
	"unsigned long OpenSSL_version_num(void);",
	"const char *X509_verify_cert_error_string(long n);",
	"int X509_VERIFY_PARAM_set1_ip_asc(X509_VERIFY_PARAM *param, const char *ipasc);",
	"unsigned long ERR_get_error(void);",
	"void ERR_error_string_n(unsigned long e, char *buf, size_t len);",
	"void ERR_clear_error(void);",
}

local SSL_VERIFY_PEER = 1
local SSL_CTRL_SET_TLSEXT_HOSTNAME = 55
local SSL_CTRL_MODE = 33
local SSL_CTRL_SET_MIN_PROTO_VERSION = 123
local SSL_MODE_ENABLE_PARTIAL_WRITE = 0x1
local SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER = 0x2
local TLS1_2_VERSION = 0x0303
local SSL_OP_IGNORE_UNEXPECTED_EOF = 0x80 -- a peer EOF without close_notify reads as ZERO_RETURN, not SSL_ERROR_SSL
local OPENSSL_INIT_NO_LOAD_CONFIG = 0x00000080 -- never read an openssl.cnf from a compiled-in or environment path
local OPENSSL_INIT_LOAD_CRYPTO_STRINGS = 0x00000002
local OPENSSL_INIT_LOAD_SSL_STRINGS = 0x00200000
local OPENSSL_VERSION = 0
local READ_CHUNK = 4096

local EXPECTED_VERSION = "OpenSSL 3.5.6" -- the bundled build (bin/VERSIONS.md); a different already-loaded one is warned about
local KERNEL32_CDEFS = {
	"void *GetModuleHandleA(const char *name);",
	"unsigned long GetModuleFileNameA(void *module, char *buf, unsigned long size);",
	"void *LoadLibraryW(const uint16_t *name);",
	"unsigned long GetLastError(void);",
}

local loaded = {} -- mod_dir -> handle: the libraries load once per path

local function dir_of(path) return (path:gsub("[\\/][^\\/]*$", "")) end

-- Windows loader. A DLL of the same base name that is ALREADY in the process (BalatroMultiplayerAPI ships libcrypto and
-- libssl next to Balatro.exe) wins over any path we ask for, and libssl binds its libcrypto import by base name, so we
-- must talk to that same instance: when one is loaded we use its real path (or, for a non-ASCII path, the bare name,
-- which the loader resolves to the loaded module). A non-ASCII mod folder loads via LoadLibraryW with a UTF-16 path.
-- Returns crypto, ssl, dir | nil, nil, nil, err.
function M._load_windows(ffi, paths, log)
	for _, decl in ipairs(KERNEL32_CDEFS) do pcall(ffi.cdef, decl) end
	local okk, k32 = pcall(ffi.load, "kernel32")
	if not okk then return nil, nil, nil, "cannot load OpenSSL from " .. paths.dir .. ": kernel32 unavailable" end

	local function loaded_path(base)
		local hm = k32.GetModuleHandleA(base)
		if hm == nil then return nil end
		local buf = ffi.new("char[1024]")
		local n = k32.GetModuleFileNameA(hm, buf, 1024)
		if n == 0 then return nil end
		return ffi.string(buf, n)
	end

	local function load_one(name, own_path)
		local existing = loaded_path(name)
		if existing then
			log.info("tls: " .. name .. " is already loaded in this process from " .. existing .. "; using that instance")
			local target = M.needs_wide(existing) and name or existing
			local ok, lib = pcall(ffi.load, target)
			if not ok then return nil, "cannot load OpenSSL from " .. existing .. ": " .. tostring(lib) end
			return lib, dir_of(existing)
		end
		if M.needs_wide(own_path) then
			local units = M.utf8_to_utf16(own_path)
			local w = ffi.new("uint16_t[?]", #units + 1)
			for i, u in ipairs(units) do w[i - 1] = u end
			if k32.LoadLibraryW(w) == nil then
				return nil, "cannot load OpenSSL from " .. own_path .. ": LoadLibraryW failed (error " .. tostring(k32.GetLastError()) .. ")"
			end
			local ok, lib = pcall(ffi.load, name) -- now resolves to the module just loaded by full path
			if not ok then return nil, "cannot load OpenSSL from " .. own_path .. ": " .. tostring(lib) end
			return lib, dir_of(own_path)
		end
		local ok, lib = pcall(ffi.load, own_path)
		if not ok then return nil, "cannot load OpenSSL from " .. own_path .. ": " .. tostring(lib) end
		return lib, dir_of(own_path)
	end

	-- libcrypto first, so libssl's by-name import finds it
	local crypto, cdir = load_one("libcrypto-3-x64.dll", paths.crypto)
	if not crypto then return nil, nil, nil, cdir end
	local ssl, sdir = load_one("libssl-3-x64.dll", paths.ssl)
	if not ssl then return nil, nil, nil, sdir end
	if cdir ~= sdir then log.warn("tls: libcrypto (" .. cdir .. ") and libssl (" .. sdir .. ") come from different folders") end
	return crypto, ssl, cdir
end

local CDEF_CURL_TYPES = {
	"typedef void CURL;",
	"typedef void CURLM;",
	"struct bb_curlmsg { int msg; CURL *easy_handle; int data; };", -- CURLMsg: data is a union, only its CURLcode member is read
}

-- Declared once each; an identical declaration by Steamodded's own libcurl binding in the same process is accepted
-- (a redeclaration that LuaJIT rejects is skipped by the pcall and the existing one is used).
local CDEF_CURL_FUNCS = {
	"char *curl_version(void);",
	"CURL *curl_easy_init(void);",
	"void curl_easy_cleanup(CURL *curl);",
	"int curl_easy_setopt(CURL *curl, int option, ...);",
	"int curl_easy_getinfo(CURL *curl, int info, ...);",
	"const char *curl_easy_strerror(int code);",
	"int curl_easy_send(CURL *curl, const void *buffer, size_t buflen, size_t *n);",
	"int curl_easy_recv(CURL *curl, void *buffer, size_t buflen, size_t *n);",
	"int curl_easy_perform(CURL *curl);",
	"CURLM *curl_multi_init(void);",
	"int curl_multi_add_handle(CURLM *multi, CURL *curl);",
	"int curl_multi_remove_handle(CURLM *multi, CURL *curl);",
	"int curl_multi_perform(CURLM *multi, int *running_handles);",
	"struct bb_curlmsg *curl_multi_info_read(CURLM *multi, int *msgs_in_queue);",
	"int curl_multi_cleanup(CURLM *multi);",
}

local function os_name(ffi)
	return ffi.os
end

local function cdef_all(ffi, list, log)
	for _, decl in ipairs(list) do
		local okc, err = pcall(ffi.cdef, decl)
		if not okc then log.warn("tls: cdef skipped (" .. decl .. "): " .. tostring(err)) end
	end
end

-- Steamodded's luajit-curl.lua may have declared the same libcurl names first (LuaJIT keeps the first declaration), with
-- different struct shapes (CURLMsg.data is a union there). So nothing here relies on a return TYPE: the one struct we read
-- is our own bb_curlmsg, reached by casting whatever curl_multi_info_read returned.
function M._declare_curl(ffi, log)
	cdef_all(ffi, CDEF_CURL_TYPES, log)
	cdef_all(ffi, CDEF_CURL_FUNCS, log)
end

-- One OpenSSL entry of the animation steps -> crypto, ssl, dir | nil, err.
local function load_openssl(ffi, entry, paths, log)
	cdef_all(ffi, CDEF_TYPES, log)
	cdef_all(ffi, CDEF_FUNCS, log)
	if ffi.os == "Windows" then
		local crypto, ssl, dir, err = M._load_windows(ffi, paths, log)
		return crypto, ssl, dir, err
	end
	-- libcrypto first so libssl's import of it binds to the module we just loaded from the same folder
	local okc, c = pcall(ffi.load, entry.crypto)
	if not okc then return nil, nil, nil, "cannot load OpenSSL from " .. entry.crypto .. ": " .. tostring(c) end
	local oks, l = pcall(ffi.load, entry.ssl)
	if not oks then return nil, nil, nil, "cannot load OpenSSL from " .. entry.ssl .. ": " .. tostring(l) end
	return c, l, entry.dir
end

-- The libcurl entry -> lib, name | nil, err. `names` are tried in order.
local function load_curl(ffi, entry, log)
	M._declare_curl(ffi, log)
	local why = {}
	for _, name in ipairs(entry.names) do
		local okl, lib = pcall(ffi.load, name)
		if okl then return lib, name end
		why[#why + 1] = name .. ": " .. tostring(lib)
	end
	return nil, nil, "cannot load libcurl (" .. table.concat(why, "; ") .. ")"
end

-- Try the backends of M.backend_list in order; the first that loads wins and is logged by name. Absolute paths only for
-- OpenSSL (a bare libssl on macOS is Apple's aborting stub); libcurl is loaded by the system's own name.
-- Returns handle, info {version, version_num, path, backend, kind}  |  nil, err.
-- Windows has one entry and keeps its "cannot load OpenSSL from <path>: <why>" text; elsewhere err lists every attempt.
function M.load(mod_dir, log)
	log = logger(log)
	if loaded[mod_dir] then return loaded[mod_dir], loaded[mod_dir].info end
	local ok, ffi = pcall(require, "ffi")
	if not ok then return nil, "cannot load OpenSSL from " .. tostring(mod_dir) .. ": LuaJIT ffi is not available" end

	local paths = M.lib_paths(mod_dir, os_name(ffi))
	local backends = M.backend_list(mod_dir, os_name(ffi))
	local tried = {}
	for _, entry in ipairs(backends) do
		if entry.kind == "curl" then
			local lib, name, err = load_curl(ffi, entry, log)
			if lib then
				local vstr = ffi.string(lib.curl_version())
				local label = M.curl_describe(vstr, entry.label)
				local info = { version = label, version_num = 0, path = name, backend = label, kind = "curl" }
				local handle = { kind = "curl", curl = lib, ffi = ffi, paths = paths, info = info }
				loaded[mod_dir] = handle
				log.info("TLS: " .. label .. " from " .. name .. "; verifies against the system trust store")
				return handle, info
			end
			tried[#tried + 1] = err
		else
			local crypto, ssl, real_dir, err = load_openssl(ffi, entry, paths, log)
			if crypto then
				ssl.OPENSSL_init_ssl(OPENSSL_INIT_LOAD_SSL_STRINGS + OPENSSL_INIT_LOAD_CRYPTO_STRINGS + OPENSSL_INIT_NO_LOAD_CONFIG, nil)
				local version = ffi.string(crypto.OpenSSL_version(OPENSSL_VERSION))
				local label = version .. " (" .. entry.label .. ")"
				local info = { version = version, version_num = tonumber(crypto.OpenSSL_version_num()), path = real_dir,
					backend = label, kind = "openssl" }
				local handle = { kind = "openssl", ssl = ssl, crypto = crypto, ffi = ffi, paths = paths, info = info }
				loaded[mod_dir] = handle
				log.info("TLS: " .. label .. " loaded from " .. real_dir)
				if entry.label == "bundled" and version:sub(1, #EXPECTED_VERSION) ~= EXPECTED_VERSION then
					log.warn("tls: loaded " .. version .. " but the mod bundles " .. EXPECTED_VERSION .. " (another mod's copy was already in the process)")
				end
				return handle, info
			end
			tried[#tried + 1] = err
		end
	end
	if #tried == 1 then return nil, tried[1] end
	return nil, "cannot load a TLS backend (tried: " .. table.concat(tried, " | ") .. ")"
end

local function errstr(h)
	local e = h.crypto.ERR_get_error()
	if e == 0 then return nil end
	local buf = h.ffi.new("char[256]")
	h.crypto.ERR_error_string_n(e, buf, 256)
	return h.ffi.string(buf)
end

-- ---------------------------------------------------------------------------------------------------------------
-- The wrapper object
-- ---------------------------------------------------------------------------------------------------------------

local Conn = {}
Conn.__index = Conn

local function free_ssl(self)
	local h = self.h
	if self.ssl ~= nil then
		h.ffi.gc(self.ssl, nil)
		h.ssl.SSL_free(self.ssl)
		self.ssl = nil
	end
	if self.ctx ~= nil then
		h.ffi.gc(self.ctx, nil)
		h.ssl.SSL_CTX_free(self.ctx)
		self.ctx = nil
	end
	h.crypto.ERR_clear_error()
end

-- The reason a handshake failed, in words: the certificate verdict when there is one, else OpenSSL's own text.
local function handshake_failure(self, code)
	local h = self.h
	local vcode = tonumber(h.ssl.SSL_get_verify_result(self.ssl))
	if vcode ~= 0 then
		return M.describe_error(vcode, h.ffi.string(h.crypto.X509_verify_cert_error_string(vcode)))
	end
	if code == M.SSL_ERROR.SYSCALL or code == M.SSL_ERROR.ZERO_RETURN then
		return "TLS: connection closed during handshake"
	end
	return "TLS: " .. (errstr(h) or ("handshake failed (ssl error " .. tostring(code) .. ")"))
end

-- One SSL_connect step. true = established; false, "wantread"/"wantwrite" = call again once the socket is ready (or
-- simply next frame); nil, err = failed for good (the connection is unusable, close it).
function Conn:handshake()
	if self.failed then return nil, self.failed end
	if self.handshook then return true end
	if self.ssl == nil then return nil, "TLS: connection closed" end
	local h = self.h
	h.crypto.ERR_clear_error()
	local ret = h.ssl.SSL_connect(self.ssl)
	if ret == 1 then
		self.handshook = true
		self.log.info("tls: verified " .. self.host .. " (" .. h.ffi.string(h.ssl.SSL_get_version(self.ssl)) .. ")")
		return true
	end
	local code = h.ssl.SSL_get_error(self.ssl, ret)
	local mapped = M.map_ssl_error(code)
	if mapped == "wantread" or mapped == "wantwrite" then return false, mapped end
	if mapped == "timeout" then return false, "wantread" end
	self.failed = handshake_failure(self, code)
	self.log.warn(self.failed)
	return nil, self.failed
end

-- luasocket-shaped: returns the index of the last byte sent, or nil, err, last byte sent. With PARTIAL_WRITE a call may
-- take only part of the data and still succeed; the caller (flush_send_buffer) keeps the remainder and calls again.
function Conn:send(data, i, j)
	if not self.handshook or self.ssl == nil then return nil, "closed", (i or 1) - 1 end
	i = i or 1
	local chunk = data
	if i ~= 1 or j ~= nil then chunk = data:sub(i, j) end
	if #chunk == 0 then return i - 1 end
	local h = self.h
	h.crypto.ERR_clear_error()
	local ret = h.ssl.SSL_write(self.ssl, chunk, #chunk)
	if ret > 0 then return M.send_result(ret, nil, i) end
	local code = h.ssl.SSL_get_error(self.ssl, ret)
	local plain = M.io_error(code)
	local text = (plain ~= "timeout" and plain ~= "closed") and errstr(h) or nil
	local a, b, c = M.send_result(ret, code, i, text)
	if b ~= "timeout" then self.dead = true end -- any fatal error: SSL_shutdown is not allowed afterwards
	return a, b, c
end

-- luasocket-shaped "*l" on a non-blocking socket: a line without its CR/LF, or nil, err, partial. The bytes read so far
-- are HANDED BACK as `partial` and not kept (transport's recv_line re-accumulates them, as with luasocket); bytes read
-- past the newline stay buffered here for the next call.
function Conn:receive(pattern)
	if pattern ~= nil and pattern ~= "*l" then return nil, "unsupported pattern", "" end
	local h = self.h
	local acc = self.rest or ""
	self.rest = nil
	while true do
		local line, rest = M.take_line(acc)
		if line then
			if rest ~= "" then self.rest = rest end
			return line
		end
		if not self.handshook or self.ssl == nil then return nil, "closed", acc end
		h.crypto.ERR_clear_error()
		local ret = h.ssl.SSL_read(self.ssl, self.rbuf, READ_CHUNK)
		if ret > 0 then
			acc = acc .. h.ffi.string(self.rbuf, ret)
		else
			local code = h.ssl.SSL_get_error(self.ssl, ret)
			local err = M.io_error(code)
			if err ~= "timeout" and err ~= "closed" then err = M.io_error(code, errstr(h)) end
			if err ~= "timeout" then self.dead = true end
			return nil, err, acc
		end
	end
end

-- Idempotent. close_notify is best effort and never blocks (the socket is non-blocking); a failed or dead connection
-- skips SSL_shutdown, which is not allowed after a fatal error.
function Conn:close()
	if self.closed then return end
	self.closed = true
	if self.ssl ~= nil and self.handshook and not self.failed and not self.dead then
		pcall(function() self.h.ssl.SSL_shutdown(self.ssl) end)
	end
	if self.ssl ~= nil or self.ctx ~= nil then free_ssl(self) end
	if self.sock then pcall(function() self.sock:close() end) end
end

local function fail(h, ssl, ctx, reason)
	local ffi = h.ffi
	if ssl ~= nil then ffi.gc(ssl, nil); h.ssl.SSL_free(ssl) end
	if ctx ~= nil then ffi.gc(ctx, nil); h.ssl.SSL_CTX_free(ctx) end
	h.crypto.ERR_clear_error()
	return nil, reason
end

local function file_readable(path)
	local fh = io.open(path, "rb")
	if not fh then return false end
	fh:close()
	return true
end

-- ---------------------------------------------------------------------------------------------------------------
-- The libcurl backend (macOS without any install: /usr/lib/libcurl.4.dylib, Apple TLS, system trust store)
-- ---------------------------------------------------------------------------------------------------------------
-- libcurl dials and handshakes itself (CURLOPT_CONNECT_ONLY on "https://host:port"), so it cannot take in the connected
-- luasocket the OpenSSL path wraps. new() therefore ignores the socket's connection (the transport's TCP connect only
-- proved the host is reachable) and closes it once setup succeeded. The connect + handshake is one curl_easy_perform
-- (CONNECT_ONLY; see CurlConn:handshake); curl_easy_send / recv then use the connection it kept. (The multi handle is
-- still allocated and released with the easy one but no longer drives anything.)
-- Verification is not optional: VERIFYPEER=1, VERIFYHOST=2, TLS >= 1.2; the trust
-- store is the system's unless an explicit ca_file (loopback dev only, see transport) is given.

local CURLOPT = {
	URL = 10002, ERRORBUFFER = 10010, SSL_VERIFYPEER = 64, SSL_VERIFYHOST = 81, CAINFO = 10065,
	CONNECTTIMEOUT_MS = 156, CONNECT_ONLY = 141, NOSIGNAL = 99, SSLVERSION = 32, NOPROXY = 10177,
}
local CURL_SSLVERSION_TLSv1_2 = 6
local CURL_CONNECT_TIMEOUT_MS = 9000 -- TCP + TLS together, under Link.CONNECT_TIMEOUT (10 s) so curl reports the reason first

local CurlConn = {}
CurlConn.__index = CurlConn

local function curl_err(self, code)
	local text = self.h.ffi.string(self.errbuf)
	if text == "" then text = self.h.ffi.string(self.h.curl.curl_easy_strerror(code)) end
	return text
end

local function curl_release(self)
	local lib = self.h.curl
	if self.easy ~= nil then
		if self.multi ~= nil then pcall(function() lib.curl_multi_remove_handle(self.multi, self.easy) end) end
		pcall(function() lib.curl_easy_cleanup(self.easy) end)
		self.easy = nil
	end
	if self.multi ~= nil then
		pcall(function() lib.curl_multi_cleanup(self.multi) end)
		self.multi = nil
	end
end

-- The connect + TLS handshake in ONE curl_easy_perform with CONNECT_ONLY (bounded by CONNECTTIMEOUT_MS): the
-- documented way to get a connection for curl_easy_send / recv on every libcurl version. A multi-handle connect
-- verified the peer on macOS libcurl 8.7.1 but its first curl_easy_send then failed, so the easy interface it is;
-- the frame it blocks is the connect frame only. true = TLS established; nil, err = failed.
function CurlConn:handshake()
	if self.failed then return nil, self.failed end
	if self.handshook then return true end
	if self.easy == nil then return nil, "TLS: connection closed" end
	local rc = self.h.curl.curl_easy_perform(self.easy)
	if rc == 0 then
		self.handshook = true
		self.log.info("tls: verified " .. self.host .. " (" .. self.h.info.backend .. ")")
		return true
	end
	self.failed = M.curl_connect_error(rc, curl_err(self, rc))
	self.log.warn(self.failed)
	return nil, self.failed
end

function CurlConn:send(data, i, j)
	if not self.handshook or self.easy == nil then return nil, "closed", (i or 1) - 1 end
	i = i or 1
	local chunk = data
	if i ~= 1 or j ~= nil then chunk = data:sub(i, j) end
	if #chunk == 0 then return i - 1 end
	local lib = self.h.curl
	self.nraw[0] = 0
	local code = lib.curl_easy_send(self.easy, chunk, #chunk, self.nbuf)
	if code == 0 and self.nraw[0] > 0 then return M.send_result(tonumber(self.nraw[0]), nil, i) end
	local err = (code == 0) and "timeout" or M.curl_io_error(code, curl_err(self, code))
	if err ~= "timeout" then
		self.dead = true
		self.log.warn("tls: libcurl send failed: code " .. tostring(code) .. ": " .. tostring(curl_err(self, code)))
	end
	return nil, err, i - 1
end

-- Same contract as Conn:receive: a line without CR/LF, or nil, err, partial; bytes past the newline stay buffered.
function CurlConn:receive(pattern)
	if pattern ~= nil and pattern ~= "*l" then return nil, "unsupported pattern", "" end
	local lib = self.h.curl
	local acc = self.rest or ""
	self.rest = nil
	while true do
		local line, rest = M.take_line(acc)
		if line then
			if rest ~= "" then self.rest = rest end
			return line
		end
		if not self.handshook or self.easy == nil then return nil, "closed", acc end
		self.nraw[0] = 0
		local code = lib.curl_easy_recv(self.easy, self.rbuf, READ_CHUNK, self.nbuf)
		if code == 0 then
			local n = tonumber(self.nraw[0])
			if n == 0 then self.dead = true; return nil, "closed", acc end -- orderly EOF
			acc = acc .. self.h.ffi.string(self.rbuf, n)
		else
			local err = M.curl_io_error(code, curl_err(self, code))
			if err ~= "timeout" then self.dead = true end
			return nil, err, acc
		end
	end
end

function CurlConn:close()
	if self.closed then return end
	self.closed = true
	curl_release(self) -- cleanup closes the connection (close_notify is libcurl's business)
	if self.sock then pcall(function() self.sock:close() end) end
end

local function new_curl(h, opts, log)
	local lib, ffi = h.curl, h.ffi
	local host = opts.host
	if type(host) ~= "string" or host == "" then return nil, "TLS: no host to verify" end
	local port = tonumber(opts.port)
	if not port then return nil, "TLS: libcurl: no port to connect to" end
	local ca = opts.ca_file
	if ca ~= nil and ca ~= "" and not M.needs_wide(ca) and not file_readable(ca) then
		return nil, "TLS: cannot read CA bundle " .. tostring(ca)
	end

	local easy = lib.curl_easy_init()
	if easy == nil then return nil, "TLS: libcurl: curl_easy_init failed" end
	local multi = lib.curl_multi_init()
	if multi == nil then
		lib.curl_easy_cleanup(easy)
		return nil, "TLS: libcurl: curl_multi_init failed"
	end
	local errbuf = ffi.new("char[256]")
	local nraw = ffi.new("uint64_t[1]") -- 8 bytes whatever width an earlier declaration gave size_t; nbuf views it
	local function bail(why)
		pcall(function() lib.curl_multi_cleanup(multi) end)
		pcall(function() lib.curl_easy_cleanup(easy) end)
		return nil, why
	end
	local function set(opt, value)
		if type(value) == "number" then value = ffi.cast("long", value) end
		return lib.curl_easy_setopt(easy, opt, value)
	end
	local function must(name, opt, value)
		local rc = set(opt, value)
		if rc ~= 0 then return "TLS: libcurl: cannot set " .. name .. " (code " .. tostring(rc) .. ")" end
	end
	local url = M.curl_url(host, port)
	for _, step in ipairs({
		{ "URL", CURLOPT.URL, url }, { "ERRORBUFFER", CURLOPT.ERRORBUFFER, errbuf },
		{ "CONNECT_ONLY", CURLOPT.CONNECT_ONLY, 1 }, { "NOSIGNAL", CURLOPT.NOSIGNAL, 1 },
		{ "CONNECTTIMEOUT_MS", CURLOPT.CONNECTTIMEOUT_MS, CURL_CONNECT_TIMEOUT_MS },
		{ "SSL_VERIFYPEER", CURLOPT.SSL_VERIFYPEER, 1 }, { "SSL_VERIFYHOST", CURLOPT.SSL_VERIFYHOST, 2 },
		{ "NOPROXY", CURLOPT.NOPROXY, "*" }, { "SSLVERSION", CURLOPT.SSLVERSION, CURL_SSLVERSION_TLSv1_2 },
	}) do
		local bad = must(step[1], step[2], step[3])
		if bad then return bail(bad) end
	end
	if ca ~= nil and ca ~= "" then
		local bad = must("CAINFO", CURLOPT.CAINFO, ca)
		if bad then return bail(bad) end
	end

	local sock = opts.sock
	if sock then pcall(function() sock:close() end) end -- libcurl owns its own connection; see the header comment
	return setmetatable({
		h = h, log = log, host = host, port = port, sock = sock, easy = easy, multi = multi, errbuf = errbuf,
		running = ffi.new("int[1]"), nraw = nraw, nbuf = ffi.cast("size_t *", nraw), rbuf = ffi.new("char[?]", READ_CHUNK),
		handshook = false, closed = false,
	}, CurlConn)
end

-- Wrap a connected, non-blocking socket. Returns wrapper | nil, err. Nothing is sent until :handshake() is driven.
-- opts: { mod_dir, host, port, ca_file (nil = the bundled ISRG roots), sock, log }
function M.new(opts)
	local log = logger(opts.log)
	local h, info = M.load(opts.mod_dir, opts.log)
	if not h then return nil, info end
	if h.kind == "curl" then return new_curl(h, opts, log) end
	local ffi, ossl = h.ffi, h.ssl
	local host = opts.host
	if type(host) ~= "string" or host == "" then return nil, "TLS: no host to verify" end

	local pem = opts.ca_file
	if pem == nil or pem == "" then pem = h.paths.pem end
	-- (a non-ASCII path is left to OpenSSL, which opens UTF-8 paths itself; io.open would use the ANSI code page)
	if not M.needs_wide(pem) and not file_readable(pem) then return nil, "TLS: cannot read CA bundle " .. tostring(pem) end

	local ctx = ossl.SSL_CTX_new(ossl.TLS_client_method())
	if ctx == nil then return nil, "TLS: SSL_CTX_new failed: " .. tostring(errstr(h)) end
	ffi.gc(ctx, ossl.SSL_CTX_free)
	if tonumber(ossl.SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, nil)) ~= 1 then
		return fail(h, nil, ctx, "TLS: cannot set minimum protocol version 1.2: " .. tostring(errstr(h)))
	end
	ossl.SSL_CTX_set_options(ctx, SSL_OP_IGNORE_UNEXPECTED_EOF)
	ossl.SSL_CTX_ctrl(ctx, SSL_CTRL_MODE, SSL_MODE_ENABLE_PARTIAL_WRITE + SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER, nil)
	if ossl.SSL_CTX_load_verify_locations(ctx, pem, nil) ~= 1 then
		return fail(h, nil, ctx, "TLS: cannot load CA bundle " .. pem .. ": " .. tostring(errstr(h)))
	end
	ossl.SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, nil)

	local ssl = ossl.SSL_new(ctx)
	if ssl == nil then return fail(h, nil, ctx, "TLS: SSL_new failed: " .. tostring(errstr(h))) end
	ffi.gc(ssl, ossl.SSL_free)

	local sni_buf
	if M.is_ip_literal(host) then
		-- an IP literal is verified against the certificate's IP SANs and announces no SNI (RFC 6066)
		if h.crypto.X509_VERIFY_PARAM_set1_ip_asc(ossl.SSL_get0_param(ssl), host) ~= 1 then
			return fail(h, ssl, ctx, "TLS: cannot set expected IP " .. host .. ": " .. tostring(errstr(h)))
		end
	else
		-- the name buffer lives on the wrapper for the whole SSL lifetime
		sni_buf = ffi.new("char[?]", #host + 1, host)
		if tonumber(ossl.SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, 0, sni_buf)) ~= 1 then
			return fail(h, ssl, ctx, "TLS: cannot set SNI")
		end
		if ossl.SSL_set1_host(ssl, host) ~= 1 then
			return fail(h, ssl, ctx, "TLS: cannot set expected host " .. host .. ": " .. tostring(errstr(h)))
		end
	end

	if ossl.SSL_set_fd(ssl, opts.sock:getfd()) ~= 1 then
		return fail(h, ssl, ctx, "TLS: SSL_set_fd failed: " .. tostring(errstr(h)))
	end

	return setmetatable({
		h = h, log = log, host = host, port = opts.port, sock = opts.sock,
		ctx = ctx, ssl = ssl, sni_buf = sni_buf, rbuf = ffi.new("char[?]", READ_CHUNK),
		handshook = false, closed = false,
	}, Conn)
end

return M
