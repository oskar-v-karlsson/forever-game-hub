local _, ns = ...
local Util, Protocol = ns.Util, ns.Protocol

-- Addon-message transport: registered prefix, throttled send queue, validation,
-- and explicit handling of throttled/restricted/failed sends.
local Comm = {
    handlers = {},
    queue = {},
    available = false,
    restricted = false,
    counters = { sent = 0, received = 0, malformed = 0, throttled = 0, failed = 0, dropped = 0, unknownGame = 0, versionMismatch = 0 },
}
ns.Comm = Comm

Comm.QUEUE_MAX = 40
Comm.QUEUE_TTL = 20 -- seconds a queued message stays relevant
Comm.SEND_INTERVAL = 0.25

local function enumValue(enumName, key)
    local e = _G.Enum and _G.Enum[enumName]
    return e and e[key]
end

function Comm.ClassifyRegister(result)
    if result == true or result == nil then return true end
    if result == false then return false end
    local success = enumValue("RegisterAddonMessagePrefixResult", "Success") or 0
    local duplicate = enumValue("RegisterAddonMessagePrefixResult", "DuplicatePrefix")
    return result == success or (duplicate ~= nil and result == duplicate)
end

-- Maps SendAddonMessage's return (boolean on old clients, Enum.SendAddonMessageResult on new ones).
function Comm.ClassifySend(result)
    if result == true or result == nil then return "ok" end
    if result == false then return "failed" end
    if result == (enumValue("SendAddonMessageResult", "Success") or 0) then return "ok" end
    if result == enumValue("SendAddonMessageResult", "AddonMessageThrottle")
        or result == enumValue("SendAddonMessageResult", "ChannelThrottle") then
        return "throttled"
    end
    if result == enumValue("SendAddonMessageResult", "AddOnMessageLockdown")
        or result == enumValue("SendAddonMessageResult", "AddonMessageLockdown") then
        return "restricted"
    end
    return "failed"
end

function Comm:Init()
    local chat = _G.C_ChatInfo
    if not (chat and chat.RegisterAddonMessagePrefix and chat.SendAddonMessage) then
        self.available = false
        return false
    end
    local ok, result = pcall(chat.RegisterAddonMessagePrefix, Protocol.PREFIX)
    self.available = ok and Comm.ClassifyRegister(result) or false
    if self.available and C_Timer and C_Timer.NewTicker and not self.ticker then
        self.ticker = C_Timer.NewTicker(Comm.SEND_INTERVAL, function() Comm:Flush() end)
    end
    return self.available
end

function Comm:RegisterHandler(gameId, fn)
    self.handlers[gameId] = fn
end

function Comm:SetRestricted(restricted)
    if self.restricted ~= restricted then
        self.restricted = restricted
        ns.Fire("COMM_STATE", restricted)
    end
end

function Comm:IsLockedDown()
    local chat = _G.C_ChatInfo
    if chat and type(chat.InChatMessagingLockdown) == "function" then
        local ok, locked = pcall(chat.InChatMessagingLockdown)
        return ok and locked == true
    end
    return false
end

function Comm:Send(gameId, msgType, channel, target, ...)
    local payload, err = Protocol.Encode(gameId, msgType, ...)
    if not payload then
        self.counters.failed = self.counters.failed + 1
        return false, err
    end
    if not self.available then return false, "unavailable" end
    if not channel then return false, "no_channel" end
    if #self.queue >= Comm.QUEUE_MAX then
        table.remove(self.queue, 1)
        self.counters.dropped = self.counters.dropped + 1
    end
    self.queue[#self.queue + 1] = { payload = payload, channel = channel, target = target, at = ns.Now() }
    if not self.ticker then self:Flush() end
    return true
end

-- Sends one queued message per call so we stay well inside Blizzard's addon-message throttle.
function Comm:Flush()
    local item = self.queue[1]
    if not item then return end
    if ns.Now() - item.at > Comm.QUEUE_TTL then
        table.remove(self.queue, 1)
        self.counters.dropped = self.counters.dropped + 1
        return
    end
    if self:IsLockedDown() then
        self:SetRestricted(true)
        return
    end
    local ok, result = pcall(_G.C_ChatInfo.SendAddonMessage, Protocol.PREFIX, item.payload, item.channel, item.target)
    local status = ok and Comm.ClassifySend(result) or "failed"
    if status == "ok" then
        table.remove(self.queue, 1)
        self.counters.sent = self.counters.sent + 1
        self:SetRestricted(false)
    elseif status == "throttled" then
        self.counters.throttled = self.counters.throttled + 1
    elseif status == "restricted" then
        self:SetRestricted(true)
    else
        table.remove(self.queue, 1)
        self.counters.failed = self.counters.failed + 1
        ns.Fire("COMM_FAILED", item, result)
    end
end

function Comm.GroupChannel()
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    if IsInRaid and IsInRaid() then return "RAID" end
    if IsInGroup and IsInGroup() then return "PARTY" end
end

-- Unit tokens of the current group, including "player" (empty when not grouped).
function Comm.GroupUnits()
    local units = {}
    if IsInRaid and IsInRaid() then
        local n = GetNumGroupMembers and GetNumGroupMembers() or 0
        for i = 1, n do units[#units + 1] = "raid" .. i end
    elseif IsInGroup and IsInGroup() then
        units[1] = "player"
        local n = GetNumSubgroupMembers and GetNumSubgroupMembers() or 0
        for i = 1, n do units[#units + 1] = "party" .. i end
    end
    return units
end

-- The group member's name exactly as the client reports it (GetUnitName(unit, true)), or nil.
-- Matching is case-insensitive and works for two-word names with or without "-Realm".
function Comm.FindGroupMember(name)
    if type(name) ~= "string" or not GetUnitName then return nil end
    for _, unit in ipairs(Comm.GroupUnits()) do
        local ok, full = pcall(GetUnitName, unit, true)
        if ok and type(full) == "string" and not ns.IsSecret(full) and Util.SameName(full, name) then
            return full, unit
        end
    end
end

-- Incoming names (addon senders, /roll text) may be the full "First Last" or only "First". Returns the full
-- name of the group member (or you, or your target) it matches: the full name case-insensitively, or the first
-- name when exactly one candidate has it. Otherwise the name is kept as given.
function Comm.CanonicalName(name)
    name = ns.Readable(name)
    if not name then return name end
    local units = Comm.GroupUnits()
    units[#units + 1] = "player"
    units[#units + 1] = "target"
    local short, realm = name:match("^([^%-]+)%-(.+)$")
    short = Util.Trim(short or name)
    local seen, firstMatch, firstCount = {}, nil, 0
    for _, unit in ipairs(units) do
        local full = ns.UnitFullName(unit)
        if full and not seen[full:lower()] then
            seen[full:lower()] = true
            if Util.SameName(full, name) then return full end
            local first = ns.UnitFirstName(unit)
            local fullRealm = full:match("%-(.+)$") or ns.PlayerRealm()
            local realmOk = not realm or (fullRealm and Util.SameRealm(realm, fullRealm))
            if first and realmOk and not short:find(" ", 1, true) and first:lower() == short:lower() then
                firstMatch, firstCount = full, firstCount + 1
            end
        end
    end
    if firstCount == 1 then return firstMatch end
    return name
end

function Comm.InMyGroup(name)
    if type(name) ~= "string" then return false end
    local function check(n)
        local ok, inGroup = pcall(function()
            return (UnitInParty and UnitInParty(n)) or (UnitInRaid and UnitInRaid(n))
        end)
        return ok and inGroup and true or false
    end
    if check(name) then return true end
    local realm = name:match("%-(.+)$")
    if (not realm or Util.SameRealm(realm, ns.PlayerRealm())) and check(Util.ShortName(name)) then
        return true
    end
    -- UnitInParty/UnitInRaid may not resolve every name format (e.g. two-word names), so also walk the group.
    return Comm.FindGroupMember(name) ~= nil
end

-- Group channel when the other player is in our group (so spectators see it), otherwise a whisper.
function Comm:SendTo(gameId, msgType, otherPlayer, ...)
    local channel = self.InMyGroup(otherPlayer) and self.GroupChannel()
    if channel then return self:Send(gameId, msgType, channel, nil, ...) end
    return self:Send(gameId, msgType, "WHISPER", Comm.CanonicalName(otherPlayer), ...)
end

function Comm:OnAddonMessage(prefix, text, channel, sender)
    if prefix ~= Protocol.PREFIX then return end
    if ns.IsSecret(text) or ns.IsSecret(sender) then
        self.counters.malformed = self.counters.malformed + 1
        return
    end
    self.lastSender = sender
    local from = Util.NormalizeName(Comm.CanonicalName(sender), ns.PlayerRealm())
    self.lastSenderResolved = from
    if not from then
        self.counters.malformed = self.counters.malformed + 1
        return
    end
    if Util.SameName(from, ns.PlayerName()) then return end -- our own group broadcast echoing back
    self.counters.received = self.counters.received + 1

    local msg, err, peerVersion = Protocol.Decode(text)
    if not msg then
        if err == "version" then
            self.counters.versionMismatch = self.counters.versionMismatch + 1
            if peerVersion > Protocol.VERSION and not self.warnedVersion then
                self.warnedVersion = true
                ns.Print(Util.ShortName(from) .. " uses a newer " .. ns.title .. ". Update to play together.")
            end
        else
            self.counters.malformed = self.counters.malformed + 1
        end
        return
    end
    local handler = self.handlers[msg.game]
    if not handler then
        self.counters.unknownGame = self.counters.unknownGame + 1
        return
    end
    handler(msg, from, channel)
end
