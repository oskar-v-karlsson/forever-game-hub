-- Minimal test harness for Forever Game Hub. Loads the addon's non-UI files into a
-- fresh namespace per simulated client, so several "players" can talk to each other.
local H = { failures = 0, passed = 0, current = nil }

H.ROOT = "ForeverGameHub/"
H.ADDON_FILES = {
    "Core/Namespace.lua",
    "Core/Hash.lua",
    "Core/Settings.lua",
    "Core/Stats.lua",
    "Core/Ledger.lua",
    "Core/Protocol.lua",
    "Core/RollParser.lua",
    "Core/Compat.lua",
    "Core/Comm.lua",
    "Core/Hub.lua",
    "Games/DeathRoll/Session.lua",
    "Games/DeathRoll/DeathRoll.lua",
    "Games/Blackjack/Rules.lua",
    "Games/Blackjack/Blackjack.lua",
    "Core/Slash.lua",
}

function H.test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        H.passed = H.passed + 1
    else
        H.failures = H.failures + 1
        print("FAIL " .. (H.current or "") .. " :: " .. name .. "\n" .. tostring(err))
    end
end

local function fmt(v) return type(v) == "string" and string.format("%q", v) or tostring(v) end

function H.eq(actual, expected, msg)
    if actual ~= expected then
        error((msg and msg .. ": " or "") .. "expected " .. fmt(expected) .. ", got " .. fmt(actual), 2)
    end
end

function H.ok(v, msg)
    if not v then error(msg or "expected truthy value", 2) end
end

function H.contains(list, needle)
    for _, line in ipairs(list) do
        if tostring(line):find(needle, 1, true) then return true end
    end
    return false
end

-- Creates an isolated addon namespace acting as one player.
function H.NewClient(player, opts)
    opts = opts or {}
    local ns = {}
    for _, file in ipairs(H.ADDON_FILES) do
        local chunk = assert(loadfile(H.ROOT .. file))
        chunk("ForeverGameHub", ns)
    end
    if not opts.forever then
        ns.realmOverride = opts.realm or "Realm"
        ns.playerOverride = ns.Util.NormalizeName(player, ns.realmOverride)
    end
    ns.clock = opts.clock or { t = 100 }
    ns.Now = function() return ns.clock.t end
    ns.ServerTime = function() return 1700000000 + ns.clock.t end
    ns.printed = {}
    ns.Print = function(msg) ns.printed[#ns.printed + 1] = tostring(msg) end
    ns.events = {}
    ns.On("DEATHROLL", function(kind, s) ns.events[#ns.events + 1] = kind end)
    ns.InitDB({}, {})
    ns.Comm.available = true
    return ns
end

-- A fake party: routes addon messages between clients and broadcasts /roll results.
function H.NewNetwork(clock)
    local net = { clients = {}, group = {}, outbox = {}, clock = clock or { t = 100 }, real = {} }

    -- Forever clients (opts.forever): UnitName returns (first, surname), GetNormalizedRealmName returns "",
    -- and UnitInParty doesn't recognise names. Each client's view of the unit APIs is installed while it runs.
    local API = { "UnitName", "GetUnitName", "GetNormalizedRealmName", "IsInGroup", "IsInRaid",
        "GetNumSubgroupMembers", "UnitExists", "UnitIsPlayer", "UnitInParty", "UnitInRaid" }
    function net:Units(c)
        local units = { player = c }
        if self.group[c] then
            local i = 0
            for _, other in ipairs(self.clients) do
                if other ~= c and self.group[other] then i = i + 1 units["party" .. i] = other end
            end
        end
        if c.target then units.target = c.target end
        return units
    end
    function net:As(c, fn, ...)
        if not c.forever then return fn(...) end
        local saved = {}
        for _, k in ipairs(API) do saved[k] = _G[k] end
        local units = self:Units(c)
        local count = 0
        for k in pairs(units) do if k:find("^party") then count = count + 1 end end
        _G.UnitName = function(u) local o = units[u] if o then return o.forever[1], o.forever[2] end end
        _G.GetUnitName = function(u) local o = units[u] if o then return o.fullName end end
        _G.GetNormalizedRealmName = function() return "" end
        _G.IsInGroup = function() return net.group[c] and true or false end
        _G.IsInRaid = function() return false end
        _G.GetNumSubgroupMembers = function() return count end
        _G.UnitExists = function(u) return units[u] ~= nil end
        _G.UnitIsPlayer = function(u) return units[u] ~= nil end
        _G.UnitInParty = function() return false end
        _G.UnitInRaid = function() return nil end
        local results = { pcall(fn, ...) }
        for _, k in ipairs(API) do _G[k] = saved[k] end
        if not results[1] then error(results[2], 0) end
        return unpack(results, 2)
    end
    function net:NameOf(c) return c.fullName or c.PlayerName() end

    function net:Add(player, inGroup, opts)
        opts = opts or {}
        opts.clock = self.clock
        local ns = H.NewClient(player, opts)
        self.clients[#self.clients + 1] = ns
        if inGroup ~= false then self.group[ns] = true end
        if opts.forever then
            ns.forever = { player:match("^(%S+) (%S+)$") }
            ns.fullName = player
            ns.senderName = opts.sender == "first" and ns.forever[1] or player
            local realTarget = ns.TargetName
            ns.TargetName = function() return net:As(ns, realTarget) end
            local realPlayer = ns.PlayerName
            ns.PlayerName = function() return net:As(ns, realPlayer) end
        end
        local comm = ns.Comm
        comm.GroupChannel = function() return net.group[ns] and "PARTY" or nil end
        if not opts.forever then comm.InMyGroup = function(name)
            if not net.group[ns] then return false end
            for other in pairs(net.group) do
                if ns.Util.SameName(net:NameOf(other), name) then return true end
            end
            return false
        end end
        function comm:Send(gameId, msgType, channel, target, ...)
            local payload, err = ns.Protocol.Encode(gameId, msgType, ...)
            if not payload then return false, err end
            if not self.available then return false, "unavailable" end
            net.outbox[#net.outbox + 1] = { from = ns, channel = channel, target = target, payload = payload }
            return true
        end
        return ns
    end

    function net:Find(name)
        for _, c in ipairs(self.clients) do
            if c.Util.SameName(self:NameOf(c), name) then return c end
        end
    end

    -- Delivers queued messages; `drop` can filter (return true to drop) to simulate loss.
    function net:Deliver(drop)
        while #self.outbox > 0 do
            local m = table.remove(self.outbox, 1)
            local recipients = {}
            if m.channel == "WHISPER" then
                local target = self:Find(m.from.forever and m.target or m.from.Util.NormalizeName(m.target, "Realm"))
                if target then recipients[1] = target end
            else
                for c in pairs(self.group) do
                    if c ~= m.from then recipients[#recipients + 1] = c end
                end
            end
            for _, c in ipairs(recipients) do
                if not (drop and drop(m, c)) then
                    net:As(c, c.Comm.OnAddonMessage, c.Comm, c.Protocol.PREFIX, m.payload, m.channel,
                        m.from.senderName or m.from.PlayerName())
                end
            end
        end
    end

    -- Simulates Blizzard announcing a roll to the clients listed in `seenBy` (default: everyone).
    function net:Roll(player, value, max, seenBy)
        local text = string.format("%s rolls %d (1-%d)", player, value, max)
        for _, c in ipairs(seenBy or self.clients) do
            net:As(c, c.Hub.HandleSystemMessage, c.Hub, text)
        end
    end

    function net:Tick(seconds)
        self.clock.t = self.clock.t + seconds
        for _, c in ipairs(self.clients) do net:As(c, c.Hub.Tick, c.Hub, c.Now()) end
    end

    return net
end

return H
