local ADDON_NAME, ns = ...

ns.name = ADDON_NAME
ns.title = "Forever Game Hub"
-- The release workflow writes the real version into the zipped .toc.
local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
ns.version = getMetadata and getMetadata(ADDON_NAME, "Version") or "dev"

local Util = {}
ns.Util = Util

-- Plain-text split that keeps empty fields.
function Util.Split(s, sep)
    local out, start = {}, 1
    while true do
        local i, j = string.find(s, sep, start, true)
        if not i then
            out[#out + 1] = string.sub(s, start)
            return out
        end
        out[#out + 1] = string.sub(s, start, i - 1)
        start = j + 1
    end
end

function Util.Trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function Util.ToInt(v, lo, hi)
    local n = tonumber(v)
    if not n or n ~= n or n % 1 ~= 0 then return nil end
    if (lo and n < lo) or (hi and n > hi) then return nil end
    return n
end

-- Capitalizes each word of a typed name ("percy fawcett" -> "Percy Fawcett"); the realm is kept as typed.
-- Only for names the player typed: names from the client (UnitName, GetUnitName, addon senders) are used as-is.
function Util.CapitalizeName(name)
    if type(name) ~= "string" then return nil end
    name = Util.Trim(name)
    local short, rest = name:match("^([^%-]+)(.*)$")
    if not short then return name end
    short = Util.Trim(short):gsub("%s+", " "):gsub("(%S)(%S*)", function(first, tail)
        return first:upper() .. tail:lower()
    end)
    return short .. rest
end

-- Returns "Name-Realm" (realm without spaces, hyphens or apostrophes) or "Name" when no realm is known.
-- Forever names have two words ("Percy Fawcett"); the space and the name's case are kept.
function Util.NormalizeName(name, defaultRealm)
    if type(name) ~= "string" then return nil end
    name = Util.Trim(name)
    if name == "" then return nil end
    local short, realm = name:match("^([^%-]+)%-(.+)$")
    if not short then
        short, realm = name, defaultRealm
    end
    short = Util.Trim(short):gsub("%s+", " ")
    if short == "" then return nil end
    if realm then realm = realm:gsub("[%s%-']", "") end
    if not realm or realm == "" then return short end
    return short .. "-" .. realm
end

function Util.ShortName(name)
    if type(name) ~= "string" then return "?" end
    return name:match("^([^%-]+)") or name
end

-- Case-insensitive; a name without "-Realm" is treated as being on the player's realm.
function Util.SameName(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    local realm = ns.PlayerRealm and ns.PlayerRealm() or nil
    a, b = Util.NormalizeName(a, realm), Util.NormalizeName(b, realm)
    return a ~= nil and b ~= nil and a:lower() == b:lower()
end

-- Case-insensitive realm comparison that ignores spaces, hyphens and apostrophes.
function Util.SameRealm(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    return a:gsub("[%s%-']", ""):lower() == b:gsub("[%s%-']", ""):lower()
end

-- Tiny internal event bus so game logic never depends on UI code.
local listeners = {}

function ns.On(event, fn)
    listeners[event] = listeners[event] or {}
    table.insert(listeners[event], fn)
end

function ns.Fire(event, ...)
    local list = listeners[event]
    if not list then return end
    for i = 1, #list do
        local ok, err = pcall(list[i], ...)
        if not ok then ns.OnError(err) end
    end
end

function ns.OnError(err)
    if geterrorhandler then
        geterrorhandler()(err)
    else
        error(err, 0)
    end
end

function ns.Now()
    if GetTime then return GetTime() end
    return os.time()
end

function ns.ServerTime()
    if GetServerTime then return GetServerTime() end
    return os.time()
end

function ns.After(seconds, fn)
    if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) end
end

function ns.Print(msg)
    local text = "|cffffcc00" .. ns.title .. "|r: " .. tostring(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(text)
    else
        print(text)
    end
end

-- Strings only; secret or empty values become nil.
function ns.Readable(v)
    if type(v) ~= "string" or ns.IsSecret(v) or Util.Trim(v) == "" then return nil end
    return v
end

-- nil when the client has no realm name (Forever returns "").
function ns.PlayerRealm()
    if ns.realmOverride then return ns.realmOverride end
    local ok, realm = pcall(function() return GetNormalizedRealmName and GetNormalizedRealmName() end)
    return ok and ns.Readable(realm) or nil
end

-- The unit's full character name. Forever's UnitName returns (firstName, surname), not (name, realm),
-- so prefer GetUnitName(unit, true) and otherwise join UnitName's two returns with a space.
function ns.UnitFullName(unit)
    local ok, full = pcall(function() return GetUnitName and GetUnitName(unit, true) end)
    full = ok and ns.Readable(full) or nil
    if full then return full end
    local ok2, first, last = pcall(function() if UnitName then return UnitName(unit) end end)
    first = ok2 and ns.Readable(first) or nil
    if not first then return nil end
    last = ns.Readable(last)
    return last and (first .. " " .. last) or first
end

-- UnitName's first return (the first name), or nil.
function ns.UnitFirstName(unit)
    local ok, first = pcall(function() return UnitName and UnitName(unit) end)
    return ok and ns.Readable(first) or nil
end

function ns.PlayerName()
    if ns.playerOverride then return ns.playerOverride end
    return Util.NormalizeName(ns.UnitFullName("player"), ns.PlayerRealm())
end

function ns.TargetName()
    if UnitExists and UnitExists("target") and UnitIsPlayer and UnitIsPlayer("target") and GetUnitName then
        return GetUnitName("target", true)
    end
end

function ns.InCombat()
    if InCombatLockdown and InCombatLockdown() then return true end
    if UnitAffectingCombat and UnitAffectingCombat("player") then return true end
    return false
end

-- Midnight-era "secret values" (also active in Forever) cannot be compared or parsed by addon code.
function ns.IsSecret(value)
    local check = _G.issecretvalue
    return type(check) == "function" and check(value) and true or false
end

local idCounter = 0
function ns.NewId()
    idCounter = idCounter + 1
    return string.format("%x%03x%02x", ns.ServerTime() % 0xFFFFFF, math.random(0, 0xFFF), idCounter % 256)
end
