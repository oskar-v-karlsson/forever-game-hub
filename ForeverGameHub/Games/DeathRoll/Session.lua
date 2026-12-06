local _, ns = ...
local Util = ns.Util

--[[ Pure death-roll state machine.
    Roll outcomes only ever enter through ApplyRoll with source "system" (a Blizzard /roll
    seen in CHAT_MSG_SYSTEM) or, when this client could not see the roll, through a peer's
    addon report that is held for a grace period and then applied as "peer" (unverified).
]]
local Session = {}
Session.__index = Session
ns.DeathRollSession = Session

Session.MIN_LIMIT = 2
Session.MAX_LIMIT = 1000000 -- Blizzard's /roll upper bound
Session.CONFIRM_WINDOW = 30 -- seconds a peer-reported roll can still be confirmed/corrected by a system roll

local function same(a, b) return Util.SameName(a, b) end

function Session.New(opts)
    local limit = Util.ToInt(opts.limit, Session.MIN_LIMIT, Session.MAX_LIMIT)
    if not limit then return nil, "invalid_limit" end
    if type(opts.id) ~= "string" or opts.id == "" or type(opts.host) ~= "string" or type(opts.guest) ~= "string" then
        return nil, "missing_field"
    end
    if same(opts.host, opts.guest) then return nil, "same_player" end
    local now = opts.now or 0
    return setmetatable({
        id = opts.id,
        host = opts.host,
        guest = opts.guest,
        players = { opts.host, opts.guest },
        limit = limit,
        max = limit,
        turn = 1, -- host rolls first
        step = 0,
        rolls = {},
        status = opts.status or "invited",
        manual = opts.manual and true or false,
        role = opts.role,
        createdAt = now,
        updatedAt = now,
        unverified = 0,
        -- Wagers (gold, honour-based): `chain` links double-or-nothing games, `debtor` is whose debt this game
        -- doubles (nil for the first game), `chainStep` counts games in the chain.
        wager = Util.ToInt(opts.wager, 0, 9999999) or 0,
        chain = (type(opts.chain) == "string" and opts.chain ~= "") and opts.chain or opts.id,
        debtor = opts.debtor,
        chainStep = Util.ToInt(opts.chainStep, 1) or 1,
    }, Session)
end

function Session:IndexOf(name)
    if same(name, self.players[1]) then return 1 end
    if same(name, self.players[2]) then return 2 end
end

function Session:IsParticipant(name) return self:IndexOf(name) ~= nil end

function Session:Opponent(name)
    local idx = self:IndexOf(name)
    return idx and self.players[3 - idx] or nil
end

function Session:CurrentRoller()
    if self.status == "active" then return self.players[self.turn] end
end

-- "accepting": the guest said yes but the host hasn't confirmed the start yet.
function Session:IsOpen() return self.status == "invited" or self.status == "accepting" or self.status == "active" end

function Session:IsVerified() return self.unverified == 0 and not self.resynced end

function Session:LastRoll() return self.rolls[#self.rolls] end

-- True while the latest roll is an unverified peer report that a system roll could still correct.
function Session:IsProvisional(now)
    local last = self:LastRoll()
    return last ~= nil and last.source ~= "system" and not last.resync
        and (now or 0) - (last.at or 0) <= Session.CONFIRM_WINDOW
end

function Session:FindStep(step)
    for i = #self.rolls, 1, -1 do
        if self.rolls[i].step == step then return self.rolls[i] end
    end
end

-- "none" | "low" | "medium" | "high" | "extreme" based on the current range.
function Session:Tension()
    if self.status ~= "active" then return "none" end
    if self.max <= 10 then return "extreme" end
    if self.max <= 50 then return "high" end
    if self.max <= 200 then return "medium" end
    return "low"
end

local function touch(self, now) self.updatedAt = now or self.updatedAt end

function Session:BeginAccept(now)
    if self.status ~= "invited" then return false end
    self.status = "accepting"
    self.acceptAt = now
    touch(self, now)
    return true
end

function Session:Accept(now)
    if self.status ~= "invited" and self.status ~= "accepting" then return false end
    self.status = "active"
    touch(self, now)
    return true
end

function Session:Decline(now, reason)
    if self.status ~= "invited" then return false end
    self.status = "declined"
    self.reason = reason
    touch(self, now)
    return true
end

function Session:Cancel(by, reason, now)
    if not self:IsOpen() then return false end
    self.status = "cancelled"
    self.cancelledBy = by
    self.reason = reason
    self.pending = nil
    touch(self, now)
    return true
end

-- Expires an unanswered invite (timeout) or an acceptance the host never confirmed (ackTimeout).
function Session:Expire(now, timeout, ackTimeout)
    if self.status == "invited" then
        if now - self.createdAt < timeout then return false end
    elseif self.status == "accepting" then
        if now - (self.acceptAt or self.createdAt) < (ackTimeout or timeout) then return false end
        self.reason = "noconfirm"
    else
        return false
    end
    self.status = "expired"
    touch(self, now)
    return true
end

local function settle(self, idx, value, now)
    self.winner, self.loser, self.finishedAt = nil, nil, nil
    if value == 1 then
        self.status = "finished"
        self.loser = self.players[idx]
        self.winner = self.players[3 - idx]
        self.finishedAt = now
    else
        self.status = "active"
        self.max = value
        self.turn = 3 - idx
    end
end

-- Returns "applied" | "confirmed" | "corrected" | "ignored", reason
function Session:ApplyRoll(roller, value, lo, hi, source, now)
    source = source or "system"
    value, lo, hi = Util.ToInt(value), Util.ToInt(lo), Util.ToInt(hi)
    if not (value and lo and hi) then return "ignored", "invalid" end
    local idx = self:IndexOf(roller)
    if not idx then return "ignored", "not_participant" end

    -- A system roll that matches a step we filled in from a peer report confirms (or corrects) it.
    local last = self:LastRoll()
    if source == "system" and last and last.source ~= "system" and not last.resync
        and last.playerIndex == idx and lo == 1 and hi == last.max
        and (self.status == "active" or self.status == "finished")
        and (now or 0) - (last.at or 0) <= Session.CONFIRM_WINDOW then
        last.source = "system"
        self.unverified = math.max(0, self.unverified - 1)
        touch(self, now)
        if value == last.value then return "confirmed" end
        last.value = value
        last.corrected = true
        settle(self, idx, value, now)
        return "corrected"
    end

    if self.status ~= "active" then return "ignored", "not_active" end
    if idx ~= self.turn then return "ignored", "out_of_turn" end
    if lo ~= 1 or hi ~= self.max then return "ignored", "wrong_range" end
    if value < 1 or value > hi then return "ignored", "invalid" end

    self.step = self.step + 1
    self.rolls[#self.rolls + 1] = {
        step = self.step, roller = self.players[idx], playerIndex = idx,
        value = value, max = hi, source = source, at = now,
    }
    if source ~= "system" then self.unverified = self.unverified + 1 end
    if self.pending and self.pending.step <= self.step then self.pending = nil end
    touch(self, now)
    settle(self, idx, value, now)
    return "applied"
end

-- A participant's addon report of a roll. Returns "pending" | "duplicate" | "gap" | "ignored", reason
function Session:ReportPeerRoll(step, roller, value, max, now)
    step, value, max = Util.ToInt(step, 1), Util.ToInt(value, 1), Util.ToInt(max, 1)
    if not (step and value and max) or value > max then return "ignored", "invalid" end
    local idx = self:IndexOf(roller)
    if not idx then return "ignored", "not_participant" end
    if step <= self.step then
        local r = self:FindStep(step)
        if r and r.playerIndex == idx and r.value == value and r.max == max then return "duplicate" end
        return "ignored", "stale"
    end
    if self.status ~= "active" then return "ignored", "not_active" end
    if step == self.step + 1 then
        if idx ~= self.turn or max ~= self.max then return "ignored", "mismatch" end
        if self.pending and self.pending.step == step then return "duplicate" end
        self.pending = { step = step, roller = self.players[idx], value = value, max = max, at = now }
        return "pending"
    end
    return "gap"
end

-- Applies a pending peer report once the grace period passes without a matching system roll.
function Session:Tick(now, grace)
    local p = self.pending
    if p and now - p.at >= grace then
        self.pending = nil
        return self:ApplyRoll(p.roller, p.value, 1, p.max, "peer", now)
    end
end

-- Adopts a peer-reported position after missing earlier messages/rolls (e.g. a late spectator).
-- source "system" means this client saw the Blizzard roll for that step itself; earlier steps stay unverified.
function Session:Resync(step, roller, value, max, now, source)
    step, value, max = Util.ToInt(step, 1), Util.ToInt(value, 1), Util.ToInt(max, 1)
    if not (step and value and max) or value > max or max > self.limit then return "ignored", "invalid" end
    local idx = self:IndexOf(roller)
    if not idx then return "ignored", "not_participant" end
    if not self:IsOpen() or step <= self.step then return "ignored", "stale" end
    self.step = step
    self.rolls[#self.rolls + 1] = {
        step = step, roller = self.players[idx], playerIndex = idx,
        value = value, max = max, source = source == "system" and "system" or "peer", resync = true, at = now,
    }
    if source ~= "system" then self.unverified = self.unverified + 1 end
    self.resynced = true
    self.pending = nil
    touch(self, now)
    settle(self, idx, value, now)
    return "resynced"
end
