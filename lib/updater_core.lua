-- The self-updater's decisions: update or skip, and why (dev install, test run, switched off, same build). Pure.
-- lib/updater.lua does the downloading and restarting.
--
-- Technical notes:
-- The self-updater's decisions (pure: no G, no love, no SMODS, no io). lib/updater.lua is the thin shell that fetches, writes and
-- restarts. Everything it decides is decided here, from plain values, so the spec drives every branch.
--
--   decide           update or skip, and why (dev install, test run, switched off, same build, a manifest that is not a release build)
--   parse_manifest   the release's latest.json: { "version": "0.3.0+<content>.<commit>", "sha256": "<64 hex>", "size": <bytes> }
--   url_ok           only https, only the release hosts (a redirect is followed only to an allowed host)
--   sha256           the zip is checked against the manifest before one byte of it is written into the mod folder
--   install_plan  the install plan: which files to write and which to remove; every path stays inside the mod folder
--
local M = {}

M.HOSTS = { ["github.com"] = true, ["objects.githubusercontent.com"] = true, ["release-assets.githubusercontent.com"] = true }
M.MANIFEST_URL = "https://github.com/bmp-colosseum/serverlatro-mod/releases/download/mod-latest/latest.json"
M.ZIP_URL = "https://github.com/bmp-colosseum/serverlatro-mod/releases/download/mod-latest/serverlatro-mod.zip"
M.ROOT = "Serverlatro/" -- the zip's top folder

-- a release build carries "+<content>.<commit>" (build.gradle bridgeVersion); the repo's own json says plain "0.3.0" (a dev install)
local function release_build(v) return type(v) == "string" and v:match("^%d+%.%d+%.%d+%+[%w%.]+$") ~= nil end
M.release_build = release_build

function M.parse_manifest(text)
	if type(text) ~= "string" then return nil, "no manifest" end
	local v = text:match('"version"%s*:%s*"([^"]*)"')
	local sha = text:match('"sha256"%s*:%s*"([0-9a-fA-F]+)"')
	local size = tonumber(text:match('"size"%s*:%s*(%d+)'))
	if not release_build(v) then return nil, "manifest version " .. tostring(v) end
	if not sha or #sha ~= 64 then return nil, "manifest sha256" end
	if not size or size <= 0 then return nil, "manifest size" end
	return { version = v, sha256 = sha:lower(), size = size }
end

-- o: { enabled, test_mode, installed (the running build's version), mod_path, dev_marker (a .git / DEV file next to the mod), manifest }
-- -> "update" | "tell" (auto_update is off: only say a newer release is out) | "skip", why
-- the checks that need no network: nil = this install may update, else the reason it never asks
function M.ineligible(o)
	if o.test_mode then return "test run" end
	local p = tostring(o.mod_path or ""):gsub("\\", "/")
	if p == "" then return "mod folder unknown" end
	if p:lower():find("/tools/serverlatro/?$") or o.dev_marker then return "dev install" end
	-- the shell writes with io.open / os.rename (the ANSI code page on Windows): a non-ASCII path is left alone
	if p:find("[\128-\255]") then return "non-ASCII mod path" end
	if not release_build(o.installed) then return "dev build " .. tostring(o.installed) end
	return nil
end

function M.decide(o)
	local why = M.ineligible(o)
	if why then return "skip", why end
	local m = o.manifest
	if type(m) ~= "table" or not release_build(m.version) then return "skip", "no release manifest" end
	if m.version == o.installed then return "skip", "up to date" end
	if o.enabled ~= false then return "update", m.version end
	local ours, theirs = M.beta_number(o.installed), M.beta_number(m.version)
	if ours and theirs and theirs > ours then return "tell", m.version end
	return "skip", "no newer release"
end

function M.url_ok(url)
	if type(url) ~= "string" then return false end
	local host = url:match("^https://([^/:?#]+)[/?#]") or url:match("^https://([^/:?#]+)$")
	return host ~= nil and M.HOSTS[host:lower()] == true
end

-- the next URL of a redirect reply, or nil (a header name is matched in any case: HTTP/2 sends it lower case)
function M.redirect(status, headers)
	if not (status == 301 or status == 302 or status == 303 or status == 307 or status == 308) then return nil end
	for k, v in pairs(type(headers) == "table" and headers or {}) do
		if type(k) == "string" and k:lower() == "location" then return v end
	end
	return nil
end

-- the version the zip's own serverlatro.json carries: it must be the manifest's, or the next start would see "update" again and loop
function M.zip_version(files)
	local s = type(files) == "table" and files["serverlatro.json"]
	return type(s) == "string" and s:match('"version"%s*:%s*"([^"]*)"') or nil
end

-- a zip entry's path below Serverlatro/, or nil when it is not a plain relative file path
function M.rel_path(entry)
	if type(entry) ~= "string" or entry:sub(1, #M.ROOT) ~= M.ROOT then return nil end
	local rel = entry:sub(#M.ROOT + 1)
	if rel == "" or rel:find("\\", 1, true) or rel:find(":", 1, true) or rel:sub(1, 1) == "/" or rel:sub(-1) == "/" then return nil end
	for part in rel:gmatch("[^/]+") do
		if part == ".." or part == "." then return nil end
	end
	if rel:find("//", 1, true) then return nil end
	return rel
end

-- new_files: { [rel] = bytes } from the verified zip; old: { [rel] = bytes } of the installed folder (only the files that exist)
-- -> { writes = { rel... } (changed or new), removes = { rel... } (an installed .lua / .toml the build no longer has: those are the
-- files that would still run; logs and other files are left alone) }, sorted
function M.install_plan(new_files, old)
	local writes, removes = {}, {}
	for rel, bytes in pairs(new_files) do
		if old[rel] ~= bytes then writes[#writes + 1] = rel end
	end
	for rel in pairs(old) do
		if new_files[rel] == nil and (rel:match("%.lua$") or rel:match("%.toml$")) then removes[#removes + 1] = rel end
	end
	table.sort(writes); table.sort(removes)
	return { writes = writes, removes = removes }
end

-- ---- SHA-256 (FIPS 180-4) over LuaJIT's bit library ------------------------------------------------------------------------------
local bit = require("bit")
local band, bor, bxor, bnot, rshift, lshift, ror, tobit = bit.band, bit.bor, bit.bxor, bit.bnot, bit.rshift, bit.lshift, bit.ror, bit.tobit
local K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
for i = 1, 64 do K[i] = tobit(K[i]) end

function M.sha256(msg)
	local len = #msg
	local extra = 64 - ((len + 9) % 64)
	if extra == 64 then extra = 0 end
	local bits = len * 8
	local tail = { "\128", string.rep("\0", extra) }
	local hi, lo = math.floor(bits / 4294967296), bits % 4294967296
	for _, w in ipairs({ hi, lo }) do
		tail[#tail + 1] = string.char(math.floor(w / 16777216) % 256, math.floor(w / 65536) % 256, math.floor(w / 256) % 256, w % 256)
	end
	msg = msg .. table.concat(tail)
	local h0, h1, h2, h3 = tobit(0x6a09e667), tobit(0xbb67ae85), tobit(0x3c6ef372), tobit(0xa54ff53a)
	local h4, h5, h6, h7 = tobit(0x510e527f), tobit(0x9b05688c), tobit(0x1f83d9ab), tobit(0x5be0cd19)
	local w = {}
	local byte = string.byte
	for chunk = 1, #msg, 64 do
		for i = 0, 15 do
			local a, b, c, d = byte(msg, chunk + i * 4, chunk + i * 4 + 3)
			w[i] = bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d)
		end
		for i = 16, 63 do
			local x, y = w[i - 15], w[i - 2]
			local s0 = bxor(ror(x, 7), ror(x, 18), rshift(x, 3))
			local s1 = bxor(ror(y, 17), ror(y, 19), rshift(y, 10))
			w[i] = tobit(w[i - 16] + s0 + w[i - 7] + s1)
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 0, 63 do
			local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
			local ch = bxor(band(e, f), band(bnot(e), g))
			local t1 = tobit(h + S1 + ch + K[i + 1] + w[i])
			local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
			local maj = bxor(band(a, b), band(a, c), band(b, c))
			local t2 = tobit(S0 + maj)
			h, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
		end
		h0, h1, h2, h3 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d)
		h4, h5, h6, h7 = tobit(h4 + e), tobit(h5 + f), tobit(h6 + g), tobit(h7 + h)
	end
	return (bit.tohex(h0) .. bit.tohex(h1) .. bit.tohex(h2) .. bit.tohex(h3) .. bit.tohex(h4) .. bit.tohex(h5) .. bit.tohex(h6) .. bit.tohex(h7))
end

-- The badge label for a release build: "0.3.0+beta.479.<manifest>.<sha>" -> "beta r479" (roll.sh builds with -Pbeta=<roll>); any other
-- version (a dev install, an older "0.3.0+<manifest>.<sha>" build, nil) has no label.
function M.beta_number(v) return type(v) == "string" and tonumber(v:match("^%d+%.%d+%.%d+%+beta%.(%d+)%.")) or nil end
function M.beta_label(v)
	local n = M.beta_number(v)
	return n and ("beta r" .. n) or nil
end

-- The one line the player sees for an updater state (nil = say nothing). version is the release being installed / just installed.
function M.status_text(state, version)
	local label = M.beta_label(version) or "a new version"
	if state == "downloading" then return "Downloading update " .. label .. "..."
	elseif state == "restarting" then return "Updated to " .. label .. ", restarting..."
	elseif state == "outdated" then return "Your mod is out of date: " .. label .. " is out"
	elseif state == "installed" then return "Update installed: restart to use it"
	elseif state == "updated" then return "Just updated to " .. label end
	return nil
end

return M
