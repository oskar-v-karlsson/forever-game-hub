local H = ...

-- Blackjack: rules, payouts, deck check and the multi-client table protocol.

local ns0 = H.NewClient("Alice")
local R = ns0.BlackjackRules

-- "As", "10h", "Kd", "7c" -> card id.
local RANK = { A = 1, J = 11, Q = 12, K = 13 }
local SUIT = { s = 0, h = 1, d = 2, c = 3 }
local function card(text)
    local rank, suit = text:match("^(%w+)(%a)$")
    return SUIT[suit] * 13 + (RANK[rank] or tonumber(rank))
end
local function cards(...)
    local out = {}
    for i, t in ipairs({ ... }) do out[i] = card(t) end
    return out
end
local function entries(list, start)
    local out = {}
    for k, c in ipairs(list) do out[k] = { c = c, i = (start or 1) + k - 1 } end
    return out
end

-- A full deck whose top cards are `top` (in order), the rest in id order.
local function stacked(top)
    local deck, used = {}, {}
    for i, t in ipairs(top) do
        local c = card(t)
        assert(not used[c], "duplicate card " .. t)
        deck[i], used[c] = c, true
    end
    for c = 1, 52 do
        if not used[c] then deck[#deck + 1] = c end
    end
    return deck
end

H.test("sha256 matches known vectors", function()
    H.eq(ns0.Hash.Sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    H.eq(ns0.Hash.Sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    H.eq(ns0.Hash.Sha256("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
end)

H.test("hand values count aces as 1 or 11", function()
    local v, soft = R.HandValue(cards("As", "6h"))
    H.eq(v, 17); H.eq(soft, true)
    v, soft = R.HandValue(cards("As", "6h", "10d"))
    H.eq(v, 17); H.eq(soft, false)
    v, soft = R.HandValue(cards("As", "Ah", "9d"))
    H.eq(v, 21); H.eq(soft, true)
    v = R.HandValue(cards("As", "Ah"))
    H.eq(v, 12)
    v = R.HandValue(cards("Ks", "Qh", "2d"))
    H.eq(v, 22)
    H.ok(R.IsNatural(cards("As", "Jc")))
    H.ok(not R.IsNatural(cards("As", "5c", "5d")), "three-card 21 is not a natural")
    H.ok(not R.IsNatural(cards("9s", "Ac")))
end)

H.test("outcomes: naturals, 21s, busts and pushes", function()
    local natural, twentyOne = cards("As", "Kh"), cards("7s", "4h", "Kd")
    H.eq(R.Outcome(natural, twentyOne), "win", "natural beats a three-card 21")
    H.eq(R.Outcome(twentyOne, natural), "lose", "dealer natural beats a player's 21")
    H.eq(R.Outcome(natural, cards("Ac", "10d")), "push", "natural vs natural pushes")
    H.eq(R.Outcome(cards("10s", "9h"), cards("10c", "9d")), "push")
    H.eq(R.Outcome(cards("10s", "6h", "8d"), cards("10c", "6d", "9s")), "lose", "a bust loses even when the dealer busts")
    H.eq(R.Outcome(cards("10s", "2h"), cards("10c", "6d", "9s")), "win", "dealer bust beats surviving hands")
    H.eq(R.Outcome(cards("10s", "7h"), cards("10c", "8d")), "lose")
end)

H.test("dealer hits below 17 and stands on soft 17", function()
    local deck = stacked({ "6h", "5c", "Kd" })
    local hand = R.DealerPlay(deck, { c = card("As"), i = 99 }, 1)
    H.eq(#hand, 2, "A + 6 is soft 17: stands")
    deck = stacked({ "5h", "Ac", "Kd" })
    hand = R.DealerPlay(deck, { c = card("10s"), i = 99 }, 1)
    H.eq(#hand, 4, "15 hits, 16 hits, then bust")
    H.eq(R.HandValue(hand), 26)
    deck = stacked({ "2h", "4c" })
    hand = R.DealerPlay(deck, { c = card("As"), i = 99 }, 1)
    H.eq(R.HandValue(hand), 17, "A+2 (soft 13) hits to soft 17 and stands")
    H.eq(#hand, 3)
end)

local function settle(results, stake)
    local list = {}
    for i, r in ipairs(results) do list[i] = { name = "P" .. i, result = r } end
    return R.Settle(list, stake)
end

local function owed(transfers, from, to)
    local n = 0
    for _, t in ipairs(transfers) do
        if t.from == from and t.to == to then n = n + t.amount end
    end
    return n
end

H.test("payouts: losers' stakes split among winners", function()
    local tr, net = settle({ "win", "lose", "lose", "win", "lose" }, 10)
    H.eq(#tr, 6)
    for _, loser in ipairs({ "P2", "P3", "P5" }) do
        H.eq(owed(tr, loser, "P1"), 5)
        H.eq(owed(tr, loser, "P4"), 5)
        H.eq(net[loser], -10)
    end
    H.eq(net.P1, 15)
    H.eq(net.P4, 15)
end)

H.test("payouts: pushes pay nothing; no winners or no losers means no transfers", function()
    local tr, net = settle({ "win", "push", "lose" }, 10)
    H.eq(#tr, 1)
    H.eq(owed(tr, "P3", "P1"), 10)
    H.eq(net.P2, 0)
    H.eq(#settle({ "lose", "lose", "lose" }, 10), 0, "everyone busts: the dealer keeps nothing, nobody pays")
    H.eq(#settle({ "win", "push" }, 10), 0)
    H.eq(#settle({ "win", "lose" }, 0), 0, "free play")
end)

H.test("payouts: indivisible gold goes round-robin in seat order", function()
    local tr, net = settle({ "win", "win", "win", "lose" }, 10)
    H.eq(owed(tr, "P4", "P1"), 4)
    H.eq(owed(tr, "P4", "P2"), 3)
    H.eq(owed(tr, "P4", "P3"), 3)
    tr, net = settle({ "lose", "win", "win", "win", "lose" }, 10)
    H.eq(owed(tr, "P1", "P2"), 4)
    H.eq(owed(tr, "P5", "P3"), 4, "the next loser's spare gold continues with the next winner")
    H.eq(net.P2 + net.P3 + net.P4, 20)
    H.eq(net.P4, 6)
    tr = settle({ "win", "win", "win", "lose" }, 2)
    H.eq(#tr, 2, "a 2g stake split three ways pays two winners 1g each")
end)

-- A finished round in the shape Verify expects: two players, dealer up card, given hits.
local function roundFor(deck, salt, playerHits)
    local deckText = R.EncodeDeck(deck)
    local r = { tableId = "t1", id = 1, order = { 1, 2 }, hands = {} }
    r.fingerprint = R.Fingerprint("t1", 1, salt, deckText)
    local positions, up = R.DealPositions(2)
    r.dealer = { { c = deck[up], i = up } }
    local used = 5
    for k, seat in ipairs(r.order) do
        local hand = { cards = { { c = deck[positions[k][1]], i = positions[k][1] }, { c = deck[positions[k][2]], i = positions[k][2] } } }
        for _ = 1, playerHits[k] or 0 do
            used = used + 1
            hand.cards[#hand.cards + 1] = { c = deck[used], i = used }
        end
        r.hands[seat] = hand
    end
    r.dealer = R.DealerPlay(deck, r.dealer[1], used + 1)
    return r, deckText
end

H.test("deck check: the revealed deck must match the fingerprint and every dealt card", function()
    local deck = R.Shuffle(function(n) return math.random(n) end)
    local r, deckText = roundFor(deck, "salty", { 1, 0 })
    H.ok(R.Verify(r, "salty", deckText))
    local ok, why = R.Verify(r, "other", deckText)
    H.eq(ok, false); H.eq(why, "fingerprint")
    local swapped = { unpack(deck) }
    swapped[6], swapped[7] = swapped[7], swapped[6]
    ok, why = R.Verify(r, "salty", R.EncodeDeck(swapped))
    H.eq(why, "fingerprint", "a different deck doesn't hash to the fingerprint")
    -- A host that dealt a card other than the committed one is caught even with the right fingerprint.
    r.hands[1].cards[3] = { c = deck[9], i = 6 }
    ok, why = R.Verify(r, "salty", deckText)
    H.eq(why, "card")
    r = roundFor(deck, "salty", { 1, 0 })
    r.dealer[#r.dealer + 1] = { c = deck[30], i = 30 }
    ok, why = R.Verify(r, "salty", deckText)
    H.eq(why, "dealer", "the dealer must draw exactly by the rules")
    H.eq(R.DecodeDeck(deckText:sub(1, 51) .. deckText:sub(1, 1)), nil, "a deck with a repeated card is rejected")
end)

-- Network simulation -------------------------------------------------------------------------------------

local function party(...)
    local net = H.NewNetwork()
    local clients = {}
    for i, name in ipairs({ ... }) do clients[i] = net:Add(name) end
    return net, unpack(clients)
end

local function ok(v, err) if not v then error(err or "action failed", 2) end return v end

-- Alice hosts; `players` join in order and ready at `stake`. Returns the network and clients.
local function table_(stake, deck, ...)
    local net, alice, bob, cara, dan = party("Alice", "Bob", "Cara", "Dan")
    ok(alice.Blackjack:OpenTable())
    net:Deliver()
    if stake and stake > 0 then ok(alice.Blackjack:SetStake(stake)); net:Deliver() end
    for _, who in ipairs({ ... }) do
        local c = net:Find(who .. "-Realm")
        ok(c.Blackjack:Join())
        net:Deliver()
        ok(c.Blackjack:Ready())
        net:Deliver()
    end
    if deck then alice.BlackjackRules.Shuffle = function() return stacked(deck) end end
    return net, alice, bob, cara, dan
end

local function view(c) return c.Blackjack.table end
local function payloads(net, kind)
    local out = {}
    for _, m in ipairs(net.outbox) do
        if m.payload:find("^%d+%^BJ%^" .. kind .. "%^") then out[#out + 1] = m end
    end
    return out
end

H.test("a full round: deal, hit, stand, dealer, deck reveal and honour-based settlement", function()
    -- Bob: 10s 9h (19); Cara: 5c 6d, hits Kd (21, auto-stand); dealer 8s then 9c = 17.
    local net, alice, bob, cara, dan = table_(10, { "10s", "5c", "8s", "9h", "6d", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    for _, c in ipairs({ alice, bob, cara, dan }) do
        local r = view(c).round
        H.ok(r, "everyone sees round 1")
        H.eq(r.hands[1].name, "Bob-Realm")
        H.eq(#r.hands[2].cards, 2)
        H.eq(#r.dealer, 1, "the dealer shows one card")
    end
    H.eq(view(bob).round.mine, 1)
    H.eq(view(dan).round.mine, nil, "Dan only watches")
    ok(cara.Blackjack:Hit())
    net:Deliver()
    H.eq(view(bob).round.hands[2].status, "stand", "21 stands automatically")
    ok(bob.Blackjack:Stand())
    net:Deliver()
    for _, c in ipairs({ alice, bob, cara, dan }) do
        local last = view(c).last
        H.ok(last and last.ended, "round ended")
        H.ok(last.verified, "deck verified for " .. c.PlayerName())
        H.eq(last.hands[1].result, "win")
        H.eq(last.hands[2].result, "win")
        H.eq(#last.dealer, 2)
    end
    H.eq(bob.stats.db.blackjack.rounds, 0, "settles only after the dispute window")
    net:Tick(bob.Blackjack.SETTLE_DELAY)
    -- Nobody lost, so nobody owes anything; stats still count.
    H.eq(#bob.ledger:Open(), 0)
    H.eq(bob.stats.db.blackjack.wins, 1)
    H.eq(cara.stats.db.blackjack.wins, 1)
    H.eq(dan.stats.db.blackjack.rounds, 0)
end)

local function playLosingRound(stake)
    -- Bob 10s 9h = 19 wins; Cara 5c 6d hits 7h Kd -> bust; dealer 8s 9c = 17.
    local net, alice, bob, cara, dan = table_(stake, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    ok(cara.Blackjack:Hit()); net:Deliver()
    ok(cara.Blackjack:Hit()); net:Deliver()
    ok(bob.Blackjack:Stand()); net:Deliver()
    net:Tick(alice.Blackjack.SETTLE_DELAY)
    return net, alice, bob, cara, dan
end

H.test("loser owes the winner; each side records its own entry; spectators record nothing", function()
    local net, alice, bob, cara, dan = playLosingRound(10)
    local last = view(bob).last
    H.eq(last.hands[2].status, "bust")
    H.eq(last.hands[2].result, "lose")
    H.eq(#bob.ledger:Open(), 1)
    local e = bob.ledger:Open()[1]
    H.eq(e.dir, "owed"); H.eq(e.amount, 10); H.eq(e.opponent, "Cara-Realm"); H.eq(e.kind, "BJ")
    H.ok(bob.Ledger.Describe(e):find("Blackjack", 1, true))
    e = cara.ledger:Open()[1]
    H.eq(e.dir, "owe"); H.eq(e.amount, 10); H.eq(e.opponent, "Bob-Realm")
    H.eq(#dan.ledger:Open(), 0)
    H.eq(#alice.ledger:Open(), 0, "the host who only deals is never owed anything")
    H.eq(cara.stats.db.blackjack.busts, 1)
    -- Replaying the round's settlement doesn't duplicate the debt.
    local r = view(cara).last
    r.settled = nil
    cara.Blackjack:SettleRound(view(cara), r)
    H.eq(#cara.ledger:Open(), 1)
    H.eq(cara.stats.db.blackjack.rounds, 1)
end)

H.test("blackjack and death roll debts coexist in the ledger", function()
    local net, alice, bob, cara = playLosingRound(10)
    local s = ok(cara.DeathRoll:Challenge("Bob", 100, false, 25))
    net:Deliver()
    ok(bob.DeathRoll:Accept())
    net:Deliver()
    net:Roll("Cara", 40, 100); net:Deliver()
    net:Roll("Bob", 1, 40); net:Deliver()
    net:Tick(cara.DeathRoll.DOUBLE_WINDOW + 1)
    H.eq(#cara.ledger:Open(), 2, "the Death Roll win and the Blackjack debt are separate entries")
    H.ok(cara.ledger:Find(s.id))
end)

H.test("stale, duplicate and out-of-turn messages are ignored", function()
    local net, alice, bob, cara, dan = table_(0, { "10s", "5c", "8s", "6h", "6d", "2h", "Kd", "9c", "9d" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    local rid = view(alice).round.id
    -- Dan isn't seated: his Hit does nothing. Cara can't act for Bob: actions are tied to the sender's own seat.
    local P = dan.Protocol
    net.outbox[#net.outbox + 1] = { from = dan, channel = "PARTY", payload = P.Encode("BJ", "HIT", view(dan).id, rid, 2) }
    net:Deliver()
    H.eq(#view(alice).round.hands[1].cards, 2)
    -- Bob hits; a repeat of the same request (same card count) is stale and deals nothing more.
    ok(bob.Blackjack:Hit())
    local hit = payloads(net, "HIT")[1]
    net:Deliver()
    H.eq(#view(alice).round.hands[1].cards, 3)
    net.outbox[#net.outbox + 1] = { from = bob, channel = "PARTY", payload = hit.payload }
    local before = alice.Blackjack.counters.stale
    net:Deliver()
    H.eq(#view(alice).round.hands[1].cards, 3, "duplicate hit ignored")
    H.eq(alice.Blackjack.counters.stale, before + 1)
    -- A duplicated host message (same sequence number) is ignored by clients.
    local seq = view(cara).seq
    ok(cara.Blackjack:Stand())
    net:Deliver()
    local stood = view(cara).seq
    H.eq(stood, seq + 1)
    local again = P.Encode("BJ", "STD", view(cara).id, stood, rid, 2, "s")
    net.outbox[#net.outbox + 1] = { from = alice, channel = "PARTY", payload = again }
    local staleBefore = bob.Blackjack.counters.stale
    net:Deliver()
    H.eq(bob.Blackjack.counters.stale, staleBefore + 1)
    -- Someone other than the host can't inject table events.
    net.outbox[#net.outbox + 1] = { from = dan, channel = "PARTY",
        payload = P.Encode("BJ", "CRD", view(cara).id, stood + 1, rid, 1, "AA") }
    net:Deliver()
    H.eq(#view(bob).round.hands[1].cards, 3)
end)

H.test("a lost host message triggers a resync from a snapshot", function()
    local net, alice, bob, cara = table_(0, { "10s", "5c", "8s", "6h", "6d", "2h", "Kd", "9c", "9d" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    ok(bob.Blackjack:Hit())
    -- Cara misses the card dealt to Bob.
    net:Deliver(function(m, c) return c == cara and m.from == alice and m.payload:find("%^CRD%^") end)
    H.eq(#view(cara).round.hands[1].cards, 2)
    ok(bob.Blackjack:Stand())
    net:Deliver()
    H.ok(cara.Blackjack.counters.gap >= 1, "gap detected")
    local r = view(cara).round
    H.ok(r and r.resynced, "rebuilt from a snapshot")
    H.eq(#r.hands[1].cards, 3)
    H.eq(r.hands[1].status, "stand")
    ok(cara.Blackjack:Stand())
    net:Deliver()
    H.ok(view(cara).last.verified, "the resynced round still verifies against the deck")
end)

H.test("a late spectator syncs without ever seeing the undealt deck", function()
    local net, alice, bob, cara = table_(0, { "10s", "5c", "8s", "6h", "6d", "2h", "Kd", "9c", "9d" }, "Bob", "Cara")
    local eve = net:Add("Eve", false)
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    local deckText = alice.Blackjack.secret.deckText
    net.group[eve] = true
    net:Tick(alice.Blackjack.HEARTBEAT) -- the host's heartbeat tells Eve a table exists
    local leaked = false
    for _, m in ipairs(net.outbox) do
        if m.payload:find(deckText, 1, true) then leaked = true end
    end
    net:Deliver()
    H.ok(not leaked, "no message carries the deck before the end")
    local r = view(eve) and view(eve).round
    H.ok(r, "Eve sees the running round")
    H.eq(r.mine, nil)
    H.eq(#r.hands[2].cards, 2)
    H.eq(eve.Blackjack.secret, nil)
    ok(bob.Blackjack:Stand()); net:Deliver()
    ok(cara.Blackjack:Stand()); net:Deliver()
    H.ok(view(eve).last and view(eve).last.verified)
    H.eq(eve.Blackjack:Join(), true, "Eve can join between rounds")
    net:Deliver()
    H.eq(alice.Blackjack:SeatOf(view(alice), "Eve-Realm"), 3)
end)

H.test("joining is between rounds only, and five seats at most", function()
    local net, alice, bob, cara, dan = table_(0, nil, "Bob", "Cara")
    local eve, fay = net:Add("Eve"), net:Add("Fay")
    local _, openErr = bob.Blackjack:OpenTable()
    H.ok(openErr and openErr:find("one per group"))
    for _, c in ipairs({ dan, eve, alice }) do ok(c.Blackjack:Join()); net:Deliver() end
    H.eq(alice.Blackjack:SeatedCount(view(alice)), 5)
    local seat, err = fay.Blackjack:Join()
    H.eq(seat, nil)
    H.ok(err:find("full"))
    net:Tick(alice.Blackjack.HEARTBEAT)
    net:Deliver()
    H.ok(view(fay), "Fay still watches, via the heartbeat and a snapshot")
    for _, c in ipairs({ dan, eve, alice }) do ok(c.Blackjack:Ready()); net:Deliver() end
    ok(alice.Blackjack:StartRound()); net:Deliver()
    H.eq(#view(fay).round.order, 5, "everyone ready: dealt at once")
    ok(dan.Blackjack:Leave()); net:Deliver()
    local danSeat = alice.Blackjack:SeatOf(view(alice), "Dan-Realm")
    H.ok(view(alice).seats[danSeat].leaving, "a seat left mid-round stays taken until the round ends")
    local _, joinErr = fay.Blackjack:Join()
    H.ok(joinErr and joinErr:find("between rounds"))
end)

H.test("ready timeout deals in only the ready players; raising the stake clears readiness", function()
    local net, alice, bob, cara, dan = table_(10, nil, "Bob")
    ok(cara.Blackjack:Join()); net:Deliver()
    H.eq(view(alice).seats[1].ready, true)
    H.eq(view(alice).seats[2].ready, false)
    ok(alice.Blackjack:SetStake(20)); net:Deliver()
    H.eq(view(bob).seats[1].ready, false, "a new stake must be accepted again")
    H.eq(view(bob).stake, 20)
    ok(bob.Blackjack:Ready()); net:Deliver()
    ok(alice.Blackjack:StartRound()); net:Deliver()
    H.eq(view(bob).phase, "ready")
    net:Tick(alice.Blackjack.READY_TIMEOUT)
    net:Deliver()
    local r = view(bob).round
    H.ok(r, "dealt after the timeout")
    H.eq(#r.order, 1)
    H.eq(r.order[1], 1, "Cara wasn't ready and sits out")
    H.eq(r.stake, 20)
    local _, err = alice.Blackjack:SetStake(50)
    H.ok(err and err:find("between rounds"), "the stake is locked once dealt")
end)

H.test("turn timer and leaving the group stand a hand automatically", function()
    local net, alice, bob, cara = table_(0, { "10s", "5c", "8s", "6h", "6d", "2h", "Kd", "9c", "9d" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound())
    net:Deliver()
    ok(bob.Blackjack:Hit()); net:Deliver()
    net:Tick(alice.Blackjack.TURN_TIMEOUT - 5)
    net:Deliver()
    H.eq(view(cara).round.hands[2].status, "play")
    net.group[cara] = nil -- Cara leaves the group
    net:Tick(1)
    net:Deliver()
    H.eq(view(bob).round.hands[2].reason, "l")
    net:Tick(5)
    net:Deliver()
    local last = view(bob).last
    H.ok(last and last.ended, "Bob timed out, so the round ended")
    H.eq(last.hands[1].reason, "t")
    H.ok(not last.disputed, "a real timeout isn't disputed")
    H.ok(last.verified)
    H.eq(view(alice).seats[2], nil, "Cara's seat opened after the round")
end)

H.test("host loss voids the round and nobody owes anything", function()
    local net, alice, bob, cara = playLosingRound(0)
    ok(alice.Blackjack:SetStake(10)); net:Deliver()
    ok(bob.Blackjack:Ready()); net:Deliver()
    ok(cara.Blackjack:Ready()); net:Deliver()
    alice.BlackjackRules.Shuffle = function() return stacked({ "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }) end
    ok(alice.Blackjack:StartRound()); net:Deliver()
    ok(cara.Blackjack:Hit()); net:Deliver()
    net.group[alice] = nil
    net:Tick(1)
    H.eq(view(bob), nil, "table gone")
    H.eq(bob.Blackjack.closed.last.void, "host_left")
    H.eq(#bob.ledger:Open(), 0)
    H.eq(#cara.ledger:Open(), 0)
end)

H.test("a silent host voids the round", function()
    local net, alice, bob, cara = table_(10, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound()); net:Deliver()
    alice.Comm.available = false -- the host can't send any more
    net:Tick(alice.Blackjack.HOST_SILENCE + 1)
    H.eq(view(bob), nil)
    H.eq(bob.Blackjack.closed.last.void, "host_lost")
    H.eq(#bob.ledger:Open(), 0)
end)

H.test("a deck that doesn't match the fingerprint blocks gold for everyone", function()
    local net, alice, bob, cara = table_(10, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound()); net:Deliver()
    ok(cara.Blackjack:Hit()); net:Deliver()
    ok(cara.Blackjack:Hit()); net:Deliver()
    ok(bob.Blackjack:Stand())
    -- Tamper with the reveal on the wire: swap the last two (undealt) cards.
    net:Deliver(function(m)
        if m.payload:find("%^END%^") and not m.tampered then
            local head, deck = m.payload:match("^(.*%^)(%w+)$")
            m.payload, m.tampered = head .. deck:sub(1, 50) .. deck:sub(52, 52) .. deck:sub(51, 51), true
        end
    end)
    net:Tick(alice.Blackjack.SETTLE_DELAY)
    for _, c in ipairs({ bob, cara }) do
        local last = view(c).last
        H.eq(last.verified, false)
        H.eq(last.mismatch, "fingerprint")
        H.eq(#c.ledger:Open(), 0, "no gold recorded")
        H.ok(c.Blackjack.GoldBlocked(last):find("deck check"))
        H.eq(c.stats.db.blackjack.rounds, 0)
    end
end)

H.test("a card dealt to a hand that didn't ask for it disputes the round for everyone", function()
    local net, alice, bob, cara = table_(10, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound()); net:Deliver()
    -- The host's client deals Bob a card he never asked for.
    local t = view(alice)
    t.isHost = true
    alice.Blackjack.pending = alice.Blackjack.pending or {}
    local r = t.round
    local pos = r.used + 1
    local cardText = alice.BlackjackRules.EncodeCards({ { c = alice.Blackjack.secret.deck[pos], i = pos } })
    alice.Blackjack:ApplyCard(t, r.id, 1, cardText, alice.Now())
    alice.Blackjack:Emit(t, "CRD", r.id, 1, cardText)
    net:Deliver()
    H.eq(view(bob).round.disputed, "hit")
    H.eq(view(cara).round.disputed, "hit", "Bob's dispute reaches the other players")
    H.eq(view(cara).round.hands[1].status, "bust")
    ok(cara.Blackjack:Stand()); net:Deliver()
    net:Tick(alice.Blackjack.SETTLE_DELAY)
    H.ok(view(cara).last.verified, "the deck itself checks out")
    H.eq(#cara.ledger:Open(), 0)
    H.eq(#bob.ledger:Open(), 0)
end)

H.test("a second table in the same group: the first one stays", function()
    local net, alice, bob = party("Alice", "Bob", "Cara")
    ok(alice.Blackjack:OpenTable())
    local _, err = bob.Blackjack:OpenTable()
    H.eq(err, nil, "Bob hasn't heard of Alice's table yet")
    local aliceId, bobId = view(alice).id, view(bob).id
    net:Deliver()
    local winner = aliceId < bobId and alice or bob
    local loser = winner == alice and bob or alice
    net:Deliver()
    H.ok(view(winner).isHost)
    H.ok(view(loser) and not view(loser).isHost, "the other host follows the surviving table")
    H.eq(view(loser).id, view(winner).id)
end)

-- The host's client forges the last action of the round: a card nobody asked for, which also ends the round.
H.test("a dispute raised by the round's last action still blocks gold for everyone", function()
    local net, alice, bob, cara = table_(10, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    ok(alice.Blackjack:StartRound()); net:Deliver()
    ok(cara.Blackjack:Stand()); net:Deliver()
    local t = view(alice)
    local r = t.round
    local pos = r.used + 1
    local cardText = alice.BlackjackRules.EncodeCards({ { c = alice.Blackjack.secret.deck[pos], i = pos } })
    alice.Blackjack:ApplyCard(t, r.id, 1, cardText, alice.Now())
    alice.Blackjack:Emit(t, "CRD", r.id, 1, cardText)
    alice.Blackjack:CheckDealer(t) -- Bob busts (10 9 7): the round ends right away
    net:Deliver()
    H.ok(view(cara).last and view(cara).last.ended, "Cara saw the end before Bob's dispute")
    H.eq(view(cara).last.disputed, "hit")
    net:Tick(alice.Blackjack.SETTLE_DELAY)
    H.eq(#cara.ledger:Open(), 0, "Bob's late dispute still blocked Cara's entry")
    H.eq(#bob.ledger:Open(), 0)
end)

H.test("a /reload loses your stake acceptance: you're marked unready, or the running round is disputed", function()
    local net, alice, bob, cara = table_(10, { "10s", "5c", "8s", "9h", "6d", "7h", "Kd", "9c" }, "Bob", "Cara")
    -- Between rounds: Bob reloads and resyncs; the host stops counting him as ready.
    bob.Blackjack.table, bob.Blackjack.myReady = nil, nil
    net:Tick(alice.Blackjack.HEARTBEAT)
    net:Deliver()
    H.ok(view(bob), "Bob resynced")
    H.eq(view(alice).seats[1].ready, false)
    ok(bob.Blackjack:Ready()); net:Deliver()
    -- Mid-round: the reload disputes the round for the whole table, and Bob sits out the next one until he readies.
    ok(alice.Blackjack:StartRound()); net:Deliver()
    bob.Blackjack.table, bob.Blackjack.myReady = nil, nil
    net:Tick(alice.Blackjack.HEARTBEAT)
    net:Deliver()
    H.eq(view(bob).round.disputed, "reload")
    H.eq(view(cara).round.disputed, "reload")
    H.eq(view(alice).seats[1].ready, false)
    ok(bob.Blackjack:Stand()); net:Deliver()
    ok(cara.Blackjack:Stand()); net:Deliver()
    net:Tick(alice.Blackjack.SETTLE_DELAY)
    H.eq(#cara.ledger:Open(), 0)
    H.eq(#bob.ledger:Open(), 0)
end)
