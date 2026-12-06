local H = ...

local function party(...)
    local net = H.NewNetwork()
    local clients = {}
    for i, name in ipairs({ ... }) do clients[i] = net:Add(name) end
    return net, unpack(clients)
end

local function has(list, value)
    for _, v in ipairs(list) do if v == value then return true end end
    return false
end

local function withRandomRoll(fn)
    local calls = {}
    local saved = _G.RandomRoll
    _G.RandomRoll = function(lo, hi) calls[#calls + 1] = { lo, hi } end
    local ok, err = pcall(fn, calls)
    _G.RandomRoll = saved
    if not ok then error(err, 0) end
end

H.test("full game between two addon users with a party spectator", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("bob", "100"))
    H.eq(s.guest, "Bob-Realm")
    net:Deliver()
    H.ok(has(bob.events, "invited"))
    H.ok(has(cara.events, "invited"), "spectator sees the challenge")
    H.eq(cara.DeathRoll.sessions[s.id].role, "spectator")
    H.ok(H.contains(bob.printed, "challenges you"))
    H.eq(#cara.printed, 0, "spectators get no chat spam")

    H.ok(bob.DeathRoll:Accept())
    net:Deliver()
    H.eq(alice.DeathRoll.sessions[s.id].status, "active")
    H.eq(cara.DeathRoll.sessions[s.id].status, "active")

    withRandomRoll(function(calls)
        H.eq(select(2, bob.DeathRoll:Roll()), "It's Alice's turn.")
        H.ok(alice.DeathRoll:Roll())
        H.eq(calls[1][1], 1)
        H.eq(calls[1][2], 100)
    end)

    net:Roll("Alice", 40, 100)
    net:Deliver()
    net:Roll("Bob", 1, 40)
    net:Deliver()
    for _, c in ipairs({ alice, bob, cara }) do
        local cs = c.DeathRoll.sessions[s.id]
        H.eq(cs.status, "finished")
        H.eq(cs.winner, "Alice-Realm")
        H.ok(cs:IsVerified(), "all rolls came from /roll")
        H.ok(has(c.events, "finished"))
    end
    H.eq(alice.stats.db.wins, 1)
    H.eq(bob.stats.db.losses, 1)
    H.eq(cara.stats.db.games, 0, "spectators don't record stats")
    H.ok(H.contains(alice.printed, "You won the Death Roll vs Bob"))
end)

H.test("messages from non-participants are ignored", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    local P = bob.Protocol
    -- Eve pretends Alice rolled a 1, invites as someone else, and cancels Alice's game.
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "ROL", s.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 1, 100, "i")), "PARTY", "Eve")
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "INV", "fake", "Alice-Realm", "Bob-Realm", 100, "i")), "PARTY", "Eve")
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "CAN", s.id, "x")), "PARTY", "Eve")
    local bs = bob.DeathRoll.sessions[s.id]
    H.eq(bs.status, "active")
    H.eq(bs.pending, nil)
    H.eq(bob.DeathRoll.sessions.fake, nil)
end)

H.test("rolls from the wrong player or range don't count", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    net:Roll("Bob", 1, 100)
    net:Roll("Alice", 1, 1000)
    H.eq(alice.DeathRoll.sessions[s.id].step, 0)
    H.ok(H.contains(alice.printed, "That roll didn't count. Roll 1-100."))
end)

H.test("a busy player auto-declines a second challenge", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    alice.DeathRoll:Challenge("Bob", 100)
    net:Deliver()
    local s2 = assert(cara.DeathRoll:Challenge("Bob", 50))
    net:Deliver()
    H.eq(cara.DeathRoll.sessions[s2.id].status, "declined")
    H.ok(H.contains(cara.printed, "already in a game"))
    H.eq(bob.DeathRoll:PendingInvite().host, "Alice-Realm")
end)

H.test("decline, cancel and expiry", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Decline()
    net:Deliver()
    H.eq(alice.DeathRoll.sessions[s.id].status, "declined")

    local s2 = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    H.ok(bob.DeathRoll:Cancel())
    net:Deliver()
    H.eq(alice.DeathRoll.sessions[s2.id].status, "cancelled")
    H.eq(alice.DeathRoll:MyGame(), nil)

    local s3 = assert(alice.DeathRoll:Challenge("Bob", 100))
    net.outbox = {} -- the invite is lost
    net:Tick(alice.Settings.Get("inviteTimeout"))
    H.eq(alice.DeathRoll.sessions[s3.id].status, "expired")
    H.ok(has(alice.events, "expired"))
end)

H.test("a roll the client never saw is applied as unverified after the grace period", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    net:Roll("Alice", 30, 100, { alice }) -- Bob's client doesn't get the system message
    net:Deliver()
    local bs = bob.DeathRoll.sessions[s.id]
    H.ok(bs.pending, "waiting for a matching /roll")
    net:Tick(bob.Settings.Get("peerGrace"))
    H.eq(bs.max, 30)
    H.ok(not bs:IsVerified())
    H.ok(H.contains({ bob.DeathRoll.DescribeStatus(bs, bob.PlayerName()) }, "could not be verified"))
    net:Roll("Bob", 1, 30)
    net:Deliver()
    H.eq(bs.status, "finished")
    H.eq(bob.stats.db.unverifiedGames, 1)
    H.eq(alice.stats.db.unverifiedGames, 0)
end)

H.test("a spectator who joins mid-game resyncs from roll reports", function()
    local net, alice, bob = party("Alice", "Bob")
    local dave = net:Add("Dave", false)
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    net:Roll("Alice", 500, 1000, { alice, bob })
    net:Roll("Bob", 200, 500, { alice, bob })
    net:Deliver()

    net.group[dave] = true
    net:Roll("Alice", 50, 200)
    net:Deliver()
    local ds = dave.DeathRoll.sessions[s.id]
    H.ok(ds, "session bootstrapped from a roll report")
    H.eq(ds.role, "spectator")
    H.eq(ds.status, "active")
    H.eq(ds.step, 3)
    H.eq(ds.max, 50)
    H.ok(ds.resynced)
    net:Roll("Bob", 1, 50)
    net:Deliver()
    H.eq(ds.status, "finished")
    H.eq(ds.winner, "Alice-Realm")
    H.ok(has(dave.events, "finished"))
end)

H.test("manual game against a player without the addon", function()
    local net, alice = party("Alice")
    local s = assert(alice.DeathRoll:Challenge("Zed", 100, true))
    H.eq(s.status, "active")
    H.ok(s.manual)
    H.ok(has(alice.events, "started"))
    net:Roll("Alice", 60, 100)
    net:Roll("Zed", 1, 60)
    H.eq(s.status, "finished")
    H.eq(s.winner, "Alice-Realm")
    H.eq(alice.stats.db.wins, 1)
end)

H.test("manual games still work when addon messaging is unavailable", function()
    local net, alice = party("Alice")
    alice.Comm.available = false
    local ok, err = alice.DeathRoll:Challenge("Bob", 100)
    H.eq(ok, nil)
    H.ok(err:find("manual", 1, true))
    H.ok(alice.DeathRoll:Challenge("Bob", 100, true))
end)

H.test("challenge validation and rematch", function()
    local net, alice, bob = party("Alice", "Bob")
    H.eq(select(2, alice.DeathRoll:Challenge(nil, 100)), "Choose an opponent: type a name or target a player.")
    H.eq(select(2, alice.DeathRoll:Challenge("alice", 100)), "You can't death roll yourself.")
    H.ok(select(2, alice.DeathRoll:Challenge("Bob", 1)):find("whole number", 1, true))
    local s = assert(alice.DeathRoll:Challenge("Bob", 77))
    H.eq(select(2, alice.DeathRoll:Challenge("Bob", 77)), "Finish, decline or /fgh cancel your current game first.")
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    net:Roll("Alice", 1, 77)
    net:Deliver()
    H.eq(s.status, "finished")
    local r = assert(bob.DeathRoll:Rematch())
    H.eq(r.host, "Bob-Realm")
    H.eq(r.guest, "Alice-Realm")
    H.eq(r.limit, 77)
end)

H.test("duplicate deliveries don't double-apply", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    local inv = net.outbox[1]
    net:Deliver()
    bob.Comm:OnAddonMessage("FGHub", inv.payload, "PARTY", "Alice")
    H.eq(#bob.events, 1)
    bob.DeathRoll:Accept()
    net:Deliver()
    net:Roll("Alice", 10, 100)
    local rol = net.outbox[1]
    net:Deliver()
    bob.Comm:OnAddonMessage("FGHub", rol.payload, "PARTY", "Alice")
    local bs = bob.DeathRoll.sessions[s.id]
    H.eq(bs.step, 1)
    H.eq(bs.pending, nil)
end)

local function rol(c, from, channel, ...)
    local P = c.Protocol
    c.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "ROL", ...)), channel or "PARTY", from)
end

local function fromPlayer(c)
    return function(m) return m.from == c end
end

H.test("a lost acceptance is retried once, then the guest is released", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    local bs = bob.DeathRoll.sessions[s.id]
    H.eq(bs.status, "accepting")
    H.ok(H.contains({ bob.DeathRoll.DescribeStatus(bs, bob.PlayerName()) }, "Waiting for Alice to confirm"))
    net:Deliver(fromPlayer(bob)) -- every message from Bob is lost
    net:Tick(5)
    H.eq(#net.outbox, 1, "acceptance resent")
    net:Deliver(fromPlayer(bob))
    net:Tick(bob.Settings.Get("acceptTimeout"))
    H.eq(bs.status, "expired")
    H.eq(bs.reason, "noconfirm")
    H.eq(bob.DeathRoll:MyGame(), nil, "guest is free to play again")
    H.ok(H.contains(bob.printed, "never confirmed the start"))
end)

H.test("an acceptance arriving after the invite expired closes the guest's game", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    local held = net.outbox
    net.outbox = {}
    net.clock.t = net.clock.t + alice.Settings.Get("inviteTimeout")
    alice.Hub:Tick(alice.Now())
    H.eq(alice.DeathRoll.sessions[s.id].status, "expired")
    net.outbox = held
    net:Deliver()
    H.eq(bob.DeathRoll.sessions[s.id].status, "cancelled")
    H.eq(bob.DeathRoll:MyGame(), nil)
    H.ok(H.contains(bob.printed, "had already expired"))
end)

H.test("a report that starts the game ignores an earlier roll with a different value", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver(function(m) return m.payload:find("STA", 1, true) ~= nil end) -- the confirmation is lost
    local bs = bob.DeathRoll.sessions[s.id]
    H.eq(bs.status, "accepting")
    H.eq(alice.DeathRoll.sessions[s.id].status, "active")
    net:Roll("Alice", 42, 100) -- Bob's client sees it before it knows the game started
    H.eq(bs.step, 0)
    -- Alice's report (claiming a different value) arrives and starts the game for Bob.
    net.outbox = {}
    rol(bob, "Alice", "PARTY", s.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 7, 100, "i")
    H.eq(bs.status, "active")
    net:Tick(10)
    H.eq(bs.step, 1)
    H.eq(bs.max, 7, "the 42 can't be told apart from a stray roll made before the game started")
    H.ok(not bs:IsVerified())
end)

H.test("a report that starts the game uses an earlier roll with the same value as seen", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver(function(m) return m.payload:find("STA", 1, true) ~= nil end)
    local bs = bob.DeathRoll.sessions[s.id]
    net:Roll("Alice", 42, 100)
    net.outbox = {}
    rol(bob, "Alice", "PARTY", s.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 42, 100, "i")
    H.eq(bs.step, 1)
    H.eq(bs.max, 42)
    H.ok(bs:IsVerified())
end)

H.test("a late spectator applies rolls it saw itself while resyncing", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000))
    net:Deliver(function(m, c) return c == cara end) -- Cara misses all metadata
    bob.DeathRoll:Accept()
    net:Deliver(function(m, c) return c == cara end)
    net:Roll("Alice", 500, 1000)
    net:Deliver(function(m, c) return c == cara end)
    net:Roll("Bob", 200, 500)
    net:Deliver()
    local cs = cara.DeathRoll.sessions[s.id]
    H.ok(cs, "bootstrapped from Bob's report")
    H.eq(cs.step, 2)
    H.eq(cs.max, 200)
    H.eq(cs:LastRoll().source, "system", "Bob's roll was seen locally")
    H.ok(cs.resynced, "the missed first step stays unverified")
    net:Roll("Alice", 20, 200)
    H.eq(cs.step, 3, "the buffered first roll was not re-used")
end)

H.test("stats wait until a reported finish can no longer be corrected", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    -- Bob's client misses Alice's real roll and only hears a report of a 1.
    rol(bob, "Alice", "PARTY", s.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 1, 100, "i")
    net:Tick(bob.Settings.Get("peerGrace"))
    local bs = bob.DeathRoll.sessions[s.id]
    H.eq(bs.status, "finished")
    H.eq(bob.stats.db.games, 0, "provisional finish not recorded yet")
    bob.Hub:HandleSystemMessage("Alice rolls 50 (1-100)")
    H.eq(bs.status, "active", "corrected by the real roll")
    bob.Hub:HandleSystemMessage("Bob rolls 1 (1-50)")
    H.eq(bs.status, "finished")
    H.eq(bob.stats.db.wins, 0)
    H.eq(bob.stats.db.losses, 1)
    H.eq(#bob.stats.db.history, 1)
end)

H.test("a provisional finish is recorded once confirmed or after the correction window", function()
    local net, alice, bob = party("Alice", "Bob")
    local s1 = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    rol(bob, "Alice", "PARTY", s1.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 1, 100, "i")
    net:Tick(bob.Settings.Get("peerGrace"))
    H.eq(bob.stats.db.wins, 0)
    bob.Hub:HandleSystemMessage("Alice rolls 1 (1-100)")
    H.eq(bob.stats.db.wins, 1, "recorded when the /roll confirms it")
    H.eq(bob.stats.db.unverifiedGames, 0)

    net.outbox = {}
    alice.DeathRoll:Cancel() -- Alice's client never saw the game end
    net:Deliver()
    H.eq(bob.DeathRoll.sessions[s1.id].status, "finished", "a finished game can't be cancelled")
    local s2 = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    rol(bob, "Alice", "PARTY", s2.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 1, 100, "i")
    net:Tick(bob.Settings.Get("peerGrace"))
    H.eq(bob.stats.db.wins, 1)
    net:Tick(bob.DeathRollSession.CONFIRM_WINDOW + 0.5)
    H.eq(bob.stats.db.wins, 2, "recorded once it can't be corrected any more")
    H.eq(bob.stats.db.unverifiedGames, 1)
end)

H.test("spectated games are dropped when a player leaves the group or the game goes idle", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    H.eq(cara.DeathRoll:FocusSession().id, s.id)
    net.group[bob] = nil
    cara.Fire("GROUP_CHANGED")
    H.eq(cara.DeathRoll.sessions[s.id], nil)
    H.eq(cara.DeathRoll:FocusSession(), nil)
    H.ok(has(cara.events, "removed"))
    H.ok(alice.DeathRoll.sessions[s.id], "players keep their own game")

    net.group[bob] = true
    net.outbox = {}
    alice.DeathRoll:Cancel()
    local s2 = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    H.ok(cara.DeathRoll.sessions[s2.id])
    net:Tick(cara.DeathRoll.SPECTATOR_IDLE + 1)
    H.eq(cara.DeathRoll.sessions[s2.id], nil, "idle tracker expired")
end)

H.test("players can't report the other player's rolls or force a game on someone", function()
    local net, alice, bob = party("Alice", "Bob")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    -- Bob claims Alice rolled a 1 on her own client.
    rol(alice, "Bob", "PARTY", s.id, "Alice-Realm", "Bob-Realm", 100, 1, "Alice-Realm", 1, 100, "i")
    rol(alice, "Bob", "PARTY", s.id, "Alice-Realm", "Bob-Realm", 100, 5, "Alice-Realm", 1, 100, "i")
    net:Tick(5)
    local as = alice.DeathRoll.sessions[s.id]
    H.eq(as.status, "active")
    H.eq(as.step, 0)
    H.eq(alice.stats.db.losses, 0)

    -- A stranger whispers a roll report for a game "between" Cara and Alice.
    local _, cara = party("Cara")
    rol(cara, "Mallory", "WHISPER", "zz", "Mallory-Realm", "Cara-Realm", 100, 1, "Mallory-Realm", 50, 100, "i")
    rol(cara, "Mallory", "WHISPER", "zy", "Cara-Realm", "Mallory-Realm", 100, 1, "Mallory-Realm", 50, 100, "i")
    H.eq(cara.DeathRoll:MyGame(), nil)
    H.eq(next(cara.DeathRoll.sessions), nil)
    -- Nor can strangers create spectator trackers for players outside our group.
    local P = cara.Protocol
    cara.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "INV", "zx", "Mallory-Realm", "Victim-Realm", 100, "i")), "WHISPER", "Mallory")
    H.eq(next(cara.DeathRoll.sessions), nil)
end)

local function agree(clients, id, step, max, label)
    for _, c in ipairs(clients) do
        local cs = c.DeathRoll.sessions[id]
        H.eq(cs.status, "active", label .. ": " .. c.PlayerName() .. " status")
        H.eq(cs.step, step, label .. ": " .. c.PlayerName() .. " step")
        H.eq(cs.max, max, label .. ": " .. c.PlayerName() .. " max")
        H.eq(cs:CurrentRoller(), clients[1].DeathRoll.sessions[id]:CurrentRoller(), label .. ": " .. c.PlayerName() .. " turn")
    end
end

local playToTheEnd

local function playAfterEarlyRoll(rollBeforeHostHearsAccept)
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local all = { alice, bob, cara }
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000))
    net:Deliver()
    if not rollBeforeHostHearsAccept then
        net:Roll("Alice", 700, 1000) -- before Bob accepts
        net:Tick(1)
    end
    bob.DeathRoll:Accept()
    if rollBeforeHostHearsAccept then
        net:Tick(1)
        net:Roll("Alice", 700, 1000) -- Bob accepted, but his ACCEPT hasn't reached Alice yet
    end
    net:Tick(1)
    net:Deliver()
    agree(all, s.id, 0, 1000, "after start")
    H.ok(alice.DeathRoll.sessions[s.id]:CurrentRoller() == "Alice-Realm", "the host rolls first")

    net:Roll("Alice", 400, 1000)
    net:Deliver()
    playToTheEnd(net, all, s.id)
end

-- From turn 1 (Alice rolled 400 of 1000) to Bob's losing roll, checking that every client agrees throughout.
function playToTheEnd(net, all, id)
    local alice = all[1]
    local s = { id = id }
    agree(all, s.id, 1, 400, "turn 1")
    net:Roll("Bob", 150, 400)
    net:Deliver()
    agree(all, s.id, 2, 150, "turn 2")
    net:Roll("Alice", 30, 150)
    net:Deliver()
    agree(all, s.id, 3, 30, "turn 3")
    net:Roll("Bob", 1, 30)
    net:Deliver()
    local hostFinal = alice.DeathRoll.sessions[s.id]
    for _, c in ipairs(all) do
        local cs = c.DeathRoll.sessions[s.id]
        H.eq(cs.status, "finished", c.PlayerName() .. " finished")
        H.eq(cs.step, 4, c.PlayerName() .. " final step")
        H.eq(cs.max, 30, c.PlayerName() .. " final max (the range of the losing roll)")
        H.eq(cs.winner, "Alice-Realm", c.PlayerName() .. " winner")
        H.eq(cs.loser, "Bob-Realm", c.PlayerName() .. " loser")
        H.eq(#cs.rolls, 4, c.PlayerName() .. " ignored the early roll")
        for _, field in ipairs({ "status", "step", "max", "winner", "loser" }) do
            H.eq(cs[field], hostFinal[field], c.PlayerName() .. " agrees with the host on final " .. field)
        end
    end
end

H.test("a host roll before the guest accepts doesn't count on any client", function()
    playAfterEarlyRoll(false)
end)

H.test("a host roll before the host hears the acceptance doesn't count on any client", function()
    playAfterEarlyRoll(true)
end)

-- START is lost and the host's stray /roll happened after the guest accepted: the first ROL starts the game for the
-- guest and the spectator, and only the reported roll itself may come from their buffers.
local function playAfterLostStart(lateSpectator)
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local all = { alice, bob, cara }
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000))
    net:Deliver(function(_, c) return lateSpectator and c == cara end)
    bob.DeathRoll:Accept()
    net:Tick(1)
    net:Roll("Alice", 700, 1000) -- stray: ACCEPT hasn't reached Alice yet
    net:Tick(1)
    net:Deliver(function(m, c)
        return m.payload:find("STA", 1, true) ~= nil or (lateSpectator and c == cara)
    end)
    H.eq(bob.DeathRoll.sessions[s.id].status, "accepting", "Bob is still waiting for START")
    if lateSpectator then
        H.eq(cara.DeathRoll.sessions[s.id], nil, "Cara has never heard of the game")
    end
    net:Roll("Alice", 400, 1000)
    net:Deliver()
    playToTheEnd(net, all, s.id)
end

H.test("a lost START with a stray host roll: guest and invited spectator start from the first report", function()
    playAfterLostStart(false)
end)

H.test("a lost START with a stray host roll: a late spectator without the invite agrees", function()
    playAfterLostStart(true)
end)

H.test("a bootstrap report whose roll wasn't seen locally is applied from the report", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local all = { alice, bob, cara }
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Tick(1)
    net:Roll("Alice", 700, 1000)
    net:Tick(1)
    net:Deliver(function(m) return m.payload:find("STA", 1, true) ~= nil end)
    net:Roll("Alice", 400, 1000, { alice }) -- only Alice's client sees her roll
    net:Deliver()
    net:Tick(10)
    playToTheEnd(net, all, s.id)
end)
