-- Minimal test harness for Forever Game Hub. Loads the addon's non-UI files into a
-- fresh namespace per simulated client, so several "players" can talk to each other.
local H = { failures = 0, passed = 0, current = nil }

H.ROOT = "ForeverGameHub/"
H.ADDON_FILES = {
    "Core/Namespace.lua",
    "Core/Settings.lua",
    "Core/Stats.lua",
    "Core/Protocol.lua",
    "Core/RollParser.lua",
    "Core/Compat.lua",
    "Core/Comm.lua",
    "Core/Hub.lua",
    "Games/DeathRoll/Session.lua",
    "Games/DeathRoll/DeathRoll.lua",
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
    ns.realmOverride = opts.realm or "Realm"
    ns.playerOverride = ns.Util.NormalizeName(player, ns.realmOverride)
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
    local net = { clients = {}, group = {}, outbox = {}, clock = clock or { t = 100 } }

    function net:Add(player, inGroup, opts)
        opts = opts or {}
        opts.clock = self.clock
        local ns = H.NewClient(player, opts)
        self.clients[#self.clients + 1] = ns
        if inGroup ~= false then self.group[ns] = true end
        local comm = ns.Comm
        comm.GroupChannel = function() return net.group[ns] and "PARTY" or nil end
        comm.InMyGroup = function(name)
            if not net.group[ns] then return false end
            for other in pairs(net.group) do
                if ns.Util.SameName(other.PlayerName(), name) then return true end
            end
            return false
        end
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
            if c.Util.SameName(c.PlayerName(), name) then return c end
        end
    end

    -- Delivers queued messages; `drop` can filter (return true to drop) to simulate loss.
    function net:Deliver(drop)
        while #self.outbox > 0 do
            local m = table.remove(self.outbox, 1)
            local recipients = {}
            if m.channel == "WHISPER" then
                local target = self:Find(m.from.Util.NormalizeName(m.target, "Realm"))
                if target then recipients[1] = target end
            else
                for c in pairs(self.group) do
                    if c ~= m.from then recipients[#recipients + 1] = c end
                end
            end
            for _, c in ipairs(recipients) do
                if not (drop and drop(m, c)) then
                    c.Comm:OnAddonMessage(c.Protocol.PREFIX, m.payload, m.channel, m.from.PlayerName())
                end
            end
        end
    end

    -- Simulates Blizzard announcing a roll to the clients listed in `seenBy` (default: everyone).
    function net:Roll(player, value, max, seenBy)
        local text = string.format("%s rolls %d (1-%d)", player, value, max)
        for _, c in ipairs(seenBy or self.clients) do
            c.Hub:HandleSystemMessage(text)
        end
    end

    function net:Tick(seconds)
        self.clock.t = self.clock.t + seconds
        for _, c in ipairs(self.clients) do c.Hub:Tick(c.Now()) end
    end

    return net
end

return H
