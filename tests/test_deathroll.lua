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
