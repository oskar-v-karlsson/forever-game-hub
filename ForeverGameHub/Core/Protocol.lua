local _, ns = ...
local Util = ns.Util

-- Wire format for addon messages: "<version>^<gameId>^<type>^<arg1>^<arg2>...".
-- Messages only coordinate session metadata; they never carry authoritative roll outcomes.
local Protocol = {}
ns.Protocol = Protocol

Protocol.PREFIX = "FGHub" -- registered addon prefix (max 16 chars)
Protocol.VERSION = 1
Protocol.SEP = "^"
Protocol.MAX_BYTES = 255

local function validField(v)
    return not v:find(Protocol.SEP, 1, true) and not v:find("[%c|]")
end

function Protocol.Encode(gameId, msgType, ...)
    if type(gameId) ~= "string" or type(msgType) ~= "string" then return nil, "invalid_header" end
    local parts = { tostring(Protocol.VERSION), gameId, msgType }
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        v = v == nil and "" or tostring(v)
        if not validField(v) then return nil, "invalid_field" end
        parts[#parts + 1] = v
    end
    for i = 2, 3 do
        if parts[i] == "" or not validField(parts[i]) then return nil, "invalid_header" end
    end
    local msg = table.concat(parts, Protocol.SEP)
    if #msg > Protocol.MAX_BYTES then return nil, "too_long" end
    return msg
end

-- Returns { version, game, type, args } or nil, reason[, peerVersion].
function Protocol.Decode(msg)
    if type(msg) ~= "string" or msg == "" or #msg > Protocol.MAX_BYTES then return nil, "malformed" end
    local f = Util.Split(msg, Protocol.SEP)
    local version = Util.ToInt(f[1], 1)
    if not version then return nil, "malformed" end
    if version ~= Protocol.VERSION then return nil, "version", version end
    if not f[2] or f[2] == "" or not f[3] or f[3] == "" then return nil, "malformed" end
    local args = {}
    for i = 4, #f do args[#args + 1] = f[i] end
    return { version = version, game = f[2], type = f[3], args = args }
end
