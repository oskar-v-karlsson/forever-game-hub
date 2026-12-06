local _, ns = ...

-- Runtime check of the client APIs the addon depends on. Everything degrades
-- gracefully when something is missing; this only reports what was found.
local Compat = {}
ns.Compat = Compat

Compat.FOREVER_INTERFACE_MIN = 16000
Compat.FOREVER_INTERFACE_MAX = 16999

function Compat:Check()
    local r = { warnings = {} }
    local G = _G
    if type(G.GetBuildInfo) == "function" then
        local version, build, _, interface = G.GetBuildInfo()
        r.version, r.build, r.interface = version, build, tonumber(interface)
    end
    r.isForever = r.interface ~= nil and r.interface >= self.FOREVER_INTERFACE_MIN and r.interface <= self.FOREVER_INTERFACE_MAX
    local chat = G.C_ChatInfo
    r.addonMessages = type(chat) == "table" and type(chat.SendAddonMessage) == "function"
        and type(chat.RegisterAddonMessagePrefix) == "function"
    r.messagingLockdownApi = type(chat) == "table" and type(chat.InChatMessagingLockdown) == "function"
    r.randomRoll = type(G.RandomRoll) == "function"
    r.rollFormat = type(G.RANDOM_ROLL_RESULT) == "string"
    r.secrets = type(G.issecretvalue) == "function"

    local w = r.warnings
    if not r.isForever then
        w[#w + 1] = string.format("This client (interface %s) is not WoW Forever (16xxx); the addon is untested here.", tostring(r.interface))
    end
    if not r.addonMessages then
        w[#w + 1] = "Addon messaging is unavailable: only manual games (/fgh manual) will work."
    end
    if not r.randomRoll then
        w[#w + 1] = "RandomRoll is unavailable: type /roll yourself when it's your turn."
    end
    if not r.rollFormat then
        w[#w + 1] = "RANDOM_ROLL_RESULT is missing: falling back to English roll text."
    end
    self.result = r
    return r
end

local function quoted(v)
    if v == nil then return "nil" end
    if ns.IsSecret(v) then return "<secret>" end
    return '"' .. tostring(v) .. '"'
end

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
end

-- Raw name values exactly as the client returns them, so the in-game format can be confirmed.
function Compat:NameLines()
    local name, realm = call(_G.UnitName, "player")
    local lines = {
        "Names as the client reports them:",
        string.format('UnitName("player") = %s, %s', quoted(name), quoted(realm)),
        "GetNormalizedRealmName() = " .. quoted(call(_G.GetNormalizedRealmName)),
        'GetUnitName("target", true) = ' .. quoted(call(_G.GetUnitName, "target", true)),
        "Addon player name = " .. quoted(ns.PlayerName()),
        string.format("Last addon sender = %s -> %s", quoted(ns.Comm and ns.Comm.lastSender),
            quoted(ns.Comm and ns.Comm.lastSenderResolved)),
        string.format("Last roll message = %s -> %s", quoted(ns.lastRollMessage), quoted(ns.lastRollName)),
    }
    local units = ns.Comm and ns.Comm.GroupUnits() or {}
    if #units == 0 then lines[#lines + 1] = "Group: not in a group" end
    for _, unit in ipairs(units) do
        local n, r = call(_G.UnitName, unit)
        lines[#lines + 1] = string.format('%s: GetUnitName = %s, UnitName = %s, %s', unit,
            quoted(call(_G.GetUnitName, unit, true)), quoted(n), quoted(r))
    end
    return lines
end

function Compat:StatusLines()
    local r = self.result or self:Check()
    local function yn(v) return v and "yes" or "no" end
    local lines = {
        string.format("%s %s - client %s (build %s, interface %s)", ns.title, ns.version,
            tostring(r.version), tostring(r.build), tostring(r.interface)),
        "Forever client: " .. yn(r.isForever),
        "Addon messages: " .. yn(r.addonMessages) .. "   Lockdown API: " .. yn(r.messagingLockdownApi),
        "RandomRoll: " .. yn(r.randomRoll) .. "   Localized roll text: " .. yn(r.rollFormat) .. "   Secret values: " .. yn(r.secrets),
    }
    local comm = ns.Comm
    if comm then
        local c = comm.counters
        lines[#lines + 1] = string.format("Messaging: %s%s - sent %d, received %d, malformed %d, throttled %d, failed %d, dropped %d",
            comm.available and "ready" or "unavailable", comm.restricted and " (currently restricted)" or "",
            c.sent, c.received, c.malformed, c.throttled, c.failed, c.dropped)
    end
    if ns.rollsHidden then
        lines[#lines + 1] = "Roll results were hidden by the game in this context; games relied on unverified addon reports."
    end
    for _, w in ipairs(r.warnings) do lines[#lines + 1] = "|cffff6060" .. w .. "|r" end
    return lines
end
