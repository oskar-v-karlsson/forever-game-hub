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

-- WoW character names are capitalized; realms are kept as typed.
function Util.CapitalizeName(name)
    if type(name) ~= "string" then return nil end
    name = Util.Trim(name)
    local short, rest = name:match("^([^%-]+)(.*)$")
    if not short then return name end
    return short:sub(1, 1):upper() .. short:sub(2):lower() .. rest
end

-- Returns "Name-Realm" (realm without spaces, hyphens or apostrophes) or "Name" when no realm is known.
function Util.NormalizeName(name, defaultRealm)
    if type(name) ~= "string" then return nil end
    name = Util.Trim(name)
    if name == "" then return nil end
    local short, realm = name:match("^([^%-]+)%-(.+)$")
    if not short then
        short, realm = name, defaultRealm
    end
    if realm then realm = realm:gsub("[%s%-']", "") end
    if not realm or realm == "" then return short end
    return short .. "-" .. realm
end

function Util.ShortName(name)
    if type(name) ~= "string" then return "?" end
    return name:match("^([^%-]+)") or name
end

function Util.SameName(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    return a:lower() == b:lower()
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

function ns.PlayerRealm()
    if ns.realmOverride then return ns.realmOverride end
    return GetNormalizedRealmName and GetNormalizedRealmName() or nil
end

function ns.PlayerName()
    if ns.playerOverride then return ns.playerOverride end
    local name = UnitName and UnitName("player")
    return Util.NormalizeName(name, ns.PlayerRealm())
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
