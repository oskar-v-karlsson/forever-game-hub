local _, ns = ...
local Util, Rules = ns.Util, ns.BlackjackRules

--[[ Blackjack: one host-dealt table per party or raid, up to five seats, any number of spectators.

    The host's client shuffles, deals and runs the dealer. Before a round it broadcasts a fingerprint (SHA-256 of a
    random salt and the whole shuffled deck) and after the round it reveals the salt and the deck, so every client
    can check that no card was swapped mid-round. The undealt deck never leaves the host until then.

    Every host message carries the table id and a sequence number. Clients apply them strictly in order; a gap, an
    impossible message or a late join asks the host for a bounded snapshot. Each client works out the results and
    any gold owed from its own validated view of the round (never from a host report), and only once the revealed
    deck checks out. Gold is honour-based: the addon only records who owes whom. ]]
local BJ = {
    id = "BJ",
    name = "Blackjack",
    description = "Up to five players against a host-dealt dealer. Hit or stand: beat the dealer without going over 21.",
    table = nil, -- the group's table, as this client sees it
    secret = nil, -- host only: the current round's deck and salt
    pending = nil, -- your own Hit/Stand/Leave requests for the current round
    myReady = nil, -- { tableId, stake } you accepted with Ready
    syncReq = nil, -- an outstanding snapshot request
    snap = nil, -- snapshot pieces being collected
    unsettled = {}, -- finished rounds of yours waiting out SETTLE_DELAY: { t, r }
    counters = { stale = 0, gap = 0, rejected = 0, snapshots = 0 },
}
ns.Blackjack = BJ

-- Injectable for tests. WoW's math.random is fine for a party game; the deck check doesn't depend on it.
BJ.rng = function(n) return math.random(n) end

BJ.MAX_SEATS = 5
BJ.READY_TIMEOUT = 20 -- a ready check deals in whoever is ready after this long
BJ.TURN_TIMEOUT = 30 -- seconds per decision; an unfinished hand then stands
BJ.TURN_GRACE = 5 -- latency allowance before a timeout on your hand counts as early
BJ.HEARTBEAT = 10
BJ.HOST_SILENCE = 45 -- no word from the host for this long voids a running round
BJ.TABLE_SILENCE = 75 -- and drops an idle table
BJ.SYNC_RETRY = 5
BJ.SYNC_TRIES = 3
BJ.SNAPSHOT_COOLDOWN = 3
BJ.ACTION_RETRY = 4 -- an unanswered Hit/Stand may be sent again after this long
BJ.SETTLE_DELAY = 5 -- a finished round settles after this long, so a dispute raised by its last action still counts

local MSG = {
    -- host -> group, sequenced
    OPEN = "OPN", SEAT = "SEA", STAKE = "STK", READYCHECK = "RCK", DEAL = "DEA", CARD = "CRD", STOOD = "STD",
    END = "END", VOID = "VOI", CLOSE = "CLS",
    -- host -> group, unsequenced
    PING = "PNG", SNAP_TABLE = "SNT", SNAP_SEAT = "SNS", SNAP_END = "SNE",
    -- player -> group (the host acts on them)
    JOIN = "JON", LEAVE = "LEV", READY = "RDY", HIT = "HIT", STAND = "STA", SYNC = "SYN", FLAG = "FLG",
}
BJ.MSG = MSG
local SEQUENCED = {}
for _, k in ipairs({ "OPEN", "SEAT", "STAKE", "READYCHECK", "DEAL", "CARD", "STOOD", "END", "VOID", "CLOSE" }) do
    SEQUENCED[MSG[k]] = true
end

local function me() return ns.PlayerName() end
local function short(name) return Util.ShortName(name) end
local function canon(v)
    v = ns.Readable(v)
    return v and Util.NormalizeName(ns.Comm.CanonicalName(v), ns.PlayerRealm()) or nil
end

local function send(msgType, ...)
    local channel = ns.Comm.GroupChannel()
    if not channel then return false, "no_channel" end
    return ns.Comm:Send(BJ.id, msgType, channel, nil, ...)
end

local function fire(kind, t, extra) ns.Fire("BLACKJACK", kind, t, extra) end

local function orderText(order)
    local out = {}
    for i, seat in ipairs(order) do out[i] = tostring(seat) end
    return table.concat(out)
end

-- "135" -> { 1, 3, 5 }: distinct seats in ascending order, or nil.
local function parseOrder(text)
    if type(text) ~= "string" or text == "" or #text > BJ.MAX_SEATS then return nil end
    local order, last = {}, 0
    for i = 1, #text do
        local seat = tonumber(text:sub(i, i))
        if not seat or seat <= last or seat > BJ.MAX_SEATS then return nil end
        order[#order + 1], last = seat, seat
    end
    return order
end

function BJ.LedgerKey(tableId, roundId, debtor, creditor)
    return string.format("BJ:%s:%s:%s>%s", tostring(tableId), tostring(roundId), tostring(debtor):lower(), tostring(creditor):lower())
end

-- Table view helpers -------------------------------------------------------------------------------------

local function newView(id, host, isHost, now)
    return {
        id = id, host = host, isHost = isHost or false, seq = 0, stake = 0, phase = "open",
        seats = {}, roundNo = 0, heardAt = now, createdAt = now, pingAt = now,
    }
end

function BJ:SeatOf(t, name)
    if not t or not name then return nil end
    for seat = 1, BJ.MAX_SEATS do
        local s = t.seats[seat]
        if s and Util.SameName(s.name, name) then return seat end
    end
end

function BJ:SeatedCount(t)
    local n = 0
    for seat = 1, BJ.MAX_SEATS do
        if t.seats[seat] then n = n + 1 end
    end
    return n
end

function BJ:MySeat() return self:SeatOf(self.table, me()) end
function BJ:IsHost() return self.table ~= nil and self.table.isHost end

-- The hand you play in the running round, or nil.
function BJ:MyHand()
    local t = self.table
    local r = t and t.round
    return r and r.mine and r.hands[r.mine] or nil, r
end

-- Status after the hand's latest card: bust, auto-stand on 21, or still to play (with a fresh decision timer).
local function refreshHand(hand, now)
    local total = Rules.HandValue(hand.cards)
    if total > 21 then
        hand.status, hand.reason = "bust", nil
    elseif total == 21 then
        hand.status, hand.reason = "stand", Rules.IsNatural(hand.cards) and "bj" or "21"
    else
        hand.status, hand.deadline = "play", now + BJ.TURN_TIMEOUT
    end
end

-- Text helpers (also used by the UI) ---------------------------------------------------------------------

function BJ.CardsText(cards)
    local out = {}
    for i, e in ipairs(cards or {}) do out[i] = Rules.CardText(e.c) end
    return table.concat(out, " ")
end

-- "Blackjack!", "Bust (24)", "soft 17", "19" or "" for no cards.
function BJ.HandLabel(cards)
    if not cards or #cards == 0 then return "" end
    local total, soft = Rules.HandValue(cards)
    if Rules.IsNatural(cards) then return "Blackjack!" end
    if total > 21 then return string.format("Bust (%d)", total) end
    return soft and ("soft " .. total) or tostring(total)
end

local RESULT_TEXT = { win = "Win", lose = "Lose", push = "Push" }
function BJ.ResultText(result) return RESULT_TEXT[result] or "" end

local VOID_TEXT = {
    host_left = "the host left", host_lost = "the host stopped responding", comm = "addon messages failed",
    closed = "the table closed", desync = "this client lost track of the table", missed = "this client missed the end",
}
function BJ.VoidText(reason) return VOID_TEXT[reason] or tostring(reason or "interrupted") end

local FLAG_TEXT = {
    hit = "a card was dealt to a hand that didn't ask for one", stand = "a hand was stood without asking",
    timer = "a hand was timed out early", leave = "a hand was stood for leaving without leaving",
    stake = "a player was dealt in at a stake they didn't accept", ended = "the round ended while a hand was still playing",
    reload = "a player reloaded mid-round and can't confirm their stake",
}
function BJ.FlagText(reason) return FLAG_TEXT[reason] or "a player disputed the round" end

-- Why this round can't settle gold, or nil.
function BJ.GoldBlocked(r)
    if not r then return nil end
    if r.void then return "round void: " .. BJ.VoidText(r.void) end
    if r.ended and not r.verified then return "deck check failed" end
    if r.disputed then return "disputed: " .. BJ.FlagText(r.disputed) end
    if r.stakeMismatch then return "you didn't accept this stake" end
end

function BJ.DescribeTable(t, player)
    if not t then return "No table. Open one for your party or raid, or wait for someone to open one." end
    local lines = {}
    local stake = t.stake > 0 and (Util.Gold(t.stake) .. " stake") or "free play"
    lines[1] = string.format("%s's table (%s), %d/%d seats", short(t.host), stake, BJ:SeatedCount(t), BJ.MAX_SEATS)
    local r = t.round
    if t.phase == "ready" then
        lines[#lines + 1] = "Ready check running..."
    elseif r then
        lines[#lines + 1] = string.format("Round %d in play (%s)", r.id, r.stake > 0 and Util.Gold(r.stake) .. " each" or "free play")
    else
        lines[#lines + 1] = "Between rounds: seats are open."
    end
    local last = t.last
    if last and last.ended then
        local mine = last.mine and last.hands[last.mine]
        if mine then lines[#lines + 1] = string.format("Last round: you %s.", (BJ.ResultText(mine.result)):lower()) end
        lines[#lines + 1] = last.verified and "Deck check: verified." or ("|cffff4040Deck check FAILED (" .. tostring(last.mismatch) .. ").|r")
    elseif last and last.void then
        lines[#lines + 1] = "Last round was void: " .. BJ.VoidText(last.void) .. "."
    end
    return table.concat(lines, "\n")
end

-- Settlement ---------------------------------------------------------------------------------------------

-- Stats and gold for your hand in a finished round, from this client's own validated view.
function BJ:SettleRound(t, r)
    if r.settled or not r.mine then return end
    r.settled = true
    local hand = r.hands[r.mine]
    if r.verified and not r.void and ns.stats and ns.stats.RecordBlackjack then
        ns.stats:RecordBlackjack(t.id .. ":" .. r.id, hand.result, Rules.IsNatural(hand.cards), hand.status == "bust", ns.ServerTime())
    end
    if (r.stake or 0) <= 0 or not ns.ledger then return end
    local blocked = BJ.GoldBlocked(r)
    if blocked then
        r.goldBlocked = blocked
        ns.Print("|cffff9933Blackjack round " .. r.id .. ": no gold recorded (" .. blocked .. ").|r")
        return
    end
    local recorded = false
    for _, tr in ipairs(r.transfers or {}) do
        local owe, owed = Util.SameName(tr.from, hand.name), Util.SameName(tr.to, hand.name)
        if owe or owed then
            local ok = ns.ledger:Record({
                chain = BJ.LedgerKey(t.id, r.id, tr.from, tr.to), step = 1, game = t.id .. ":" .. r.id, kind = "BJ",
                amount = tr.amount, dir = owe and "owe" or "owed", opponent = owe and tr.to or tr.from,
                at = ns.ServerTime(), verified = true,
            })
            recorded = recorded or ok
        end
    end
    if recorded then ns.Fire("WAGERS") end
end

-- Settles finished rounds whose dispute window has passed (all of them when `final`: logout or /reload).
function BJ:SettleDue(now, final)
    for i = #self.unsettled, 1, -1 do
        local item = self.unsettled[i]
        if final or now >= (item.r.settleAt or now) then
            table.remove(self.unsettled, i)
            self:SettleRound(item.t, item.r)
        end
    end
end

function BJ:OwnFlag(t, r, reason)
    if r.disputed then return end
    r.disputed, r.ownFlag = reason, true
    send(MSG.FLAG, t.id, r.id, reason)
    ns.Print("|cffff4040Blackjack: " .. BJ.FlagText(reason) .. " (your hand). The round is disputed; no gold will be recorded.|r")
    fire("flag", t, reason)
end

-- Applying host events (shared by the host and every client) -------------------------------------------------
-- Each returns true, or false without changing anything when the event doesn't fit this client's view.

function BJ:ApplyOpen(t, stake)
    stake = Util.ToInt(stake, 0, ns.Ledger.MAX_WAGER)
    if not stake then return false end
    t.stake = stake
    fire("opened", t)
    return true
end

function BJ:ApplySeat(t, seat, name, ready)
    seat = Util.ToInt(seat, 1, BJ.MAX_SEATS)
    if not seat then return false end
    local r, current = t.round, t.seats[seat]
    if r and r.hands[seat] and not (current and name and Util.SameName(current.name, name)) then return false end
    if name then
        local other = self:SeatOf(t, name)
        if other and other ~= seat then
            if r and r.hands[other] then return false end
            t.seats[other] = nil
        end
        t.seats[seat] = { name = name, ready = ready and true or false, leaving = current and current.leaving }
    else
        t.seats[seat] = nil
    end
    fire("seats", t)
    return true
end

function BJ:ApplyStake(t, stake)
    stake = Util.ToInt(stake, 0, ns.Ledger.MAX_WAGER)
    if not stake or t.round then return false end
    t.stake = stake
    for seat = 1, BJ.MAX_SEATS do
        if t.seats[seat] then t.seats[seat].ready = false end
    end
    self.myReady = nil
    if self:SeatOf(t, me()) then
        ns.Print(string.format("Blackjack stake is now %s. Press Ready to accept it.", stake > 0 and Util.Gold(stake) or "free play"))
    end
    fire("stake", t)
    return true
end

function BJ:ApplyReadyCheck(t, seconds, now)
    seconds = Util.ToInt(seconds, 0, 600)
    if not seconds or t.round then return false end
    if seconds > 0 then
        t.phase, t.readyDeadline = "ready", now + seconds
    else
        t.phase, t.readyDeadline = "open", nil
    end
    fire("readycheck", t)
    return true
end

function BJ:ApplyDeal(t, rid, stake, fingerprint, orderStr, cardsStr, now)
    rid, stake = Util.ToInt(rid, 1), Util.ToInt(stake, 0, ns.Ledger.MAX_WAGER)
    if t.round or not rid or rid <= t.roundNo or not stake then return false end
    if type(fingerprint) ~= "string" or not fingerprint:match("^%x+$") or #fingerprint ~= 64 then return false end
    local order = parseOrder(orderStr)
    if not order then return false end
    for _, seat in ipairs(order) do
        if not t.seats[seat] then return false end
    end
    local cards = Rules.DecodeCards(cardsStr)
    if not cards or #cards ~= 2 * #order + 1 then return false end
    for k, e in ipairs(cards) do
        if e.i ~= k then return false end
    end
    local positions, upPos = Rules.DealPositions(#order)
    local r = {
        id = rid, tableId = t.id, stake = stake, fingerprint = fingerprint:lower(), order = order,
        hands = {}, dealer = { cards[upPos] }, used = #cards, startedAt = now,
    }
    for k, seat in ipairs(order) do
        local hand = { name = t.seats[seat].name, cards = { cards[positions[k][1]], cards[positions[k][2]] } }
        refreshHand(hand, now)
        r.hands[seat] = hand
    end
    t.round, t.roundNo, t.phase, t.readyDeadline, t.last = r, rid, "play", nil, nil
    local mine = self:SeatOf(t, me())
    if mine and r.hands[mine] then
        r.mine = mine
        self.pending = { rid = rid }
        local accepted = self.myReady and self.myReady.tableId == t.id and self.myReady.stake == stake
        if stake > 0 and not accepted then self:OwnFlag(t, r, "stake") end
    end
    fire("deal", t)
    for _, seat in ipairs(order) do
        if r.hands[seat].reason == "bj" then fire("natural", t, seat) end
    end
    return true
end

function BJ:ApplyCard(t, rid, seat, cardStr, now)
    local r = t.round
    rid, seat = Util.ToInt(rid, 1), Util.ToInt(seat, 1, BJ.MAX_SEATS)
    if not r or r.id ~= rid or not seat then return false end
    local hand = r.hands[seat]
    if not hand or hand.status ~= "play" then return false end
    local cards = Rules.DecodeCards(cardStr)
    if not cards or #cards ~= 1 or cards[1].i ~= r.used + 1 then return false end
    if seat == r.mine then
        local p = self.pending
        if not (p and p.rid == rid and p.hit == #hand.cards) then self:OwnFlag(t, r, "hit") end
        if p then p.hit = nil end
    end
    hand.cards[#hand.cards + 1] = cards[1]
    r.used = r.used + 1
    refreshHand(hand, now)
    fire("card", t, seat)
    if hand.status == "bust" then fire("bust", t, seat) end
    return true
end

local STAND_REASONS = { s = true, t = true, l = true }

function BJ:ApplyStood(t, rid, seat, reason, now)
    local r = t.round
    rid, seat = Util.ToInt(rid, 1), Util.ToInt(seat, 1, BJ.MAX_SEATS)
    if not r or r.id ~= rid or not seat or not STAND_REASONS[reason] then return false end
    local hand = r.hands[seat]
    if not hand or hand.status ~= "play" then return false end
    if seat == r.mine then
        local p = self.pending or {}
        if reason == "s" and not (p.rid == rid and p.stand) then
            self:OwnFlag(t, r, "stand")
        elseif reason == "t" and now < (hand.deadline or 0) - BJ.TURN_GRACE then
            self:OwnFlag(t, r, "timer")
        elseif reason == "l" and not p.leave and ns.Comm.InMyGroup(t.host) then
            self:OwnFlag(t, r, "leave")
        end
        p.stand = nil
    end
    hand.status, hand.reason = "stand", reason
    fire("stand", t, seat)
    return true
end

function BJ:ApplyEnd(t, rid, dealerStr, salt, deckText, now)
    local r = t.round
    rid = Util.ToInt(rid, 1)
    if not r or r.id ~= rid then return false end
    local dealer = Rules.DecodeCards(dealerStr)
    if not dealer or #dealer < 2 or dealer[1].c ~= r.dealer[1].c or dealer[1].i ~= r.dealer[1].i then return false end
    if type(salt) ~= "string" or type(deckText) ~= "string" then return false end
    for seat, hand in pairs(r.hands) do
        if hand.status == "play" then
            if seat == r.mine then self:OwnFlag(t, r, "ended") end
            hand.status, hand.reason = "stand", "e"
        end
    end
    r.dealer, r.salt, r.deckText = dealer, salt, deckText
    local ok, why = Rules.Verify(r, salt, deckText)
    r.verified, r.mismatch = ok, not ok and why or nil
    local results = {}
    for _, seat in ipairs(r.order) do
        local hand = r.hands[seat]
        hand.result = Rules.Outcome(hand.cards, dealer)
        results[#results + 1] = { name = hand.name, result = hand.result }
    end
    r.transfers = Rules.Settle(results, r.stake)
    r.ended, r.endedAt = true, now
    t.round, t.last, t.phase = nil, r, "open"
    if not ok then
        ns.Print(string.format("|cffff4040Blackjack round %d: the revealed deck doesn't match the fingerprint or the cards dealt (%s). Gold is blocked.|r", r.id, why))
    end
    if r.mine then
        r.settleAt = now + BJ.SETTLE_DELAY
        self.unsettled[#self.unsettled + 1] = { t = t, r = r }
    end
    fire("end", t)
    return true
end

function BJ:ApplyVoid(t, rid, reason)
    local r = t.round
    if not r or r.id ~= Util.ToInt(rid, 1) then return false end
    r.void = reason ~= "" and reason or "interrupted"
    t.round, t.last, t.phase = nil, r, "open"
    if r.mine then
        r.settled = true
        ns.Print(string.format("Blackjack round %d is void (%s). Nobody owes anything.", r.id, BJ.VoidText(r.void)))
    end
    fire("void", t)
    return true
end

-- Ends this client's view of the table (closed, host gone or lost track). A running round is void.
function BJ:DropTable(reason)
    local t = self.table
    if not t then return end
    if t.round then self:ApplyVoid(t, t.round.id, reason) end
    t.phase = "closed"
    self.table, self.secret, self.pending, self.myReady = nil, nil, nil, nil
    self.closed = t
    fire("closed", t, reason)
end

function BJ:ApplyHost(t, msgType, a, now)
    if msgType == MSG.OPEN then return self:ApplyOpen(t, a[3]) end
    if msgType == MSG.SEAT then
        local name = a[4] ~= "" and canon(a[4]) or nil
        if a[4] ~= "" and (not name or not ns.Comm.InMyGroup(name)) then return false end
        return self:ApplySeat(t, a[3], name, a[5] == "1")
    end
    if msgType == MSG.STAKE then return self:ApplyStake(t, a[3]) end
    if msgType == MSG.READYCHECK then return self:ApplyReadyCheck(t, a[3], now) end
    if msgType == MSG.DEAL then return self:ApplyDeal(t, a[3], a[4], a[5], a[6], a[7], now) end
    if msgType == MSG.CARD then return self:ApplyCard(t, a[3], a[4], a[5], now) end
    if msgType == MSG.STOOD then return self:ApplyStood(t, a[3], a[4], a[5], now) end
    if msgType == MSG.END then return self:ApplyEnd(t, a[3], a[4], a[5], a[6], now) end
    if msgType == MSG.VOID then return self:ApplyVoid(t, a[3], a[4]) end
    if msgType == MSG.CLOSE then
        self:DropTable("closed")
        return true
    end
    return false
end

-- Host side --------------------------------------------------------------------------------------------

-- Broadcasts the next sequenced event (already applied locally).
function BJ:Emit(t, msgType, ...)
    t.seq = t.seq + 1
    send(msgType, t.id, t.seq, ...)
end

local function hostTable(self)
    local t = self.table
    if not t then return nil, "No Blackjack table is open in your group." end
    if not t.isHost then return nil, string.format("Only the host (%s) can do that.", short(t.host)) end
    return t
end

function BJ:OpenTable()
    if self.table then return nil, string.format("%s already has a table open in your group (one per group).", short(self.table.host)) end
    if not ns.Comm.available then return nil, "Addon messaging is unavailable, so Blackjack can't be played." end
    if not ns.Comm.GroupChannel() then return nil, "Join a party or raid first: Blackjack is played with your group." end
    local now = ns.Now()
    local t = newView(ns.NewId(), me(), true, now)
    self.table, self.closed = t, nil
    self:ApplyOpen(t, 0)
    self:Emit(t, MSG.OPEN, 0)
    ns.Print("Blackjack table opened. Players in your group can now Join; you can sit too, or just host.")
    return t
end

function BJ:CloseTable()
    local t, err = hostTable(self)
    if not t then return nil, err end
    if t.round then self:VoidRound(t, "closed") end
    self:Emit(t, MSG.CLOSE)
    self:DropTable("closed")
    return true
end

function BJ:SetStake(value)
    local t, err = hostTable(self)
    if not t then return nil, err end
    if t.round then return nil, "The stake can only change between rounds." end
    local stake, perr = ns.Ledger.ParseWager(value)
    if not stake then return nil, perr end
    if t.phase == "ready" then
        self:ApplyReadyCheck(t, 0, ns.Now())
        self:Emit(t, MSG.READYCHECK, 0)
    end
    self:ApplyStake(t, stake)
    self:Emit(t, MSG.STAKE, stake)
    return stake
end

function BJ:StartRound()
    local t, err = hostTable(self)
    if not t then return nil, err end
    if t.round or t.phase ~= "open" then return nil, "A round or ready check is already running." end
    if self:SeatedCount(t) == 0 then return nil, "Nobody is seated yet." end
    if not self:AllSeatedReady(t) then
        self:ApplyReadyCheck(t, BJ.READY_TIMEOUT, ns.Now())
        self:Emit(t, MSG.READYCHECK, BJ.READY_TIMEOUT)
        return true
    end
    return self:Deal(t)
end

function BJ:AllSeatedReady(t)
    local any = false
    for seat = 1, BJ.MAX_SEATS do
        local s = t.seats[seat]
        if s then
            if not s.ready then return false end
            any = true
        end
    end
    return any
end

function BJ:Deal(t)
    local now, order = ns.Now(), {}
    for seat = 1, BJ.MAX_SEATS do
        if t.seats[seat] and t.seats[seat].ready then order[#order + 1] = seat end
    end
    if #order == 0 then
        self:ApplyReadyCheck(t, 0, now)
        self:Emit(t, MSG.READYCHECK, 0)
        ns.Print("Nobody was ready, so no round was dealt.")
        return nil, "Nobody was ready."
    end
    local deck = Rules.Shuffle(self.rng)
    local deckText, salt, rid = Rules.EncodeDeck(deck), Rules.MakeSalt(self.rng), t.roundNo + 1
    local fingerprint = Rules.Fingerprint(t.id, rid, salt, deckText)
    self.secret = { tableId = t.id, roundId = rid, deck = deck, salt = salt, deckText = deckText }
    local cards = {}
    for k = 1, 2 * #order + 1 do cards[k] = { c = deck[k], i = k } end
    local cardsStr = Rules.EncodeCards(cards)
    if not self:ApplyDeal(t, rid, t.stake, fingerprint, orderText(order), cardsStr, now) then return nil, "deal failed" end
    self:Emit(t, MSG.DEAL, rid, t.stake, fingerprint, orderText(order), cardsStr)
    self:CheckDealer(t)
    return true
end

-- Once no hand is left to play, the dealer draws and the round ends with the deck reveal.
function BJ:CheckDealer(t)
    local r, secret = t.round, self.secret
    if not t.isHost or not r or not secret or secret.roundId ~= r.id then return end
    for _, hand in pairs(r.hands) do
        if hand.status == "play" then return end
    end
    local dealer = Rules.EncodeCards((Rules.DealerPlay(secret.deck, r.dealer[1], r.used + 1)))
    self:ApplyEnd(t, r.id, dealer, secret.salt, secret.deckText, ns.Now())
    self:Emit(t, MSG.END, r.id, dealer, secret.salt, secret.deckText)
    self.secret = nil
    self:ClearLeavers(t)
end

function BJ:VoidRound(t, reason)
    local r = t.round
    if not r then return end
    self:ApplyVoid(t, r.id, reason)
    self:Emit(t, MSG.VOID, r.id, reason)
    self.secret = nil
    self:ClearLeavers(t)
end

-- Seats of players who left mid-round (or the group) open up once the round is over.
function BJ:ClearLeavers(t)
    if t.round then return end
    for seat = 1, BJ.MAX_SEATS do
        local s = t.seats[seat]
        if s and (s.leaving or (not Util.SameName(s.name, me()) and not ns.Comm.InMyGroup(s.name))) then
            self:ApplySeat(t, seat, nil)
            self:Emit(t, MSG.SEAT, seat, "", 0)
        end
    end
end

function BJ:HostJoin(t, name)
    if t.round then return nil, "Wait for the round to end; you can join between rounds." end
    if self:SeatOf(t, name) then return nil, "Already seated." end
    for seat = 1, BJ.MAX_SEATS do
        if not t.seats[seat] then
            self:ApplySeat(t, seat, name, false)
            self:Emit(t, MSG.SEAT, seat, name, 0)
            return seat
        end
    end
    return nil, "The table is full. You can still watch."
end

function BJ:HostLeave(t, name)
    local seat = self:SeatOf(t, name)
    if not seat then return nil, "Not seated." end
    local r = t.round
    local hand = r and r.hands[seat]
    if hand then
        t.seats[seat].leaving = true
        if hand.status == "play" then
            self:ApplyStood(t, r.id, seat, "l", ns.Now())
            self:Emit(t, MSG.STOOD, r.id, seat, "l")
            self:CheckDealer(t)
        end
        return true
    end
    self:ApplySeat(t, seat, nil)
    self:Emit(t, MSG.SEAT, seat, "", 0)
    return true
end

function BJ:HostReady(t, name, stake, ready)
    local seat = self:SeatOf(t, name)
    -- Unready is accepted mid-round too (it only affects later rounds); Ready waits for the round to end.
    if not seat or (t.round and ready) then return nil end
    if ready and Util.ToInt(stake, 0) ~= t.stake then
        self.counters.stale = self.counters.stale + 1
        return nil
    end
    self:ApplySeat(t, seat, t.seats[seat].name, ready)
    self:Emit(t, MSG.SEAT, seat, t.seats[seat].name, ready and 1 or 0)
    return true
end

-- A Hit or Stand from the hand's owner. `n` is how many cards they saw, so repeats and stale requests do nothing.
function BJ:HostAction(t, name, rid, n, hit)
    local r, seat = t.round, self:SeatOf(t, name)
    local hand = r and seat and r.hands[seat]
    if not hand or r.id ~= Util.ToInt(rid, 1) or hand.status ~= "play" or Util.ToInt(n, 0) ~= #hand.cards then
        self.counters.stale = self.counters.stale + 1
        return nil
    end
    if hit then
        local pos = r.used + 1
        local card = Rules.EncodeCards({ { c = self.secret.deck[pos], i = pos } })
        self:ApplyCard(t, r.id, seat, card, ns.Now())
        self:Emit(t, MSG.CARD, r.id, seat, card)
    else
        self:ApplyStood(t, r.id, seat, "s", ns.Now())
        self:Emit(t, MSG.STOOD, r.id, seat, "s")
    end
    self:CheckDealer(t)
    return true
end

function BJ:SendSnapshot(t, now)
    local r = t.round
    self.counters.snapshots = self.counters.snapshots + 1
    t.snapshotAt, t.snapshotQueued = now, nil
    local readyLeft = t.phase == "ready" and t.readyDeadline and math.max(0, math.ceil(t.readyDeadline - now)) or ""
    send(MSG.SNAP_TABLE, t.id, t.seq, t.stake, t.phase, t.roundNo, r and r.id or "", r and r.stake or "",
        r and r.fingerprint or "", r and orderText(r.order) or "", readyLeft, r and Rules.EncodeCards(r.dealer) or "")
    local count = 0
    for seat = 1, BJ.MAX_SEATS do
        local s = t.seats[seat]
        if s then
            count = count + 1
            local h = r and r.hands[seat]
            local left = h and h.status == "play" and math.max(0, math.ceil((h.deadline or now) - now)) or ""
            send(MSG.SNAP_SEAT, t.id, t.seq, seat, s.name, s.ready and 1 or 0, h and h.status or "", h and h.reason or "",
                h and Rules.EncodeCards(h.cards) or "", left)
        end
    end
    send(MSG.SNAP_END, t.id, t.seq, count)
end

function BJ:HostTick(t, now)
    if not ns.Comm.GroupChannel() then
        ns.Print("You left the group, so your Blackjack table closed.")
        return self:DropTable("host_left")
    end
    if t.round and ns.Comm.restricted then return self:VoidRound(t, "comm") end
    if t.snapshotQueued and now - (t.snapshotAt or 0) >= BJ.SNAPSHOT_COOLDOWN then self:SendSnapshot(t, now) end
    if now - (t.pingAt or 0) >= BJ.HEARTBEAT then
        t.pingAt = now
        send(MSG.PING, t.id, t.seq, t.phase)
    end
    -- Players who left the group: stand their hand now, free the seat once the round is over.
    for seat = 1, BJ.MAX_SEATS do
        local s = t.seats[seat]
        if s and not Util.SameName(s.name, me()) and not ns.Comm.InMyGroup(s.name) then
            if t.round and t.round.hands[seat] then
                self:HostLeave(t, s.name)
            elseif not t.round then
                self:ApplySeat(t, seat, nil)
                self:Emit(t, MSG.SEAT, seat, "", 0)
            end
        end
    end
    if t.phase == "ready" and (self:AllSeatedReady(t) or now >= (t.readyDeadline or now)) then
        self:Deal(t)
    end
    local r = t.round
    if r then
        for _, seat in ipairs(r.order) do
            local hand = r.hands[seat]
            if hand.status == "play" and now >= (hand.deadline or now) then
                self:ApplyStood(t, r.id, seat, "t", now)
                self:Emit(t, MSG.STOOD, r.id, seat, "t")
            end
        end
        self:CheckDealer(t)
    end
end

-- Player actions -----------------------------------------------------------------------------------------

local function needTable(self)
    local t = self.table
    if not t then return nil, "No Blackjack table is open in your group." end
    return t
end

function BJ:Join()
    local t, err = needTable(self)
    if not t then return nil, err end
    if self:SeatOf(t, me()) then return nil, "You already have a seat." end
    if t.round then return nil, "Wait for the round to end; you can join between rounds." end
    if self:SeatedCount(t) >= BJ.MAX_SEATS then return nil, "The table is full. You can still watch." end
    if t.isHost then return self:HostJoin(t, me()) end
    send(MSG.JOIN, t.id)
    return true
end

function BJ:Leave()
    local t, err = needTable(self)
    if not t then return nil, err end
    if not self:SeatOf(t, me()) then return nil, "You're not seated." end
    if self.pending then self.pending.leave = true end
    self.myReady = nil
    if t.isHost then return self:HostLeave(t, me()) end
    send(MSG.LEAVE, t.id)
    return true
end

-- Ready accepts the table's current stake for the coming rounds (until the host changes it).
function BJ:Ready(ready)
    if ready == nil then ready = true end
    local t, err = needTable(self)
    if not t then return nil, err end
    if not self:SeatOf(t, me()) then return nil, "Join the table first." end
    if t.round then return nil, "Wait for the round to end." end
    self.myReady = ready and { tableId = t.id, stake = t.stake } or nil
    if t.isHost then return self:HostReady(t, me(), t.stake, ready) end
    send(MSG.READY, t.id, t.stake, ready and 1 or 0)
    return true
end

local function action(self, hit)
    local hand, r = self:MyHand()
    if not hand then return nil, "You have no hand in play." end
    if hand.status ~= "play" then return nil, "Your hand is finished." end
    local t, p, now = self.table, self.pending, ns.Now()
    local key = hit and "hit" or "stand"
    if p[key] == #hand.cards and now - (p.at or 0) < BJ.ACTION_RETRY then return nil, "Waiting for the dealer..." end
    p[key], p.at = #hand.cards, now
    if t.isHost then return self:HostAction(t, me(), r.id, #hand.cards, hit) end
    send(hit and MSG.HIT or MSG.STAND, t.id, r.id, #hand.cards)
    return true
end

function BJ:Hit() return action(self, true) end
function BJ:Stand() return action(self, false) end

-- Network ------------------------------------------------------------------------------------------------

function BJ:RequestSync(tid, host, now)
    local req = self.syncReq
    if req and req.tid == tid and now - req.at < BJ.SYNC_RETRY then return end
    self.syncReq = { tid = tid, host = host, at = now, tries = (req and req.tid == tid and req.tries or 0) + 1 }
    local t = self.table
    if t and t.id == tid then t.sync = true end
    send(MSG.SYNC, tid)
end

-- Another table in the group: the one with the smaller id stays; a host whose table loses closes it.
function BJ:OnOtherTable(tid, sender, now)
    local t = self.table
    if t.isHost and tid < t.id then
        ns.Print(string.format("%s opened a Blackjack table first, so yours closed (one table per group).", short(sender)))
        self:CloseTable()
        self:RequestSync(tid, sender, now)
    end
end

function BJ:OnHostMessage(msgType, a, sender, now)
    local tid, seq = a[1], Util.ToInt(a[2], 1)
    if not tid or tid == "" or not seq then return end
    local t = self.table
    if t and t.id ~= tid then return self:OnOtherTable(tid, sender, now) end
    if not t then
        if msgType ~= MSG.OPEN or seq ~= 1 then return self:RequestSync(tid, sender, now) end
        t = newView(tid, sender, false, now)
        self.table, self.closed = t, nil
    end
    if t.isHost or not Util.SameName(sender, t.host) then return end
    t.heardAt = now
    if t.sync then return end -- waiting for a snapshot; it covers this message
    if seq <= t.seq then
        self.counters.stale = self.counters.stale + 1
        return
    end
    if seq > t.seq + 1 then
        self.counters.gap = self.counters.gap + 1
        return self:RequestSync(tid, sender, now)
    end
    if self:ApplyHost(t, msgType, a, now) then
        if self.table == t then t.seq = seq end
    else
        self.counters.rejected = self.counters.rejected + 1
        self:RequestSync(tid, sender, now)
    end
end

function BJ:OnSnapshot(msgType, a, sender, now)
    local tid, seq = a[1], Util.ToInt(a[2], 0)
    if not tid or not seq then return end
    local t, req = self.table, self.syncReq
    local wanted = (t and t.id == tid and t.sync and Util.SameName(sender, t.host))
        or (not t and req and req.tid == tid and Util.SameName(sender, req.host))
    if not wanted then return end
    if msgType == MSG.SNAP_TABLE then
        self.snap = { tid = tid, seq = seq, host = sender, head = a, seats = {} }
        return
    end
    local snap = self.snap
    if not snap or snap.tid ~= tid or snap.seq ~= seq or not Util.SameName(snap.host, sender) then return end
    if msgType == MSG.SNAP_SEAT then
        local seat = Util.ToInt(a[3], 1, BJ.MAX_SEATS)
        if seat then snap.seats[seat] = a end
    elseif msgType == MSG.SNAP_END then
        local count = 0
        for _ in pairs(snap.seats) do count = count + 1 end
        self.snap = nil
        if count == Util.ToInt(a[3], 0) then self:ApplySnapshot(snap, now) end
    end
end

-- Rebuilds this client's view from the host's snapshot. It holds only what has been dealt: never the deck.
function BJ:ApplySnapshot(snap, now)
    local h = snap.head
    local stake, roundNo = Util.ToInt(h[3], 0, ns.Ledger.MAX_WAGER), Util.ToInt(h[5], 0)
    local phase = h[4]
    if not stake or not roundNo or (phase ~= "open" and phase ~= "ready" and phase ~= "play") then return end
    local old = self.table
    local t = newView(snap.tid, snap.host, false, now)
    t.seq, t.stake, t.phase, t.roundNo = snap.seq, stake, phase, roundNo
    local readyLeft = Util.ToInt(h[10], 0)
    if phase == "ready" and readyLeft then t.readyDeadline = now + readyLeft end
    for seat, s in pairs(snap.seats) do
        local name = canon(s[4])
        if not name then return end
        t.seats[seat] = { name = name, ready = s[5] == "1" }
    end
    local oldRound = old and old.id == t.id and old.round
    local rid = Util.ToInt(h[6], 1)
    if rid then
        local order, dealer = parseOrder(h[9]), Rules.DecodeCards(h[11])
        local rstake = Util.ToInt(h[7], 0, ns.Ledger.MAX_WAGER)
        if not order or not dealer or #dealer ~= 1 or not rstake or not (h[8] or ""):match("^%x+$") then return end
        local r = {
            id = rid, tableId = t.id, stake = rstake, fingerprint = h[8]:lower(), order = order, hands = {},
            dealer = dealer, used = 1, startedAt = now, resynced = true,
        }
        for _, seat in ipairs(order) do
            local s = snap.seats[seat]
            local cards = s and Rules.DecodeCards(s[8])
            if not cards or #cards < 2 or not t.seats[seat] then return end
            local status = s[6]
            if status ~= "play" and status ~= "stand" and status ~= "bust" then return end
            r.hands[seat] = { name = t.seats[seat].name, cards = cards, status = status, reason = s[7] ~= "" and s[7] or nil,
                deadline = now + (Util.ToInt(s[9], 0) or BJ.TURN_TIMEOUT) }
            r.used = r.used + #cards
        end
        if oldRound and oldRound.id == rid then
            r.disputed, r.stakeMismatch = oldRound.disputed, oldRound.stakeMismatch
        end
        local mine = self:SeatOf(t, me())
        if mine and r.hands[mine] then
            r.mine = mine
            if not (self.pending and self.pending.rid == rid) then self.pending = { rid = rid } end
            local accepted = self.myReady and self.myReady.tableId == t.id and self.myReady.stake == rstake
            if rstake > 0 and not accepted then r.stakeMismatch = true end
        end
        t.round = r
    end
    if oldRound and not (t.round and t.round.id == oldRound.id) then
        -- The round ended or was voided while we were out of step: we can't verify it, so nothing is recorded.
        old.round = nil
        oldRound.void = "missed"
        oldRound.settled = true
        t.last = oldRound
        if oldRound.mine then
            ns.Print(string.format("Blackjack: this client missed the end of round %d, so nothing was recorded for it. Check with the table.", oldRound.id))
        end
    elseif old and old.id == t.id and not t.round then
        t.last = old.last
    end
    self.table, self.syncReq, self.closed = t, nil, nil
    local mine = self:SeatOf(t, me())
    local accepted = self.myReady and self.myReady.tableId == t.id and self.myReady.stake == t.stake
    if mine and t.seats[mine].ready and not accepted then
        -- The host still has us ready, but this client lost what it accepted (a /reload): ask to be marked unready so
        -- we aren't dealt in at a stake we can't confirm.
        send(MSG.READY, t.id, t.stake, 0)
    end
    local r = t.round
    if r and r.mine and r.stakeMismatch and not r.disputed then
        -- Dealt in but can't confirm the stake: dispute it for the whole table, so every ledger agrees.
        self:OwnFlag(t, r, "reload")
    end
    fire("sync", t)
end

function BJ:OnPlayerMessage(msgType, a, sender, now)
    local t = self.table
    if not t or a[1] ~= t.id then return end
    if msgType == MSG.FLAG then
        local rid = Util.ToInt(a[2], 1)
        local r = (t.round and t.round.id == rid and t.round) or (t.last and t.last.id == rid and not t.last.settled and t.last)
        local seat = r and self:SeatOf(t, sender)
        if r and seat and r.hands[seat] and Util.SameName(r.hands[seat].name, sender) and not r.disputed then
            r.disputed = a[3] ~= "" and a[3] or "other"
            ns.Print(string.format("|cffff9933Blackjack: %s disputes round %d (%s). No gold will be recorded for it.|r",
                short(sender), rid, BJ.FlagText(r.disputed)))
            fire("flag", t, r.disputed)
        end
        return
    end
    if not t.isHost then return end
    if msgType == MSG.SYNC then
        t.snapshotQueued = true
        if now - (t.snapshotAt or -math.huge) >= BJ.SNAPSHOT_COOLDOWN then self:SendSnapshot(t, now) end
    elseif msgType == MSG.JOIN then
        if self:SeatedCount(t) < BJ.MAX_SEATS then self:HostJoin(t, sender) end
    elseif msgType == MSG.LEAVE then
        self:HostLeave(t, sender)
    elseif msgType == MSG.READY then
        self:HostReady(t, sender, a[2], a[3] == "1")
    elseif msgType == MSG.HIT or msgType == MSG.STAND then
        self:HostAction(t, sender, a[2], a[3], msgType == MSG.HIT)
    end
end

function BJ:OnMessage(msg, sender, channel)
    -- Everything is group traffic between group members; whispers and strangers are ignored.
    if channel == "WHISPER" or not ns.Comm.InMyGroup(sender) then return end
    local msgType, a, now = msg.type, msg.args, ns.Now()
    if SEQUENCED[msgType] then return self:OnHostMessage(msgType, a, sender, now) end
    if msgType == MSG.PING then
        local t, tid, seq = self.table, a[1], Util.ToInt(a[2], 0)
        if not tid or tid == "" or not seq then return end
        if not t then return self:RequestSync(tid, sender, now) end
        if t.id ~= tid then return self:OnOtherTable(tid, sender, now) end
        if t.isHost or not Util.SameName(sender, t.host) then return end
        t.heardAt = now
        if seq > t.seq and not t.sync then self:RequestSync(tid, sender, now) end
        return
    end
    if msgType == MSG.SNAP_TABLE or msgType == MSG.SNAP_SEAT or msgType == MSG.SNAP_END then
        return self:OnSnapshot(msgType, a, sender, now)
    end
    return self:OnPlayerMessage(msgType, a, sender, now)
end

function BJ:OnTick(now)
    self:SettleDue(now)
    local req = self.syncReq
    if req and now - req.at >= BJ.SYNC_RETRY then
        if req.tries >= BJ.SYNC_TRIES then
            self.syncReq = nil
            local t = self.table
            if t and t.id == req.tid then
                ns.Print("Blackjack: lost track of the table (no reply from the host).")
                self:DropTable("desync")
            end
        else
            self:RequestSync(req.tid, req.host, now)
        end
    end
    local t = self.table
    if not t then return end
    if t.isHost then return self:HostTick(t, now) end
    if not ns.Comm.InMyGroup(t.host) then return self:DropTable("host_left") end
    local silent = now - (t.heardAt or now)
    if (t.round and silent > BJ.HOST_SILENCE) or silent > BJ.TABLE_SILENCE then self:DropTable("host_lost") end
end

function BJ:OnShutdown(now)
    self:SettleDue(now, true)
    local t = self.table
    if t and t.isHost then
        if t.round then self:VoidRound(t, "host_left") end
        self:Emit(t, MSG.CLOSE)
    end
end

ns.On("GROUP_CHANGED", function() BJ:OnTick(ns.Now()) end)
-- A host message that could not be sent leaves the round unverifiable for someone, so the host voids it.
ns.On("COMM_FAILED", function(item)
    local t = BJ.table
    if t and t.isHost and t.round and item and type(item.payload) == "string" and item.payload:find("^%d+%^BJ%^") then
        BJ:VoidRound(t, "comm")
    end
end)

ns.Hub:RegisterGame(BJ)
