local _, ns = ...

-- Blackjack rules, deck handling, deck fingerprints and payouts. Pure functions only: no frames, no messaging,
-- no clock and no global RNG (the caller passes `rng(n)`, returning a whole number from 1 to n).
local Rules = {}
ns.BlackjackRules = Rules

Rules.DECK_SIZE = 52
Rules.DEALER_STANDS = 17 -- the dealer hits below 17 and stands on every 17, soft or hard
Rules.SALT_LENGTH = 16
-- One character per card (1-52) or deal position (1-52). No "^", "|" or control characters, so it fits the wire.
Rules.ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

local RANKS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K" }
local SUITS = { "s", "h", "d", "c" } -- spades, hearts, diamonds, clubs

local CODE = {}
for i = 1, #Rules.ALPHABET do CODE[Rules.ALPHABET:sub(i, i)] = i end

-- Card ids run 1-52: rank = (id - 1) % 13 + 1 (1 = Ace ... 13 = King), suit = floor((id - 1) / 13) + 1.
function Rules.Rank(card) return (card - 1) % 13 + 1 end
function Rules.Suit(card) return SUITS[math.floor((card - 1) / 13) + 1] end

function Rules.IsCard(card)
    return type(card) == "number" and card >= 1 and card <= Rules.DECK_SIZE and card % 1 == 0
end

-- Ace counts 1 here (HandValue decides when it counts 11); 2-10 their face value; J, Q and K count 10.
function Rules.CardPoints(card)
    local rank = Rules.Rank(card)
    if rank >= 10 then return 10 end
    return rank
end

function Rules.CardText(card)
    if not Rules.IsCard(card) then return "?" end
    return RANKS[Rules.Rank(card)] .. Rules.Suit(card)
end

local function cardOf(entry) return type(entry) == "table" and entry.c or entry end

-- `cards` is a list of card ids or of { c = id } entries. Returns the best total (21 or less when possible) and
-- whether an Ace still counts 11 (a soft hand).
function Rules.HandValue(cards)
    local total, aces = 0, 0
    for _, entry in ipairs(cards or {}) do
        local card = cardOf(entry)
        total = total + Rules.CardPoints(card)
        if Rules.Rank(card) == 1 then aces = aces + 1 end
    end
    if aces > 0 and total + 10 <= 21 then return total + 10, true end
    return total, false
end

-- Natural blackjack: exactly the first two cards, an Ace and a ten-value card.
function Rules.IsNatural(cards)
    if not cards or #cards ~= 2 then return false end
    local a, b = cardOf(cards[1]), cardOf(cards[2])
    return (Rules.Rank(a) == 1 and Rules.CardPoints(b) == 10) or (Rules.Rank(b) == 1 and Rules.CardPoints(a) == 10)
end

function Rules.IsBust(cards) return (Rules.HandValue(cards)) > 21 end

-- A freshly shuffled 52-card deck (Fisher-Yates), as a list of card ids.
function Rules.Shuffle(rng)
    local deck = {}
    for i = 1, Rules.DECK_SIZE do deck[i] = i end
    for i = Rules.DECK_SIZE, 2, -1 do
        local j = rng(i)
        deck[i], deck[j] = deck[j], deck[i]
    end
    return deck
end

function Rules.Char(n) return Rules.ALPHABET:sub(n, n) end

function Rules.EncodeDeck(deck)
    local out = {}
    for i, card in ipairs(deck) do out[i] = Rules.Char(card) end
    return table.concat(out)
end

-- The deck as a list of card ids, or nil unless the text is exactly a permutation of all 52 cards.
function Rules.DecodeDeck(text)
    if type(text) ~= "string" or #text ~= Rules.DECK_SIZE then return nil end
    local deck, seen = {}, {}
    for i = 1, #text do
        local card = CODE[text:sub(i, i)]
        if not card or card > Rules.DECK_SIZE or seen[card] then return nil end
        seen[card] = true
        deck[i] = card
    end
    return deck
end

-- Dealt cards on the wire: two characters each, the card and its position in the deck ({ c = card, i = position }).
function Rules.EncodeCards(cards)
    local out = {}
    for i, e in ipairs(cards or {}) do out[i] = Rules.Char(e.c) .. Rules.Char(e.i) end
    return table.concat(out)
end

function Rules.DecodeCards(text)
    if type(text) ~= "string" or #text % 2 ~= 0 then return nil end
    local cards = {}
    for k = 1, #text, 2 do
        local c, i = CODE[text:sub(k, k)], CODE[text:sub(k + 1, k + 1)]
        if not c or not i or c > Rules.DECK_SIZE or i > Rules.DECK_SIZE then return nil end
        cards[#cards + 1] = { c = c, i = i }
    end
    return cards
end

function Rules.MakeSalt(rng, length)
    local out = {}
    for k = 1, length or Rules.SALT_LENGTH do out[k] = Rules.Char(rng(#Rules.ALPHABET)) end
    return table.concat(out)
end

-- The commitment the host broadcasts before dealing. Binding the table and round ids stops an old reveal
-- from being replayed for a later round.
function Rules.Fingerprint(tableId, roundId, salt, deckText)
    return ns.Hash.Sha256(table.concat({ "FGHBJ1", tostring(tableId), tostring(roundId), salt, deckText }, ":"))
end

-- Deck positions of the opening deal for `n` players: one card each in seat order, the dealer's up card, then a
-- second card each. Returns { [k] = { first, second } } for the k-th player, and the dealer's up-card position.
function Rules.DealPositions(n)
    local seats = {}
    for k = 1, n do seats[k] = { k, n + 1 + k } end
    return seats, n + 1
end

-- The dealer's whole hand: the up card, then cards from position `nextPos` on until the total reaches 17.
function Rules.DealerPlay(deck, up, nextPos)
    local cards = { up }
    local pos = nextPos
    while #cards < 2 or (Rules.HandValue(cards)) < Rules.DEALER_STANDS do
        local card = deck[pos]
        if not card then break end
        cards[#cards + 1] = { c = card, i = pos }
        pos = pos + 1
    end
    return cards, pos
end

-- "win", "lose" or "push" for one player's hand against the dealer's finished hand.
function Rules.Outcome(player, dealer)
    local pv, dv = Rules.HandValue(player), Rules.HandValue(dealer)
    if pv > 21 then return "lose" end
    local pn, dn = Rules.IsNatural(player), Rules.IsNatural(dealer)
    if pn and dn then return "push" end
    if pn then return "win" end
    if dn then return "lose" end
    if dv > 21 or pv > dv then return "win" end
    if pv < dv then return "lose" end
    return "push"
end

--[[ Who pays whom. `results` lists the round's players in locked seat order: { name, result = "win"|"lose"|"push" }.
    Every loser pays their stake, split equally among the winners. Gold that doesn't split evenly is handed out one
    piece at a time to the winners in seat order, continuing round-robin from one loser to the next. With no winners
    or no losers nobody pays. Returns a list of { from, to, amount } (amount > 0) and the net result by name. ]]
function Rules.Settle(results, stake)
    stake = tonumber(stake) or 0
    local winners, losers, net = {}, {}, {}
    for _, r in ipairs(results) do
        net[r.name] = 0
        if r.result == "win" then
            winners[#winners + 1] = r.name
        elseif r.result == "lose" then
            losers[#losers + 1] = r.name
        end
    end
    local transfers = {}
    if stake <= 0 or #winners == 0 or #losers == 0 then return transfers, net end
    local base = math.floor(stake / #winners)
    local remainder = stake - base * #winners
    local pointer = 0
    for _, loser in ipairs(losers) do
        local amounts = {}
        for k = 1, #winners do amounts[k] = base end
        for _ = 1, remainder do
            local k = pointer % #winners + 1
            amounts[k] = amounts[k] + 1
            pointer = pointer + 1
        end
        for k, winner in ipairs(winners) do
            if amounts[k] > 0 then
                transfers[#transfers + 1] = { from = loser, to = winner, amount = amounts[k] }
                net[loser] = net[loser] - amounts[k]
                net[winner] = net[winner] + amounts[k]
            end
        end
    end
    return transfers, net
end

--[[ Checks a finished round against the revealed deck. `round` = {
        tableId, id, fingerprint, order = { seat, ... },
        hands = { [seat] = { cards = { { c, i }, ... } } }, dealer = { { c, i }, ... } }
    The salt and deck must hash to the fingerprint, every dealt card must be the deck's card at its position, the
    opening deal must follow the deal order, hits must come off the top with no gaps or repeats, and the dealer's
    cards must be exactly what the dealer rules draw next. Returns true, or false and a reason. ]]
function Rules.Verify(round, salt, deckText)
    if type(salt) ~= "string" or salt == "" then return false, "no_salt" end
    local deck = Rules.DecodeDeck(deckText)
    if not deck then return false, "bad_deck" end
    if not round.fingerprint or Rules.Fingerprint(round.tableId, round.id, salt, deckText) ~= round.fingerprint then
        return false, "fingerprint"
    end
    local used, count = {}, 0
    local function take(e)
        if not e or deck[e.i] ~= e.c or used[e.i] then return false end
        used[e.i], count = true, count + 1
        return true
    end
    local positions, upPos = Rules.DealPositions(#round.order)
    local dealer = round.dealer or {}
    if not dealer[1] or dealer[1].i ~= upPos or not take(dealer[1]) then return false, "dealer_up" end
    for k, seat in ipairs(round.order) do
        local cards = round.hands[seat] and round.hands[seat].cards or {}
        if #cards < 2 or cards[1].i ~= positions[k][1] or cards[2].i ~= positions[k][2] then return false, "opening" end
        for _, e in ipairs(cards) do
            if not take(e) then return false, "card" end
        end
    end
    for pos = 1, count do
        if not used[pos] then return false, "gap" end
    end
    local expected = Rules.DealerPlay(deck, dealer[1], count + 1)
    if #expected ~= #dealer then return false, "dealer" end
    for k = 2, #dealer do
        if dealer[k].c ~= expected[k].c or dealer[k].i ~= expected[k].i then return false, "dealer" end
    end
    return true
end
