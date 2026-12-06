local _, ns = ...
local Util, Session = ns.Util, ns.DeathRollSession

local DR = {
    id = "DR",
    name = "Death Roll",
    description = "Take turns rolling 1-N. Your roll becomes the next N. Whoever rolls a 1 loses.",
    sessions = {},
    buffer = {}, -- Blizzard rolls seen before any session could claim them
}
ns.DeathRoll = DR

local MSG = {
    INVITE = "INV", ACCEPT = "ACC", START = "STA", DECLINE = "DEC", CANCEL = "CAN", ROLL = "ROL",
    DOUBLE = "DON", DOUBLE_ANSWER = "DNA", -- double-or-nothing offer (loser -> winner) and its answer
}
DR.MSG = MSG

local MAX_SESSIONS = 20
local RECENT_SECONDS = 20
local BUFFER_SECONDS = 60 -- how long an unclaimed /roll may wait for session metadata
local BUFFER_MAX = 30
local ACCEPT_RETRY = 5 -- resend an unconfirmed acceptance once after this many seconds
local SPECTATOR_IDLE = 300 -- drop a spectated game with no activity for this long
DR.BUFFER_SECONDS, DR.SPECTATOR_IDLE = BUFFER_SECONDS, SPECTATOR_IDLE
local DOUBLE_WINDOW = 60 -- after a wagered loss, the loser has this long to offer double or nothing
local DOUBLE_TIMEOUT = 60 -- an unanswered offer counts as declined
local DOUBLE_SLACK = 10 -- extra wait on the offering side for a late answer
local LINK_TIMEOUT = 180 -- an accepted double that never turns into a game falls back to the earlier result
DR.DOUBLE_WINDOW, DR.DOUBLE_TIMEOUT, DR.DOUBLE_SLACK, DR.LINK_TIMEOUT = DOUBLE_WINDOW, DOUBLE_TIMEOUT, DOUBLE_SLACK, LINK_TIMEOUT

local function me() return ns.PlayerName() end
local function short(name) return Util.ShortName(name) end
local function setting(key) return ns.Settings.Get(key) end

-- Session lookup ---------------------------------------------------------

-- A finished wagered game of yours whose result isn't in the ledger yet. An accepted double or nothing hands the
-- chain over to its follow-up game, but stays unsettled until that game finishes in case it never gets played.
function DR:Unsettled(s)
    if s.status ~= "finished" or (s.wager or 0) <= 0 or s.settled or s.role == "spectator" then return false end
    local link = s.don and s.don.state == "accepted" and self.sessions[s.don.newId]
    return not (link and link.status == "finished")
end

function DR:Store(s)
    self.sessions[s.id] = s
    local count, oldest = 0, nil
    for _, other in pairs(self.sessions) do
        count = count + 1
        if not other:IsOpen() and not self:Unsettled(other) and (not oldest or other.updatedAt < oldest.updatedAt) then oldest = other end
    end
    if count > MAX_SESSIONS and oldest then self.sessions[oldest.id] = nil end
end

-- The open game (invited or active) the local player is part of.
function DR:MyGame()
    local player = me()
    for _, s in pairs(self.sessions) do
        if s:IsOpen() and s:IsParticipant(player) then return s end
    end
end

function DR:Remove(s)
    if self.sessions[s.id] == s then self.sessions[s.id] = nil end
end

function DR:PendingInvite()
    local player = me()
    for _, s in pairs(self.sessions) do
        if s.status == "invited" and Util.SameName(s.guest, player) then return s end
    end
end

function DR:LastOwnSession()
    local player, best = me(), nil
    for _, s in pairs(self.sessions) do
        if s:IsParticipant(player) and (not best or s.updatedAt > best.updatedAt) then best = s end
    end
    return best
end

-- The session the UI should show: your own open game, otherwise the most recent open/just-finished one.
function DR:FocusSession(now)
    now = now or ns.Now()
    local mine = self:MyGame()
    if mine then return mine end
    local best
    for _, s in pairs(self.sessions) do
        -- A wager stays on screen until it settles, so the loser can still offer double or nothing.
        local relevant = s:IsOpen() or now - s.updatedAt <= RECENT_SECONDS
            or (s.don and s.don.state == "offered")
            or (self:Unsettled(s) and not (s.don and s.don.state == "accepted"))
        if relevant and (not best or s.updatedAt > best.updatedAt) then best = s end
    end
    return best
end

-- Text helpers (also used by the UI) ----------------------------------------

function DR.DescribeRoll(r)
    local mark = ""
    if r.source ~= "system" then mark = r.resync and " |cffff9933(reported, unverified)|r" or " |cffff9933(unverified)|r" end
    if r.corrected then mark = mark .. " (corrected)" end
    return string.format("%d. %s rolled %d (1-%d)%s", r.step, short(r.roller), r.value, r.max, mark)
end

-- " for 50g" for a wagered game, "" otherwise.
function DR.StakeText(s)
    if not s or (s.wager or 0) <= 0 then return "" end
    return " for " .. Util.Gold(s.wager)
end

-- Who owes whom for a finished wagered game: debtor, creditor, amount. In a double-or-nothing game the debt
-- doubles if the debtor loses again and is cancelled (amount 0) if they win. Nil when nothing was at stake.
function DR.WagerOutcome(s)
    if not s or s.status ~= "finished" or (s.wager or 0) <= 0 or not s.loser then return nil end
    if s.debtor and not Util.SameName(s.loser, s.debtor) then return nil, nil, 0 end
    return s.loser, s.winner, s.wager
end

function DR.WagerLine(s, player)
    if (s.wager or 0) <= 0 then return "" end
    if s.status ~= "finished" then
        return string.format("Wager: %s%s", Util.Gold(s.wager), s.debtor and " (double or nothing)" or "")
    end
    local debtor, creditor, amount = DR.WagerOutcome(s)
    local line
    if amount == 0 then
        line = "Double or nothing: the debt is cancelled."
    elseif Util.SameName(debtor, player) then
        line = string.format("You owe %s %s.", short(creditor), Util.Gold(amount))
    elseif Util.SameName(creditor, player) then
        line = string.format("%s owes you %s.", short(debtor), Util.Gold(amount))
    else
        line = string.format("%s owes %s %s.", short(debtor), short(creditor), Util.Gold(amount))
    end
    local don = s.don
    if don and don.state == "offered" then
        line = line .. string.format(" Double or nothing offered (%s)...", Util.Gold(don.stake))
    elseif don and don.state == "declined" then
        line = line .. " Double or nothing declined."
    elseif don and don.state == "accepted" then
        line = line .. string.format(" Double or nothing accepted (%s)!", Util.Gold(don.stake))
    end
    return line
end

function DR.DescribeStatus(s, player)
    if not s then return "No game yet. Pick an opponent and a starting number." end
    local host, guest = short(s.host), short(s.guest)
    local lines = {}
    local stake = DR.StakeText(s)
    if s.status == "invited" then
        if Util.SameName(s.guest, player) then
            lines[1] = string.format("%s challenges you (1-%d). Accept or decline.", host, s.limit)
        elseif Util.SameName(s.host, player) then
            lines[1] = string.format("Waiting for %s to accept (1-%d)...", guest, s.limit)
        else
            lines[1] = string.format("%s challenged %s (1-%d).", host, guest, s.limit)
        end
    elseif s.status == "accepting" then
        lines[1] = string.format("Accepted. Waiting for %s to confirm the start...", host)
    elseif s.status == "active" then
        local roller = s:CurrentRoller()
        if Util.SameName(roller, player) then
            lines[1] = string.format("Your turn: roll 1-%d", s.max)
        else
            lines[1] = string.format("%s's turn: roll 1-%d", short(roller), s.max)
        end
        if s.pending then lines[#lines + 1] = "Checking a reported roll..." end
    elseif s.status == "finished" then
        if Util.SameName(s.winner, player) then
            lines[1] = string.format("You win! %s rolled a 1.", short(s.loser))
        elseif Util.SameName(s.loser, player) then
            lines[1] = string.format("You rolled a 1. %s wins.", short(s.winner))
        else
            lines[1] = string.format("%s rolled a 1. %s wins!", short(s.loser), short(s.winner))
        end
    elseif s.status == "declined" then
        lines[1] = string.format("%s declined%s.", guest, s.reason == "busy" and " (already in a game)" or "")
    elseif s.status == "cancelled" then
        lines[1] = "Game cancelled."
    elseif s.status == "expired" then
        lines[1] = s.reason == "noconfirm" and string.format("%s never confirmed the start.", host) or "Challenge expired."
    end
    if s.manual then lines[#lines + 1] = "Manual game: the opponent rolls with /roll." end
    if stake ~= "" then lines[#lines + 1] = DR.WagerLine(s, player) end
    if not s:IsVerified() then
        lines[#lines + 1] = "|cffff9933Some rolls came from addon reports and could not be verified against /roll results.|r"
    end
    return table.concat(lines, "\n")
end

-- Notifications ----------------------------------------------------------------

-- Chat lines for the two players. Spectators get banners/sounds via the effects layer instead.
function DR:Announce(kind, s, extra)
    local player = me()
    if not s:IsParticipant(player) then return end
    local isHost = Util.SameName(s.host, player)
    local opp = short(s:Opponent(player))
    local text
    local stake = DR.StakeText(s)
    if kind == "invited" then
        if isHost then
            text = string.format("Challenged %s to a Death Roll (1-%d%s). Waiting for an answer...", opp, s.limit, stake)
        else
            text = string.format("%s challenges you to a Death Roll (1-%d%s). /fgh accept or /fgh decline", opp, s.limit, stake)
        end
    elseif kind == "started" then
        text = isHost and string.format("Manual Death Roll vs %s (1-%d). You roll first: /roll %d", opp, s.limit, s.limit)
            or string.format("%s started a Death Roll with you (1-%d). They roll first.", opp, s.limit)
    elseif kind == "accepting" then
        text = string.format("Accepted. Waiting for %s to confirm...", opp)
    elseif kind == "accepted" then
        text = isHost and string.format("%s accepted! Your roll: /roll %d (or press Roll).", opp, s.limit)
            or string.format("%s confirmed. They roll first.", opp)
    elseif kind == "declined" then
        text = isHost and string.format("%s declined%s.", opp, extra == "busy" and " (already in a game)" or "") or nil
    elseif kind == "cancelled" then
        if extra == "expired" then
            text = string.format("The challenge from %s had already expired.", opp)
        else
            text = string.format("Death Roll vs %s was cancelled.", opp)
        end
    elseif kind == "expired" then
        if s.reason == "noconfirm" then
            text = string.format("%s never confirmed the start, so the game was called off.", opp)
        else
            text = isHost and string.format("%s didn't answer in time.", opp) or string.format("The challenge from %s expired.", opp)
        end
    elseif kind == "rolled" then
        if Util.SameName(s:CurrentRoller(), player) then text = string.format("Your turn: /roll %d", s.max) end
    elseif kind == "finished" then
        if Util.SameName(s.winner, player) then
            text = string.format("You won the Death Roll vs %s!", opp)
        else
            text = string.format("You rolled a 1. %s wins the Death Roll.", opp)
        end
        if not s:IsVerified() then text = text .. " (includes unverified rolls)" end
        if stake ~= "" then
            text = text .. " " .. DR.WagerLine(s, player)
            if self:CanOfferDouble(s) then
                text = text .. string.format(" /fgh double offers double or nothing (%s).", Util.Gold(s.wager * 2))
            end
        end
    elseif kind == "double_offered" then
        local don = s.don
        if Util.SameName(s.winner, player) then
            text = string.format("%s offers double or nothing: 1-%d for %s. /fgh accept or /fgh decline (%ds)",
                opp, s.limit, Util.Gold(don.stake), DOUBLE_TIMEOUT)
        else
            text = string.format("You offered %s double or nothing for %s. Waiting for an answer...", opp, Util.Gold(don.stake))
        end
    elseif kind == "double_accepted" then
        if Util.SameName(s.loser, player) then
            text = string.format("%s accepted double or nothing! 1-%d for %s.", opp, s.limit, Util.Gold(s.don.stake))
        end
    elseif kind == "double_declined" then
        if Util.SameName(s.loser, player) then
            text = extra == "timeout" and string.format("%s didn't answer your double or nothing.", opp)
                or string.format("%s declined double or nothing.", opp)
        else
            text = extra == "timeout" and "The double or nothing offer timed out." or "You declined double or nothing."
        end
    elseif kind == "settled" then
        local debtor, _, amount = DR.WagerOutcome(s)
        if amount == 0 then
            text = string.format("Wager vs %s settled: the debt is cancelled.", opp)
        elseif Util.SameName(debtor, player) then
            text = string.format("Wager settled: you owe %s %s. Pay by trade or mail (/fgh pay), then /fgh paid.", opp, Util.Gold(amount))
        else
            text = string.format("Wager settled: %s owes you %s.", opp, Util.Gold(amount))
        end
    end
    if text then ns.Print(text) end
end

function DR:Emit(kind, s, extra)
    self:Announce(kind, s, extra)
    ns.Fire("DEATHROLL", kind, s, extra)
end

local function send(msgType, s, otherPlayer, ...)
    return ns.Comm:SendTo(DR.id, msgType, otherPlayer, ...)
end

-- Player actions -----------------------------------------------------------------

-- Names from the client (group members, the target) are kept exactly as given; only a name the player typed
-- that matches neither is capitalized word by word ("percy fawcett" -> "Percy Fawcett").
local function resolveOpponent(target)
    if type(target) ~= "string" or Util.Trim(target) == "" then return nil end
    local exact = ns.Comm.FindGroupMember(target)
    if not exact then
        local targetName = ns.TargetName()
        if targetName and Util.SameName(targetName, target) then exact = targetName end
    end
    return Util.NormalizeName(exact or Util.CapitalizeName(target), ns.PlayerRealm())
end

-- `link` (internal) makes the game the next one in a double-or-nothing chain.
function DR:Challenge(target, limit, manual, wager, link)
    local player = me()
    target = resolveOpponent(target)
    if not target then return nil, "Choose an opponent: type a name or target a player." end
    if Util.SameName(target, player) then return nil, "You can't death roll yourself." end
    if limit == nil or limit == "" then limit = setting("defaultLimit") end
    limit = Util.ToInt(limit, Session.MIN_LIMIT, Session.MAX_LIMIT)
    if not limit then
        return nil, string.format("The starting number must be a whole number from %d to %d.", Session.MIN_LIMIT, Session.MAX_LIMIT)
    end
    local wagerErr
    wager, wagerErr = ns.Ledger.ParseWager(wager)
    if not wager then return nil, wagerErr end
    if self:MyGame() then return nil, "Finish, decline or /fgh cancel your current game first." end
    if not manual and not ns.Comm.available then
        return nil, "Addon messaging is unavailable. Use a manual game instead: /fgh manual <name> <number>"
    end
    local s = Session.New({
        id = link and link.id or ns.NewId(), host = player, guest = target, limit = limit, now = ns.Now(),
        manual = manual, role = "host", status = manual and "active" or "invited", wager = wager,
        chain = link and link.chain, debtor = link and link.debtor, chainStep = link and link.chainStep,
    })
    s.baseWager = link and link.baseWager or wager
    self:Store(s)
    if not link then ns.Settings.Set("defaultLimit", limit) end
    local ok
    if s.wager > 0 then
        -- Extra trailing fields: older clients ignore them and see a normal game.
        ok = send(MSG.INVITE, s, target, s.id, s.host, s.guest, s.limit, manual and "m" or "i",
            s.wager, s.chain, s.debtor or "", s.chainStep)
    else
        ok = send(MSG.INVITE, s, target, s.id, s.host, s.guest, s.limit, manual and "m" or "i")
    end
    if not ok and not manual then
        ns.Print("Couldn't send the challenge right now; it will expire if it never arrives.")
    end
    self:Emit(manual and "started" or "invited", s)
    return s
end

function DR:Accept(id)
    local s = id and self.sessions[id] or self:PendingInvite()
    local player = me()
    if not s or s.status ~= "invited" or not Util.SameName(s.guest, player) then return nil, "You have no pending challenge." end
    local current = self:MyGame()
    if current and current ~= s then return nil, "Finish your current game first." end
    -- Stay "accepting" until the host confirms, so a lost or late acceptance can't strand us in a game.
    s:BeginAccept(ns.Now())
    send(MSG.ACCEPT, s, s.host, s.id)
    self:Emit("accepting", s)
    return s
end

function DR:Decline(id, reason)
    local s = id and self.sessions[id] or self:PendingInvite()
    if not s or s.status ~= "invited" or not Util.SameName(s.guest, me()) then return nil, "You have no pending challenge." end
    s:Decline(ns.Now(), reason)
    send(MSG.DECLINE, s, s.host, s.id, reason or "")
    self:Emit("declined", s, reason)
    return s
end

function DR:Cancel()
    local s = self:MyGame()
    if not s then return nil, "You're not in a game." end
    if s.status == "invited" and Util.SameName(s.guest, me()) then return self:Decline(s.id) end
    s:Cancel(me(), "cancelled", ns.Now())
    send(MSG.CANCEL, s, s:Opponent(me()), s.id, "cancelled")
    self:Emit("cancelled", s)
    return s
end

function DR:Rematch()
    if self:MyGame() then return nil, "You're already in a game." end
    local last = self:LastOwnSession()
    if not last then return nil, "No previous game to rematch." end
    return self:Challenge(last:Opponent(me()), last.limit, last.manual, last.baseWager or last.wager)
end

-- Asks the game client to roll. The outcome is generated by Blizzard and observed via CHAT_MSG_SYSTEM.
function DR:Roll()
    local s = self:MyGame()
    if not s or s.status ~= "active" then return nil, "You have no active game." end
    if not Util.SameName(s:CurrentRoller(), me()) then
        return nil, string.format("It's %s's turn.", short(s:CurrentRoller()))
    end
    if type(_G.RandomRoll) ~= "function" then return nil, string.format("Type /roll %d", s.max) end
    _G.RandomRoll(1, s.max)
    return s
end

-- Wagers and double or nothing ---------------------------------------------------------------
-- The addon only agrees on, records and reminds about wagers. It never moves gold: debts are paid by trade or mail.

-- The stake the local player may offer for double or nothing on finished game `s` right now, or nil, err.
function DR:CanOfferDouble(s, now)
    now = now or ns.Now()
    if not s or s.status ~= "finished" then return nil, "You have no finished wagered game to double." end
    local debtor, _, amount = DR.WagerOutcome(s)
    if not amount or amount <= 0 or not Util.SameName(debtor, me()) then
        return nil, "Only the player who lost a wager can offer double or nothing."
    end
    if s.manual then return nil, "Double or nothing needs the addon on both sides." end
    if s.don then return nil, "Double or nothing was already offered for that game." end
    if s.settled or now - (s.finishedAt or now) > DOUBLE_WINDOW then return nil, "Too late to offer double or nothing for that game." end
    if s:IsProvisional(now) then return nil, "Wait a moment until the last roll is confirmed." end
    if amount * 2 > ns.Ledger.MAX_WAGER then return nil, "The stake can't go any higher." end
    return amount * 2
end

function DR:OfferDouble(id)
    local now = ns.Now()
    local s = id and self.sessions[id] or self:LastOwnSession()
    local stake, err = self:CanOfferDouble(s, now)
    if not stake then return nil, err end
    if self:MyGame() then return nil, "Finish your current game first." end
    s.don = { state = "offered", at = now, newId = ns.NewId(), stake = stake }
    s.updatedAt = now
    send(MSG.DOUBLE, s, s.winner, s.id, s.don.newId, stake)
    self:Emit("double_offered", s)
    return s
end

-- The finished game whose loser is waiting for your double-or-nothing answer.
function DR:PendingDouble()
    local player = me()
    for _, s in pairs(self.sessions) do
        if s.don and s.don.state == "offered" and Util.SameName(s.winner, player) then return s end
    end
end

-- The finished game whose double-or-nothing offer created game `newId`.
function DR:DoubleOrigin(newId)
    for _, s in pairs(self.sessions) do
        if s.don and s.don.newId == newId then return s end
    end
end

-- Accepting starts the next game in the chain: same starting number, twice the stake, with the winner rolling first.
function DR:AnswerDouble(id, accept, reason)
    local s = id and self.sessions[id] or self:PendingDouble()
    if not s or not s.don or s.don.state ~= "offered" or not Util.SameName(s.winner, me()) then
        return nil, "Nobody is waiting for a double or nothing answer from you."
    end
    local don, now = s.don, ns.Now()
    if accept then
        if self:MyGame() then return nil, "Finish your current game first." end
        local link, err = self:Challenge(s.loser, s.limit, false, don.stake, {
            id = don.newId, chain = s.chain, debtor = s.loser, chainStep = (s.chainStep or 1) + 1,
            baseWager = s.baseWager or s.wager,
        })
        if not link then return nil, err end
        don.state, don.answeredAt = "accepted", now
        send(MSG.DOUBLE_ANSWER, s, s.loser, s.id, "a")
        ns.Fire("DEATHROLL", "updated", s)
        return link
    end
    don.state, don.answeredAt = "declined", now
    send(MSG.DOUBLE_ANSWER, s, s.loser, s.id, "d", reason or "")
    self:Emit("double_declined", s, reason)
    return s
end

-- Records the chain's result once nothing can change it any more: the result is confirmed and double or nothing
-- was declined, timed out, never offered in time, or accepted but never became a game. Both players record
-- independently from their own view.
-- `final` (logout or /reload: sessions live only in memory) records the current best result instead of waiting:
-- a provisional result is recorded as unverified, and an open or accepted offer whose linked game hasn't finished
-- records this game. A linked game recorded later still replaces it (the ledger keeps the highest chain step).
function DR:SettleIfDue(s, now, final)
    if s.settled or s.status ~= "finished" or (s.wager or 0) <= 0 or not ns.ledger then return end
    local player = me()
    local provisional = s:IsProvisional(now)
    if not s:IsParticipant(player) or (provisional and not final) then return end
    local debtor, creditor, amount = DR.WagerOutcome(s)
    if not amount then return end
    local state = s.don and s.don.state
    if final then
        local link = state == "accepted" and self.sessions[s.don.newId]
        if link and link.status == "finished" then return end -- the linked game settles the chain
    else
        if state == "offered" or state == "accepted" then return end
        if not state and amount > 0 and not s.manual and now - (s.finishedAt or now) < DOUBLE_WINDOW then return end
    end
    s.settled = true
    local entry = {
        chain = s.chain or s.id, step = s.chainStep or 1, game = s.id, amount = amount,
        at = ns.ServerTime(), verified = s:IsVerified() and not provisional,
    }
    if amount == 0 then
        entry.dir, entry.opponent = "none", s:Opponent(player)
    elseif Util.SameName(debtor, player) then
        entry.dir, entry.opponent = "owe", creditor
    else
        entry.dir, entry.opponent = "owed", debtor
    end
    if ns.ledger:Record(entry) then
        self:Emit("settled", s)
        ns.Fire("WAGERS")
    end
end

function DR:WagerTick(s, now)
    local don = s.don
    if don and don.state == "offered" then
        local age = now - don.at
        if Util.SameName(s.winner, me()) then
            if age >= DOUBLE_TIMEOUT then self:AnswerDouble(s.id, false, "timeout") end
        elseif age >= DOUBLE_TIMEOUT + DOUBLE_SLACK then
            don.state = "declined"
            self:Emit("double_declined", s, "timeout")
        end
    elseif don and don.state == "accepted" then
        local link = self.sessions[don.newId]
        local failed = link and (link.status == "declined" or link.status == "cancelled" or link.status == "expired")
        if failed or (not link and now - (don.answeredAt or don.at) > LINK_TIMEOUT) then
            don.state = "failed"
            ns.Fire("DEATHROLL", "updated", s)
        end
    end
    self:SettleIfDue(s, now)
end

-- Logout or /reload: settle every unsettled wager of ours with its current best result.
function DR:OnShutdown(now)
    for _, s in pairs(self.sessions) do self:SettleIfDue(s, now, true) end
end

-- Who the local player owes right now (the last game's winner, even before the wager settles), else the ledger.
function DR:CurrentDebt()
    local player, last = me(), self:LastOwnSession()
    if last and not (last.don and last.don.state == "accepted") then
        local debtor, creditor, amount = DR.WagerOutcome(last)
        local entry = ns.ledger and ns.ledger:Find(last.chain)
        if amount and amount > 0 and Util.SameName(debtor, player) and not (entry and entry.paid) then return creditor, amount end
    end
    local e = ns.ledger and ns.ledger:LatestDebt()
    if e then return e.opponent, e.amount end
end

-- Opens a trade with the player you owe. Never touches gold: the player enters the amount themselves.
function DR:PayNow(name, amount)
    if not name then name, amount = self:CurrentDebt() end
    if not name then return nil, "You don't owe anyone a wager." end
    local gold, who = Util.Gold(amount), short(name)
    local _, unit = ns.Comm.FindGroupMember(name)
    if not unit then return nil, string.format("%s isn't in your group. Group up to trade, or send %s by mail.", who, gold) end
    if type(_G.InitiateTrade) ~= "function" then return nil, string.format("Trading isn't available. Send %s %s by mail.", who, gold) end
    if type(_G.CheckInteractDistance) == "function" then
        local ok, near = pcall(_G.CheckInteractDistance, unit, 2)
        if ok and near == false then
            return nil, string.format("%s is too far away to trade. Move closer, or send %s by mail.", who, gold)
        end
    end
    if not pcall(_G.InitiateTrade, unit) then
        return nil, string.format("Couldn't open a trade with %s. Move closer, or send %s by mail.", who, gold)
    end
    ns.Print(string.format("Enter %s in the trade window.", gold))
    return true
end

-- Roll results and network ------------------------------------------------------------------

-- Stats are saved once a finished result can no longer be corrected by a late /roll.
function DR:RecordIfFinal(s, now)
    if s.status ~= "finished" or s.recorded or not ns.stats then return end
    local player = me()
    if not s:IsParticipant(player) or s:IsProvisional(now or ns.Now()) then return end
    s.recorded = true
    ns.stats:Record(s, player, ns.ServerTime())
end

function DR:AfterRoll(s)
    if s.status == "finished" then
        self:RecordIfFinal(s)
        self:Emit("finished", s)
    else
        self:Emit("rolled", s)
    end
end

-- Tell the other side (and group spectators) what we saw. Each player reports their own rolls;
-- in manual games the host also reports the opponent's rolls since they have no addon.
function DR:ReportRoll(s, r)
    local player = me()
    if not s:IsParticipant(player) then return end
    if not (Util.SameName(r.roller, player) or (s.manual and Util.SameName(s.host, player))) then return end
    send(MSG.ROLL, s, s:Opponent(player), s.id, s.host, s.guest, s.limit, r.step, r.roller, r.value, r.max, s.manual and "m" or "i")
end

-- Buffered Blizzard rolls -------------------------------------------------------------

function DR:BufferRoll(name, value, lo, hi, now)
    local buf = self.buffer
    buf[#buf + 1] = { name = name, value = value, lo = lo, hi = hi, at = now }
    while #buf > BUFFER_MAX do table.remove(buf, 1) end
end

function DR:PruneBuffer(now)
    local buf = self.buffer
    for i = #buf, 1, -1 do
        if now - buf[i].at > BUFFER_SECONDS then table.remove(buf, i) end
    end
end

-- Removes and returns the oldest locally seen roll by `name` over 1-max made at or after `since`
-- (and, when given, with exactly `value`).
function DR:TakeBuffered(name, max, since, value)
    for i, r in ipairs(self.buffer) do
        if Util.SameName(r.name, name) and r.lo == 1 and r.hi == max and r.at >= (since or 0)
            and (value == nil or r.value == value) then
            table.remove(self.buffer, i)
            return r.value
        end
    end
end

-- Applies buffered rolls that the session can now place (after it starts or resyncs).
function DR:Reconcile(s)
    while s.status == "active" do
        local value = self:TakeBuffered(s:CurrentRoller(), s.max, s.bufferSince or s.createdAt)
        if not value then return end
        if s:ApplyRoll(s:CurrentRoller(), value, 1, s.max, "system", ns.Now()) ~= "applied" then return end
        self:ReportRoll(s, s:LastRoll())
        self:AfterRoll(s)
    end
end

function DR:OnSystemRoll(name, value, lo, hi)
    local now, player = ns.Now(), me()
    local claimed = false
    for _, s in pairs(self.sessions) do
        if (s.status == "active" or s.status == "finished") and s:IsParticipant(name) then
            local result, reason = s:ApplyRoll(name, value, lo, hi, "system", now)
            if result == "applied" or result == "corrected" then
                claimed = true
                if result == "corrected" then s.recorded = nil end
                self:ReportRoll(s, s:LastRoll())
                self:AfterRoll(s)
            elseif result == "confirmed" then
                claimed = true
                self:RecordIfFinal(s, now)
                ns.Fire("DEATHROLL", "updated", s)
            elseif reason == "wrong_range" and Util.SameName(name, player) and Util.SameName(s:CurrentRoller(), player) then
                ns.Print(string.format("That roll didn't count. Roll 1-%d.", s.max))
            end
        end
    end
    if not claimed then self:BufferRoll(name, value, lo, hi, now) end
end

-- Spectated games disappear when either player is no longer in our group or the game goes quiet.
function DR:PruneSpectated(now)
    local player, changed = me(), false
    for id, s in pairs(self.sessions) do
        if not s:IsParticipant(player) then
            local gone = not (ns.Comm.InMyGroup(s.host) and ns.Comm.InMyGroup(s.guest))
            local idle = s:IsOpen() and now - s.updatedAt > SPECTATOR_IDLE
            if gone or idle then
                self.sessions[id] = nil
                changed = true
            end
        end
    end
    if changed then ns.Fire("DEATHROLL", "removed") end
end

function DR:OnTick(now)
    local timeout, ackTimeout = setting("inviteTimeout"), setting("acceptTimeout")
    for _, s in pairs(self.sessions) do
        if (s.status == "invited" or s.status == "accepting") and s:Expire(now, timeout, ackTimeout) then
            if s.reason == "noconfirm" then send(MSG.CANCEL, s, s.host, s.id, "noconfirm") end
            self:Emit("expired", s)
        elseif s.status == "accepting" and not s.acceptRetried and now - (s.acceptAt or now) >= ACCEPT_RETRY then
            s.acceptRetried = true
            send(MSG.ACCEPT, s, s.host, s.id)
        elseif s.pending then
            local result = s:Tick(now, setting("peerGrace"))
            if result == "applied" then
                self:AfterRoll(s)
                self:Reconcile(s)
            end
        elseif s.status == "finished" and not s.recorded then
            self:RecordIfFinal(s, now)
        end
        if s.status == "finished" then self:WagerTick(s, now) end
    end
    self:PruneBuffer(now)
    self:PruneSpectated(now)
end

ns.On("GROUP_CHANGED", function() DR:PruneSpectated(ns.Now()) end)

local function name(v) return Util.NormalizeName(ns.Comm.CanonicalName(v), ns.PlayerRealm()) end

-- Spectator-only sessions are only created from group traffic about two members of our group.
local function canSpectate(host, guest, channel)
    return channel ~= "WHISPER" and ns.Comm.InMyGroup(host) and ns.Comm.InMyGroup(guest)
end

-- Only /rolls seen at or after `since` can count. Every client cuts off where it learns the host started the game:
-- the host when it sends START, the others when START arrives (it is sent before any in-game roll), so rolls made
-- before the game started are ignored everywhere and all clients agree on the step and turn.
function DR:Start(s, now, since, noReconcile)
    if not s:Accept(now) then return false end
    s.bufferSince = since or now
    self:Emit("accepted", s)
    if not noReconcile then self:Reconcile(s) end
    return true
end

-- A roll report that starts or bootstraps our view of a game (missed START or INV). We can't tell which buffered
-- rolls belong to the game, so only the reported roll itself may come from the buffer, recognised by its exact
-- value; afterwards every older buffered roll is ignored so all clients agree on the step and turn.
function DR:PlaceBootstrapReport(s, step, roller, value, max, now)
    local step_, value_, max_ = Util.ToInt(step, 1), Util.ToInt(value, 1), Util.ToInt(max, 1)
    local seen = value_ and max_ and self:TakeBuffered(roller, max_, nil, value_)
    if step_ == s.step + 1 and s.status == "active" and Util.SameName(s:CurrentRoller(), roller) and max_ == s.max then
        if seen and s:ApplyRoll(roller, seen, 1, max_, "system", now) == "applied" then
            self:AfterRoll(s)
        elseif s:ReportPeerRoll(step, roller, value, max, now) == "pending" then
            ns.Fire("DEATHROLL", "updated", s)
        end
    elseif s:Resync(step, roller, seen or value, max, now, seen and "system") == "resynced" then
        self:AfterRoll(s)
    end
    s.bufferSince = now
end

function DR:OnRollReport(a, sender, channel, now, player)
    local id, host, guest = a[1], name(a[2]), name(a[3])
    local limit, step, roller, value, max, mode = a[4], a[5], name(a[6]), a[7], a[8], a[9]
    if not id or not host or not guest or not roller then return end
    -- Players only report their own rolls; in manual games the host also reports the guest's.
    local manualHostReport = mode == "m" and Util.SameName(sender, host) and Util.SameName(roller, guest)
    if not Util.SameName(sender, roller) and not manualHostReport then return end
    if not Util.SameName(sender, host) and not Util.SameName(sender, guest) then return end
    -- Our own rolls are always visible to us; never take someone else's word for them.
    if Util.SameName(roller, player) then return end

    local s = self.sessions[id]
    local isPlayer = Util.SameName(guest, player) or Util.SameName(host, player)
    if not s then
        -- A game we play in only starts through an invite we accepted; never from a roll report.
        if isPlayer or not canSpectate(host, guest, channel) then return end
        -- Missed the invite (late spectator, reload): bootstrap from the report.
        s = Session.New({
            id = id, host = host, guest = guest, limit = limit, now = now, manual = mode == "m",
            status = "active", role = "spectator",
        })
        if not s then return end
        self:Store(s)
        return self:PlaceBootstrapReport(s, step, roller, value, max, now)
    elseif not (Util.SameName(s.host, host) and Util.SameName(s.guest, guest)) then
        return
    end
    if s.status == "invited" then
        if Util.SameName(s.guest, player) then return end -- we never accepted
        -- Missed START.
        if not s:Accept(now) then return end
        return self:PlaceBootstrapReport(s, step, roller, value, max, now)
    elseif s.status == "accepting" then
        if not Util.SameName(sender, s.host) then return end
        -- The host's first roll doubles as the start confirmation.
        if not self:Start(s, now, now, true) then return end
        return self:PlaceBootstrapReport(s, step, roller, value, max, now)
    end

    local step_, max_ = Util.ToInt(step, 1), Util.ToInt(max, 1)
    -- Prefer a roll this client saw itself over the reported value.
    if step_ == s.step + 1 and s.status == "active" and Util.SameName(s:CurrentRoller(), roller) and max_ == s.max then
        local seen = self:TakeBuffered(roller, max_, s.bufferSince or s.createdAt)
        if seen and s:ApplyRoll(roller, seen, 1, max_, "system", now) == "applied" then
            self:AfterRoll(s)
            self:Reconcile(s)
            return
        end
    end
    local result = s:ReportPeerRoll(step, roller, value, max, now)
    if result == "gap" then
        local seen = max_ and self:TakeBuffered(roller, max_, s.bufferSince or s.createdAt)
        if s:Resync(step, roller, seen or value, max, now, seen and "system") == "resynced" then
            self:AfterRoll(s)
            self:Reconcile(s)
        end
    elseif result == "pending" then
        ns.Fire("DEATHROLL", "updated", s)
    end
end

function DR:OnMessage(msg, sender, channel)
    local a, t, now, player = msg.args, msg.type, ns.Now(), me()

    if t == MSG.INVITE then
        local id, host, guest, limit, mode = a[1], name(a[2]), name(a[3]), a[4], a[5]
        if not id or id == "" or not host or not guest then return end
        -- Optional wager fields (absent from older clients): wager, chain, debtor, chainStep.
        local wager = ns.Ledger.ParseWager(a[6])
        if not wager then return end
        local debtor = a[8] and a[8] ~= "" and name(a[8]) or nil
        if debtor and not Util.SameName(debtor, host) and not Util.SameName(debtor, guest) then return end
        if not Util.SameName(sender, host) or Util.SameName(host, player) then return end
        if self.sessions[id] then return end -- duplicate delivery
        local manual = mode == "m"
        local isGuest = Util.SameName(guest, player)
        if not isGuest and not canSpectate(host, guest, channel) then return end
        -- Chain fields are trusted only for a linked double-or-nothing game we know about (checked below); a spectator
        -- that missed the offer keeps them for display only, since spectators record nothing.
        local s = Session.New({
            id = id, host = host, guest = guest, limit = limit, now = now, manual = manual,
            status = manual and "active" or "invited", role = isGuest and "guest" or "spectator",
            wager = wager, chain = not isGuest and a[7] or nil, debtor = not isGuest and debtor or nil,
            chainStep = not isGuest and a[9] or nil,
        })
        if not s then return end
        if isGuest and self:MyGame() then
            s:Decline(now, "busy")
            self:Store(s)
            send(MSG.DECLINE, s, host, id, "busy")
            return
        end
        -- The winner accepted a double or nothing: this is the follow-up game the offer announced.
        local origin = self:DoubleOrigin(id)
        local linked = origin and not manual and Util.SameName(host, origin.winner) and Util.SameName(guest, origin.loser)
            and wager == origin.don.stake and s.limit == origin.limit
            and (origin.don.state == "offered" or origin.don.state == "accepted")
        if linked then
            s.chain, s.debtor, s.chainStep = origin.chain or origin.id, origin.loser, (origin.chainStep or 1) + 1
            origin.don.state = "accepted"
            s.baseWager = origin.baseWager or origin.wager
            self:Store(s)
            self:Emit("double_accepted", origin, s)
            if isGuest then self:Accept(id) end
            return
        end
        self:Store(s)
        self:Emit(s.status == "active" and "started" or "invited", s)
        if s.status == "active" then self:Reconcile(s) end
        return
    end

    if t == MSG.ROLL then return self:OnRollReport(a, sender, channel, now, player) end

    local s = self.sessions[a[1] or ""]
    if not s then return end
    local amHost = Util.SameName(s.host, player)
    if t == MSG.ACCEPT then
        if not Util.SameName(sender, s.guest) then return end
        if amHost then
            if s.status == "invited" then
                s:Accept(now)
                s.bufferSince = now -- our /rolls before this point don't count
                send(MSG.START, s, s.guest, s.id)
                self:Emit("accepted", s)
            elseif s.status == "active" and s.step == 0 then
                send(MSG.START, s, s.guest, s.id) -- our confirmation was probably lost
            elseif s.status == "expired" or s.status == "cancelled" then
                send(MSG.CANCEL, s, s.guest, s.id, s.status == "expired" and "expired" or "cancelled")
            end
        end
        -- Spectators wait for the host's START: the host may still /roll before our ACCEPT reaches it.
    elseif t == MSG.START then
        if Util.SameName(sender, s.host) and (s.status == "accepting" or (s.status == "invited" and s.role == "spectator")) then
            self:Start(s, now)
        end
    elseif t == MSG.DECLINE then
        if Util.SameName(sender, s.guest) and s:Decline(now, a[2]) then self:Emit("declined", s, a[2]) end
    elseif t == MSG.CANCEL then
        if s:IsParticipant(sender) and s:Cancel(sender, a[2], now) then self:Emit("cancelled", s, a[2]) end
    elseif t == MSG.DOUBLE then
        -- Only the player who owes this game's wager may offer; the stake is exactly twice the debt.
        local newId, stake = a[2], Util.ToInt(a[3], 1)
        if s.status ~= "finished" or s.don or not Util.SameName(sender, s.loser) then return end
        if not newId or newId == "" or self.sessions[newId] or s.manual then return end
        local debtor, _, amount = DR.WagerOutcome(s)
        if not amount or amount <= 0 or not Util.SameName(debtor, sender) or stake ~= amount * 2 then return end
        if Util.SameName(s.winner, player) and s.settled then
            send(MSG.DOUBLE_ANSWER, s, s.loser, s.id, "d", "late")
            return
        end
        s.don = { state = "offered", at = now, newId = newId, stake = stake }
        s.updatedAt = now
        self:Emit("double_offered", s)
    elseif t == MSG.DOUBLE_ANSWER then
        -- Only the winner answers.
        if not Util.SameName(sender, s.winner) or not s.don or s.don.state ~= "offered" then return end
        if a[2] == "a" then
            s.don.state, s.don.answeredAt = "accepted", now
            ns.Fire("DEATHROLL", "updated", s)
        elseif a[2] == "d" then
            s.don.state, s.don.answeredAt = "declined", now
            self:Emit("double_declined", s, a[3] ~= "" and a[3] or nil)
        end
    end
end

ns.Hub:RegisterGame(DR)
