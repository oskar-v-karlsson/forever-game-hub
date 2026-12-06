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

-- Plays /rolls in order ({ "Alice", 40, 100 }, ...), delivering the reports after each.
local function rolls(net, list)
    for _, r in ipairs(list) do
        net:Roll(r[1], r[2], r[3])
        net:Deliver()
    end
end

-- Alice challenges Bob (1-100 for `wager`), Cara watches; Bob loses: Alice 40, Bob 1.
local function lostWager(wager)
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100, false, wager or 50))
    net:Deliver()
    assert(bob.DeathRoll:Accept())
    net:Deliver()
    rolls(net, { { "Alice", 40, 100 }, { "Bob", 1, 40 } })
    return net, alice, bob, cara, s
end

-- The winner accepts the loser's double or nothing; returns the linked game id.
local function doubleAccepted(net, alice, bob)
    assert(bob.DeathRoll:OfferDouble())
    net:Deliver()
    local link = assert(alice.DeathRoll:AnswerDouble(nil, true))
    net:Deliver() -- DNA + INV; Bob accepts automatically
    net:Deliver() -- ACC -> START
    return link.id
end

H.test("slash parses a trailing gold wager after the name and limit", function()
    local P = function(input)
        local words = {}
        for w in input:gmatch("%S+") do words[#words + 1] = w end
        return H.NewClient("Alice").Slash.ParseChallenge(words, 1)
    end
    local name, limit, wager = P("Percy Fawcett 1000 50g")
    H.eq(name, "Percy Fawcett")
    H.eq(limit, "1000")
    H.eq(wager, 50)
    name, limit, wager = P("50g")
    H.eq(name, nil)
    H.eq(limit, nil)
    H.eq(wager, 50)
    name, limit, wager = P("Percy Fawcett 1000")
    H.eq(wager, nil)
    local _, _, _, err = P("Percy Fawcett 1000 5.5g")
    H.ok(err and err:find("isn't a valid wager", 1, true), "5.5g is rejected")
    _, _, _, err = P("Percy 1000 -5g")
    H.ok(err, "negative wagers are rejected")

    local net, alice = party("Alice", "Bob")
    alice.TargetName = function() return "Bob" end
    alice.Slash.Handle("dr 50g")
    local s = alice.DeathRoll:MyGame()
    H.eq(s.wager, 50, "wager alone challenges the target")
    H.eq(s.limit, alice.Settings.Get("defaultLimit"))
    alice.Slash.Handle("cancel")
    alice.Slash.Handle("dr Bob 1000 5.5g")
    H.ok(H.contains(alice.printed, "\"5.5g\" isn't a valid wager"))
    H.eq(alice.DeathRoll:MyGame(), nil)
    alice.Slash.Handle("dr Bob 1000 75G")
    H.eq(alice.DeathRoll:MyGame().wager, 75)
    H.eq(alice.DeathRoll:MyGame().limit, 1000)
    net:Deliver()
end)

H.test("the wager travels in the invite; old invites mean no wager", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("Bob", 1000, false, "50g"))
    local msg = assert(alice.Protocol.Decode(net.outbox[1].payload))
    H.eq(msg.args[6], "50")
    H.eq(msg.args[7], s.id, "the first game starts its own chain")
    net:Deliver()
    H.eq(bob.DeathRoll.sessions[s.id].wager, 50)
    H.eq(cara.DeathRoll.sessions[s.id].wager, 50, "spectators see the stake")
    H.ok(H.contains(bob.printed, "challenges you to a Death Roll (1-1000 for 50g)"))
    alice.DeathRoll:Cancel()
    net:Deliver()

    -- No wager: the invite is exactly the old 5-field format.
    local s2 = assert(alice.DeathRoll:Challenge("Bob", 100))
    H.eq(#assert(alice.Protocol.Decode(net.outbox[#net.outbox].payload)).args, 5)
    net:Deliver()
    H.eq(bob.DeathRoll.sessions[s2.id].wager, 0)
    alice.DeathRoll:Cancel()
    net:Deliver()

    -- An invite from an older client without the extra fields.
    local P = bob.Protocol
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "INV", "old1", "Alice-Realm", "Bob-Realm", 100, "i")), "PARTY", "Alice-Realm")
    H.eq(bob.DeathRoll.sessions.old1.wager, 0)
    H.eq(bob.DeathRoll.sessions.old1.chain, "old1")
    -- A malformed wager is rejected rather than silently dropped.
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "INV", "bad1", "Alice-Realm", "Bob-Realm", 100, "i", "5.5")), "PARTY", "Alice-Realm")
    H.eq(bob.DeathRoll.sessions.bad1, nil)
end)

H.test("a declined double or nothing settles the original debt on both sides", function()
    local net, alice, bob, cara, s = lostWager(50)
    H.ok(H.contains(bob.printed, "You owe Alice 50g."))
    H.ok(H.contains(alice.printed, "Bob owes you 50g."))
    H.eq(alice.DeathRoll:CanOfferDouble(alice.DeathRoll.sessions[s.id]), nil, "the winner can't offer")
    assert(bob.DeathRoll:OfferDouble())
    H.eq(select(2, bob.DeathRoll:OfferDouble()), "Double or nothing was already offered for that game.")
    net:Deliver()
    H.ok(H.contains(alice.printed, "Bob offers double or nothing: 1-100 for 100g"))
    H.eq(cara.DeathRoll.sessions[s.id].don.state, "offered", "spectators see the offer")
    H.ok(has(cara.events, "double_offered"))
    H.eq(#bob.ledger:Open(), 0, "nothing is recorded while the offer is open")

    alice.Slash.Handle("decline")
    net:Deliver()
    H.ok(has(bob.events, "double_declined"))
    H.eq(cara.DeathRoll.sessions[s.id].don.state, "declined")
    net:Tick(1)
    local owe, owed = bob.ledger:Open()[1], alice.ledger:Open()[1]
    H.eq(owe.dir, "owe")
    H.eq(owe.amount, 50)
    H.eq(owe.opponent, "Alice-Realm")
    H.eq(owed.dir, "owed")
    H.eq(owed.opponent, "Bob-Realm")
    H.eq(#cara.ledger.db.entries, 0, "spectators record nothing")
    H.ok(H.contains(bob.printed, "Wager settled: you owe Alice 50g"))
end)

H.test("double or nothing: the debtor wins and the debt is cancelled", function()
    local net, alice, bob, cara, s = lostWager(50)
    local linkId = doubleAccepted(net, alice, bob)
    for _, c in ipairs({ alice, bob, cara }) do
        local link = c.DeathRoll.sessions[linkId]
        H.eq(link.status, "active")
        H.eq(link.wager, 100)
        H.eq(link.limit, 100, "same starting number")
        H.eq(link.chain, s.id)
        H.eq(link.debtor, "Bob-Realm")
        H.eq(c.DeathRoll.sessions[s.id].don.state, "accepted")
    end
    rolls(net, { { "Alice", 1, 100 } })
    net:Tick(bob.DeathRoll.DOUBLE_WINDOW)
    for _, c in ipairs({ alice, bob }) do
        H.eq(#c.ledger:Open(), 0, "nobody owes anything")
        H.eq(#c.ledger.db.entries, 1, "one entry per chain")
        H.eq(c.ledger.db.entries[1].dir, "none")
        H.eq(c.ledger.db.entries[1].step, 2)
    end
    H.eq(bob.DeathRoll:CanOfferDouble(bob.DeathRoll.sessions[linkId]), nil)
    H.eq(alice.DeathRoll:CanOfferDouble(alice.DeathRoll.sessions[linkId]), nil, "a cancelled debt can't be doubled")
end)

H.test("double or nothing: the debtor loses again and owes double; the chain continues", function()
    local net, alice, bob, _, s = lostWager(50)
    local linkId = doubleAccepted(net, alice, bob)
    rolls(net, { { "Alice", 30, 100 }, { "Bob", 1, 30 } })
    H.ok(H.contains(bob.printed, "You owe Alice 100g."))
    -- Unlimited chain: offer again for 200g, then the winner declines.
    assert(bob.DeathRoll:OfferDouble(linkId))
    net:Deliver()
    H.eq(alice.DeathRoll:PendingDouble().don.stake, 200)
    assert(alice.DeathRoll:AnswerDouble(nil, false))
    net:Deliver()
    net:Tick(1)
    local owe, owed = bob.ledger:Open(), alice.ledger:Open()
    H.eq(#owe, 1)
    H.eq(owe[1].amount, 100, "the final game decides; debts are replaced, not summed")
    H.eq(owe[1].chain, s.id)
    H.eq(owed[1].amount, 100)
    H.eq(owed[1].dir, "owed")
end)

H.test("an unanswered double or nothing times out as a decline", function()
    local net, alice, bob, _, s = lostWager(50)
    assert(bob.DeathRoll:OfferDouble())
    net:Deliver()
    net:Tick(alice.DeathRoll.DOUBLE_TIMEOUT)
    H.eq(alice.DeathRoll.sessions[s.id].don.state, "declined")
    net:Deliver(function() return true end) -- the timeout answer is lost too
    H.eq(bob.DeathRoll.sessions[s.id].don.state, "offered")
    net:Tick(bob.DeathRoll.DOUBLE_SLACK)
    H.eq(bob.DeathRoll.sessions[s.id].don.state, "declined")
    H.ok(H.contains(bob.printed, "Alice didn't answer your double or nothing"))
    net:Tick(1)
    H.eq(bob.ledger:Open()[1].amount, 50)
    H.eq(alice.ledger:Open()[1].amount, 50)
end)

H.test("without an offer the wager settles after the double-or-nothing window", function()
    local net, alice, bob = lostWager(50)
    net:Tick(alice.DeathRoll.DOUBLE_WINDOW - 1)
    H.eq(#alice.ledger:Open(), 0)
    net:Tick(1)
    H.eq(alice.ledger:Open()[1].amount, 50)
    H.eq(bob.ledger:Open()[1].dir, "owe")
    H.eq(select(2, bob.DeathRoll:OfferDouble()), "Too late to offer double or nothing for that game.")
    -- Games without a wager never touch the ledger.
    local s2 = assert(alice.DeathRoll:Challenge("Bob", 10))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    rolls(net, { { "Alice", 1, 10 } })
    net:Tick(alice.DeathRoll.DOUBLE_WINDOW)
    H.eq(#alice.ledger.db.entries, 1)
    H.eq(select(2, alice.DeathRoll:OfferDouble(s2.id)), "Only the player who lost a wager can offer double or nothing.")
end)

H.test("spoofed offers and answers are ignored", function()
    local net, alice, bob, cara, s = lostWager(50)
    local P = alice.Protocol
    -- Cara (not the loser) offers on Bob's behalf; Alice (the winner) "offers" to herself.
    alice.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "DON", s.id, "x1", 100)), "PARTY", "Cara-Realm")
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "DON", s.id, "x2", 100)), "PARTY", "Alice-Realm")
    -- The real loser with the wrong stake.
    alice.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "DON", s.id, "x3", 1000)), "PARTY", "Bob-Realm")
    H.eq(alice.DeathRoll.sessions[s.id].don, nil)
    H.eq(bob.DeathRoll.sessions[s.id].don, nil)

    assert(bob.DeathRoll:OfferDouble())
    net:Deliver()
    -- Cara (not the winner) answers for Alice.
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "DNA", s.id, "a")), "PARTY", "Cara-Realm")
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "DNA", s.id, "d")), "PARTY", "Cara-Realm")
    H.eq(bob.DeathRoll.sessions[s.id].don.state, "offered")
    -- And can't turn the offer into a game by inviting Bob with the announced id.
    local newId = bob.DeathRoll.sessions[s.id].don.newId
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "INV", newId, "Cara-Realm", "Bob-Realm", 100, "i", 100, s.id, "Bob-Realm", 2)), "PARTY", "Cara-Realm")
    H.eq(bob.DeathRoll.sessions[newId].status, "invited", "not auto-accepted")
    H.eq(bob.DeathRoll.sessions[s.id].don.state, "offered")
    H.eq(select(2, cara.DeathRoll:AnswerDouble(s.id, true)), "Nobody is waiting for a double or nothing answer from you.")
end)

H.test("wagers: list, mark paid, and per-character storage", function()
    local net, alice, bob = lostWager(50)
    net:Tick(alice.DeathRoll.DOUBLE_WINDOW)
    bob.Slash.Handle("wagers")
    H.ok(H.contains(bob.printed, "1. You owe Alice 50g"))
    bob.Slash.Handle("paid 2")
    H.ok(H.contains(bob.printed, "No such open wager"))
    bob.Slash.Handle("paid 1")
    H.ok(H.contains(bob.printed, "Marked as paid: You owe Alice 50g"))
    H.eq(#bob.ledger:Open(), 0)
    H.eq(#bob.ledger:Settled(), 1)
    H.eq(bob.charDb.wagers.entries[1].paid, true, "saved per character")
    bob.Slash.Handle("wagers")
    H.ok(H.contains(bob.printed, "No open wagers."))
    H.eq(alice.ledger:Open()[1].paid, false, "each side marks its own entry")
end)

H.test("pay now opens a trade with the winner and never touches gold", function()
    local _, _, bob = lostWager(50)
    local trades, savedTrade, savedMoney = {}, _G.InitiateTrade, _G.SetTradeMoney
    _G.InitiateTrade = function(unit) trades[#trades + 1] = unit end
    _G.SetTradeMoney = function() error("must not set trade money") end
    local ok, err = pcall(function()
        bob.Comm.FindGroupMember = function(n) if bob.Util.SameName(n, "Alice-Realm") then return "Alice-Realm", "party1" end end
        H.ok(bob.DeathRoll:PayNow())
        H.eq(trades[1], "party1")
        H.ok(H.contains(bob.printed, "Enter 50g in the trade window."))
        bob.Comm.FindGroupMember = function() end
        local ok2, msg = bob.DeathRoll:PayNow()
        H.eq(ok2, nil)
        H.ok(msg:find("isn't in your group", 1, true))
        H.eq(#trades, 1)
    end)
    _G.InitiateTrade, _G.SetTradeMoney = savedTrade, savedMoney
    if not ok then error(err, 0) end
end)

H.test("chain fields in a fresh invite are ignored: only a known double or nothing links games", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local P = bob.Protocol
    -- Alice claims Bob is already a debtor in chain "zz", so a Bob win would cancel the debt instead of paying him.
    local inv = assert(P.Encode("DR", "INV", "f1", "Alice-Realm", "Bob-Realm", 100, "i", 50, "zz", "Bob-Realm", 5))
    bob.Comm:OnAddonMessage(P.PREFIX, inv, "PARTY", "Alice-Realm")
    cara.Comm:OnAddonMessage(P.PREFIX, inv, "PARTY", "Alice-Realm")
    local s = bob.DeathRoll.sessions.f1
    H.eq(s.wager, 50)
    H.eq(s.chain, "f1")
    H.eq(s.debtor, nil)
    H.eq(s.chainStep, 1)
    H.eq(cara.DeathRoll.sessions.f1.debtor, "Bob-Realm", "spectators keep it for display only")
    net:As(bob, bob.DeathRoll.Accept, bob.DeathRoll, "f1")
    net.outbox = {}
    bob.Comm:OnAddonMessage(P.PREFIX, assert(P.Encode("DR", "STA", "f1")), "PARTY", "Alice-Realm")
    H.eq(s.status, "active")
    net:Roll("Alice", 1, 100, { bob })
    H.eq(s.winner, "Bob-Realm")
    net:Tick(bob.DeathRoll.DOUBLE_WINDOW)
    local e = bob.ledger:Open()[1]
    H.ok(e, "Bob is owed the wager")
    H.eq(e.dir, "owed")
    H.eq(e.amount, 50)
    H.eq(e.chain, "f1")
    H.eq(e.step, 1)
    H.eq(#cara.ledger.db.entries, 0, "spectators record nothing")
end)

local function logout(c) c.Hub:Shutdown(c.Now()) end

H.test("logout or /reload settles open wagers with the current best result", function()
    -- Inside the double-or-nothing window, nothing offered.
    local net, alice, bob = lostWager(50)
    net:Tick(1)
    H.eq(#bob.ledger.db.entries, 0)
    net:As(bob, logout, bob)
    net:As(alice, logout, alice)
    H.eq(bob.ledger:Open()[1].dir, "owe")
    H.eq(bob.ledger:Open()[1].amount, 50)
    H.eq(bob.ledger:Open()[1].verified, true)
    H.eq(alice.ledger:Open()[1].dir, "owed")

    -- An open offer: the earlier game stands.
    net, alice, bob = lostWager(50)
    assert(bob.DeathRoll:OfferDouble())
    net:Deliver()
    net:As(bob, logout, bob)
    net:As(alice, logout, alice)
    H.eq(bob.ledger:Open()[1].amount, 50)
    H.eq(alice.ledger:Open()[1].amount, 50)

    -- Accepted, linked game still running: the earlier game stands until the linked game finishes and replaces it.
    local s
    net, alice, bob, _, s = lostWager(50)
    local linkId = doubleAccepted(net, alice, bob)
    net:As(alice, logout, alice)
    H.eq(alice.ledger:Open()[1].amount, 50)
    H.eq(alice.ledger:Open()[1].step, 1)
    rolls(net, { { "Alice", 1, 100 } })
    net:Tick(1)
    H.eq(#alice.ledger:Open(), 0, "the linked game's cancelled debt replaces it")
    H.eq(alice.ledger.db.entries[1].chain, s.id)
    H.eq(alice.ledger.db.entries[1].step, 2)
    H.eq(alice.DeathRoll.sessions[linkId].status, "finished")
    -- Settling twice records nothing new.
    net:As(alice, logout, alice)
    H.eq(#alice.ledger.db.entries, 1)
end)

H.test("logout records a provisional result as unverified", function()
    local net, alice, bob, cara = party("Alice", "Bob", "Cara")
    local s = assert(alice.DeathRoll:Challenge("Bob", 100, false, 50))
    net:Deliver()
    bob.DeathRoll:Accept()
    net:Deliver()
    rolls(net, { { "Alice", 40, 100 } })
    -- Alice's client misses Bob's losing /roll and only hears his report.
    net:Roll("Bob", 1, 40, { bob, cara })
    net:Deliver()
    net:Tick(alice.Settings.Get("peerGrace"))
    local as = alice.DeathRoll.sessions[s.id]
    H.eq(as.status, "finished")
    H.ok(as:IsProvisional(alice.Now()))
    net:Tick(1)
    H.eq(#alice.ledger.db.entries, 0, "not settled while provisional")
    net:As(alice, logout, alice)
    local e = alice.ledger:Open()[1]
    H.eq(e.dir, "owed")
    H.eq(e.amount, 50)
    H.eq(e.verified, false)
end)
