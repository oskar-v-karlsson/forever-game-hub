local H = ...

local function withGlobals(globals, fn)
    local saved = {}
    for k, v in pairs(globals) do
        saved[k] = _G[k]
        _G[k] = v
    end
    local ok, err = pcall(fn)
    for k in pairs(globals) do _G[k] = saved[k] end
    if not ok then error(err, 0) end
end

local ENUM = {
    SendAddonMessageResult = { Success = 0, AddonMessageThrottle = 3, AddOnMessageLockdown = 9, InvalidChannel = 5 },
    RegisterAddonMessagePrefixResult = { Success = 0, DuplicatePrefix = 1, InvalidPrefix = 2 },
}

local function fakeChat(results, lockdown)
    local chat = { sent = {}, registered = {} }
    function chat.RegisterAddonMessagePrefix(p) chat.registered[#chat.registered + 1] = p; return 0 end
    function chat.SendAddonMessage(prefix, text, channel, target)
        chat.sent[#chat.sent + 1] = { prefix = prefix, text = text, channel = channel, target = target }
        return table.remove(results, 1)
    end
    function chat.InChatMessagingLockdown() return lockdown.on end
    return chat
end

H.test("ClassifySend understands booleans and enum results", function()
    withGlobals({ Enum = ENUM }, function()
        local Comm = H.NewClient("Alice").Comm
        H.eq(Comm.ClassifySend(true), "ok")
        H.eq(Comm.ClassifySend(nil), "ok")
        H.eq(Comm.ClassifySend(false), "failed")
        H.eq(Comm.ClassifySend(0), "ok")
        H.eq(Comm.ClassifySend(3), "throttled")
        H.eq(Comm.ClassifySend(9), "restricted")
        H.eq(Comm.ClassifySend(5), "failed")
        H.ok(Comm.ClassifyRegister(1), "duplicate prefix is fine")
        H.ok(not Comm.ClassifyRegister(2))
    end)
end)

H.test("Init registers the prefix and Send delivers through C_ChatInfo", function()
    local lockdown = { on = false }
    local chat = fakeChat({ 0 }, lockdown)
    withGlobals({ Enum = ENUM, C_ChatInfo = chat }, function()
        local ns = H.NewClient("Alice")
        ns.Comm.available = false
        H.ok(ns.Comm:Init())
        H.eq(chat.registered[1], "FGHub")
        H.ok(ns.Comm:Send("DR", "ACC", "WHISPER", "Bob-Realm", "id1"))
        H.eq(chat.sent[1].text, "1^DR^ACC^id1")
        H.eq(chat.sent[1].channel, "WHISPER")
        H.eq(ns.Comm.counters.sent, 1)
    end)
end)

H.test("throttled sends stay queued and are retried", function()
    local lockdown = { on = false }
    local chat = fakeChat({ 3, 0 }, lockdown)
    withGlobals({ Enum = ENUM, C_ChatInfo = chat }, function()
        local ns = H.NewClient("Alice")
        ns.Comm:Send("DR", "ACC", "PARTY", nil, "id1")
        H.eq(ns.Comm.counters.throttled, 1)
        H.eq(#ns.Comm.queue, 1)
        ns.Comm:Flush()
        H.eq(#ns.Comm.queue, 0)
        H.eq(ns.Comm.counters.sent, 1)
    end)
end)

H.test("lockdown marks messaging restricted and holds the queue", function()
    local lockdown = { on = true }
    local chat = fakeChat({ 0 }, lockdown)
    withGlobals({ Enum = ENUM, C_ChatInfo = chat }, function()
        local ns = H.NewClient("Alice")
        local states = {}
        ns.On("COMM_STATE", function(r) states[#states + 1] = r end)
        ns.Comm:Send("DR", "ACC", "PARTY", nil, "id1")
        H.eq(#chat.sent, 0)
        H.ok(ns.Comm.restricted)
        lockdown.on = false
        ns.Comm:Flush()
        H.eq(#chat.sent, 1)
        H.ok(not ns.Comm.restricted)
        H.eq(states[1], true)
        H.eq(states[2], false)
    end)
end)

H.test("failed sends are dropped and reported; stale queue entries expire", function()
    local lockdown = { on = false }
    local chat = fakeChat({ 5 }, lockdown)
    withGlobals({ Enum = ENUM, C_ChatInfo = chat }, function()
        local ns = H.NewClient("Alice")
        local failed = 0
        ns.On("COMM_FAILED", function() failed = failed + 1 end)
        ns.Comm:Send("DR", "ACC", "PARTY", nil, "id1")
        H.eq(failed, 1)
        H.eq(#ns.Comm.queue, 0)

        ns.Comm.ticker = true -- pretend a ticker owns flushing
        ns.Comm:Send("DR", "ACC", "PARTY", nil, "id2")
        ns.clock.t = ns.clock.t + ns.Comm.QUEUE_TTL + 1
        ns.Comm:Flush()
        H.eq(#ns.Comm.queue, 0)
        H.eq(ns.Comm.counters.dropped, 1)
    end)
end)

H.test("Send refuses when messaging is unavailable", function()
    local ns = H.NewClient("Alice")
    ns.Comm.available = false
    local ok, err = ns.Comm:Send("DR", "ACC", "PARTY", nil, "x")
    H.eq(ok, false)
    H.eq(err, "unavailable")
end)

H.test("incoming messages: malformed, version, echo, unknown game, secret values", function()
    local ns = H.NewClient("Alice")
    local Comm = ns.Comm
    Comm:OnAddonMessage("OtherPrefix", "1^DR^ACC^x", "PARTY", "Bob")
    H.eq(Comm.counters.received, 0)
    Comm:OnAddonMessage("FGHub", "garbage", "PARTY", "Bob")
    H.eq(Comm.counters.malformed, 1)
    Comm:OnAddonMessage("FGHub", "2^DR^ACC^x", "PARTY", "Bob")
    H.eq(Comm.counters.versionMismatch, 1)
    H.ok(H.contains(ns.printed, "newer Forever Game Hub"))
    Comm:OnAddonMessage("FGHub", "2^DR^ACC^x", "PARTY", "Bob")
    H.eq(#ns.printed, 1, "version warning is shown once")
    Comm:OnAddonMessage("FGHub", "1^ZZ^HI", "PARTY", "Bob")
    H.eq(Comm.counters.unknownGame, 1)
    local before = Comm.counters.received
    Comm:OnAddonMessage("FGHub", "1^DR^ACC^x", "PARTY", "Alice")
    H.eq(Comm.counters.received, before, "own echo ignored")

    withGlobals({ issecretvalue = function(v) return v == "SECRET" end }, function()
        Comm:OnAddonMessage("FGHub", "SECRET", "PARTY", "Bob")
        H.eq(Comm.counters.malformed, 2)
    end)
end)

H.test("hub registers additional games that receive their own messages", function()
    local ns = H.NewClient("Alice")
    local got = {}
    local game = { id = "TRIV", name = "Trivia" }
    function game:OnMessage(msg, sender) got[#got + 1] = { msg = msg, sender = sender } end
    function game:OnSystemRoll(name, value) got.roll = { name, value } end
    ns.Hub:RegisterGame(game)
    H.eq(#ns.Hub:GetGames(), 3, "Death Roll, Blackjack and the new game")
    ns.Comm:OnAddonMessage("FGHub", "1^TRIV^Q^42", "PARTY", "Bob")
    H.eq(#got, 1)
    H.eq(got[1].msg.type, "Q")
    H.eq(got[1].msg.args[1], "42")
    H.eq(got[1].sender, "Bob-Realm")
    ns.Hub:HandleSystemMessage("Bob rolls 3 (1-6)")
    H.eq(got.roll[1], "Bob-Realm")
    H.eq(got.roll[2], 3)
end)

H.test("hub rejects invalid or duplicate game definitions", function()
    local ns = H.NewClient("Alice")
    H.ok(not pcall(ns.Hub.RegisterGame, ns.Hub, { id = "DR", name = "Again" }))
    H.ok(not pcall(ns.Hub.RegisterGame, ns.Hub, { id = "bad id", name = "X" }))
    H.ok(not pcall(ns.Hub.RegisterGame, ns.Hub, { id = "TOOLONGID", name = "X" }))
    H.ok(not pcall(ns.Hub.RegisterGame, ns.Hub, { id = "NONAME" }))
end)

H.test("hidden (secret) roll messages are flagged once", function()
    local ns = H.NewClient("Alice")
    withGlobals({ issecretvalue = function() return true end }, function()
        ns.Hub:HandleSystemMessage("Bob rolls 3 (1-6)")
        ns.Hub:HandleSystemMessage("Bob rolls 3 (1-6)")
    end)
    H.ok(ns.rollsHidden)
    H.eq(#ns.printed, 1)
end)

H.test("compat check reports Forever and missing APIs", function()
    local ns = H.NewClient("Alice")
    withGlobals({
        GetBuildInfo = function() return "1.60.1", "12345", "Jan 1 2026", 16001 end,
        C_ChatInfo = { SendAddonMessage = function() end, RegisterAddonMessagePrefix = function() end },
        RandomRoll = function() end,
        RANDOM_ROLL_RESULT = "%s rolls %d (%d-%d)",
    }, function()
        local r = ns.Compat:Check()
        H.ok(r.isForever)
        H.ok(r.addonMessages)
        H.eq(#r.warnings, 0)
    end)
    withGlobals({ GetBuildInfo = function() return "11.0", "1", "", 110000 end }, function()
        local r = ns.Compat:Check()
        H.ok(not r.isForever)
        H.ok(H.contains(r.warnings, "not WoW Forever"))
        H.ok(H.contains(r.warnings, "manual games"))
    end)
    H.ok(H.contains(ns.Compat:StatusLines(), "Forever client: no"))
end)
