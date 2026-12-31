-- A packed server line: "z" + base64(zlib(the JSON line)). The server sends big lines this way to a mod that declares the "packed" feature
-- at sign-in, so a whole answer fits in what a quiet connection may send at once (about 14 KB): a 16 KB one waited a full extra round trip.
-- Everything past F.recv_line sees the plain JSON line. A plain line starts with "{", so the first byte tells them apart.
local M = {}

local function codec()
	local l = rawget(_G, "love")
	local d = type(l) == "table" and rawget(l, "data")
	local dec, dep = type(d) == "table" and rawget(d, "decode"), type(d) == "table" and rawget(d, "decompress")
	if type(dec) == "function" and type(dep) == "function" then return dec, dep end
end

-- Can this game read packed lines? (Asked before the feature is declared.)
function M.available() return codec() ~= nil end

-- line -> the plain line, or nil when a packed line cannot be read.
function M.unpack(line)
	if line:byte(1) ~= 122 then return line end
	local decode, decompress = codec()
	if not decode then return nil end
	local ok, plain = pcall(function() return decompress("string", "zlib", decode("string", "base64", (line:sub(2):gsub("%s+$", "")))) end)
	return ok and type(plain) == "string" and plain or nil
end

return M
