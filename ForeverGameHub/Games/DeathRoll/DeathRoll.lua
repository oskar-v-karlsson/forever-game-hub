local _, ns = ...
local Util, Session = ns.Util, ns.DeathRollSession

local DR = {
    id = "DR",
    name = "Death Roll",
    description = "Take turns rolling 1-N. Your roll becomes the next N. Whoever rolls a 1 loses.",
    sessions = {},
}
ns.DeathRoll = DR

local MSG = { INVITE = "INV", ACCEPT = "ACC", DECLINE = "DEC", CANCEL = "CAN", ROLL = "ROL" }
DR.MSG = MSG

local MAX_SESSIONS = 20
local RECENT_SECONDS = 20

local function me() return ns.PlayerName() end
local function short(name) return Util.ShortName(name) end
local function setting(key) return ns.Settings.Get(key) end

-- Session lookup ---------------------------------------------------------

function DR:Store(s)
    self.sessions[s.id] = s
    local count, oldest = 0, nil
    for _, other in pairs(self.sessions) do
        count = count + 1
        if not other:IsOpen() and (not oldest or other.updatedAt < oldest.updatedAt) then oldest = other end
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
        local relevant = s:IsOpen() or now - s.updatedAt <= RECENT_SECONDS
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

function DR.DescribeStatus(s, player)
    if not s then return "No game yet. Pick an opponent and a starting number." end
    local host, guest = short(s.host), short(s.guest)
    local lines = {}
    if s.status == "invited" then
        if Util.SameName(s.guest, player) then
            lines[1] = string.format("%s challenges you (1-%d). Accept or decline.", host, s.limit)
        elseif Util.SameName(s.host, player) then
            lines[1] = string.format("Waiting for %s to accept (1-%d)...", guest, s.limit)
        else
            lines[1] = string.format("%s challenged %s (1-%d).", host, guest, s.limit)
        end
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
        lines[1] = "Challenge expired."
    end
    if s.manual then lines[#lines + 1] = "Manual game: the opponent rolls with /roll." end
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
    if kind == "invited" then
        if isHost then
            text = string.format("Challenged %s to a Death Roll (1-%d). Waiting for an answer...", opp, s.limit)
        else
            text = string.format("%s challenges you to a Death Roll (1-%d). /fgh accept or /fgh decline", opp, s.limit)
        end
    elseif kind == "started" then
        text = isHost and string.format("Manual Death Roll vs %s (1-%d). You roll first: /roll %d", opp, s.limit, s.limit)
            or string.format("%s started a Death Roll with you (1-%d). They roll first.", opp, s.limit)
    elseif kind == "accepted" then
        text = isHost and string.format("%s accepted! Your roll: /roll %d (or press Roll).", opp, s.limit)
            or string.format("Accepted. %s rolls first.", opp)
    elseif kind == "declined" then
        text = isHost and string.format("%s declined%s.", opp, extra == "busy" and " (already in a game)" or "") or nil
    elseif kind == "cancelled" then
        text = string.format("Death Roll vs %s was cancelled.", opp)
    elseif kind == "expired" then
        text = isHost and string.format("%s didn't answer in time.", opp) or string.format("The challenge from %s expired.", opp)
    elseif kind == "rolled" then
        if Util.SameName(s:CurrentRoller(), player) then text = string.format("Your turn: /roll %d", s.max) end
    elseif kind == "finished" then
        if Util.SameName(s.winner, player) then
            text = string.format("You won the Death Roll vs %s!", opp)
        else
            text = string.format("You rolled a 1. %s wins the Death Roll.", opp)
        end
        if not s:IsVerified() then text = text .. " (includes unverified rolls)" end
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

function DR:Challenge(target, limit, manual)
    local player = me()
    target = Util.NormalizeName(Util.CapitalizeName(target), ns.PlayerRealm())
    if not target then return nil, "Choose an opponent: type a name or target a player." end
    if Util.SameName(target, player) then return nil, "You can't death roll yourself." end
    if limit == nil or limit == "" then limit = setting("defaultLimit") end
    limit = Util.ToInt(limit, Session.MIN_LIMIT, Session.MAX_LIMIT)
    if not limit then
        return nil, string.format("The starting number must be a whole number from %d to %d.", Session.MIN_LIMIT, Session.MAX_LIMIT)
    end
    if self:MyGame() then return nil, "Finish, decline or /fgh cancel your current game first." end
    if not manual and not ns.Comm.available then
        return nil, "Addon messaging is unavailable. Use a manual game instead: /fgh manual <name> <number>"
    end
    local s = Session.New({
        id = ns.NewId(), host = player, guest = target, limit = limit, now = ns.Now(),
        manual = manual, role = "host", status = manual and "active" or "invited",
    })
    self:Store(s)
    ns.Settings.Set("defaultLimit", limit)
    local ok = send(MSG.INVITE, s, target, s.id, s.host, s.guest, s.limit, manual and "m" or "i")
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
    s:Accept(ns.Now())
    send(MSG.ACCEPT, s, s.host, s.id)
    self:Emit("accepted", s)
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
    return self:Challenge(last:Opponent(me()), last.limit, last.manual)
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

-- Roll results and network ------------------------------------------------------------------

function DR:AfterRoll(s)
    if s.status == "finished" then
        local player = me()
        if s:IsParticipant(player) and ns.stats then ns.stats:Record(s, player, ns.ServerTime()) end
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

function DR:OnSystemRoll(name, value, lo, hi)
    local now, player = ns.Now(), me()
    for _, s in pairs(self.sessions) do
        if (s.status == "active" or s.status == "finished") and s:IsParticipant(name) then
            local result, reason = s:ApplyRoll(name, value, lo, hi, "system", now)
            if result == "applied" or result == "corrected" then
                self:ReportRoll(s, s:LastRoll())
                self:AfterRoll(s)
            elseif result == "confirmed" then
                ns.Fire("DEATHROLL", "updated", s)
            elseif reason == "wrong_range" and Util.SameName(name, player) and Util.SameName(s:CurrentRoller(), player) then
                ns.Print(string.format("That roll didn't count. Roll 1-%d.", s.max))
            end
        end
    end
end

function DR:OnTick(now)
    for _, s in pairs(self.sessions) do
        if s.status == "invited" and s:Expire(now, setting("inviteTimeout")) then
            self:Emit("expired", s)
        elseif s.pending then
            local result = s:Tick(now, setting("peerGrace"))
            if result == "applied" then self:AfterRoll(s) end
        end
    end
end

local function name(v) return Util.NormalizeName(v, ns.PlayerRealm()) end

function DR:OnMessage(msg, sender, channel)
    local a, t, now, player = msg.args, msg.type, ns.Now(), me()

    if t == MSG.INVITE then
        local id, host, guest, limit, mode = a[1], name(a[2]), name(a[3]), a[4], a[5]
        if not id or id == "" or not host or not guest then return end
        if not Util.SameName(sender, host) or Util.SameName(host, player) then return end
        if self.sessions[id] then return end -- duplicate delivery
        local manual = mode == "m"
        local isGuest = Util.SameName(guest, player)
        local s = Session.New({
            id = id, host = host, guest = guest, limit = limit, now = now, manual = manual,
            status = manual and "active" or "invited", role = isGuest and "guest" or "spectator",
        })
        if not s then return end
        if isGuest and self:MyGame() then
            s:Decline(now, "busy")
            self:Store(s)
            send(MSG.DECLINE, s, host, id, "busy")
            return
        end
        self:Store(s)
        self:Emit(s.status == "active" and "started" or "invited", s)
        return
    end

    if t == MSG.ROLL then
        local id, host, guest = a[1], name(a[2]), name(a[3])
        local limit, step, roller, value, max, mode = a[4], a[5], name(a[6]), a[7], a[8], a[9]
        if not id or not host or not guest then return end
        if not Util.SameName(sender, host) and not Util.SameName(sender, guest) then return end
        local s = self.sessions[id]
        if not s then
            -- Missed the invite (late spectator, reload): bootstrap from the report.
            s = Session.New({
                id = id, host = host, guest = guest, limit = limit, now = now, manual = mode == "m", status = "active",
                role = (Util.SameName(guest, player) or Util.SameName(host, player)) and "player" or "spectator",
            })
            if not s then return end
            self:Store(s)
        elseif not (Util.SameName(s.host, host) and Util.SameName(s.guest, guest)) then
            return
        end
        if s.status == "invited" then s:Accept(now) end
        local result = s:ReportPeerRoll(step, roller, value, max, now)
        if result == "gap" then
            if s:Resync(step, roller, value, max, now) == "resynced" then self:AfterRoll(s) end
        elseif result == "pending" then
            ns.Fire("DEATHROLL", "updated", s)
        end
        return
    end

    local s = self.sessions[a[1] or ""]
    if not s then return end
    if t == MSG.ACCEPT then
        if Util.SameName(sender, s.guest) and s:Accept(now) then self:Emit("accepted", s) end
    elseif t == MSG.DECLINE then
        if Util.SameName(sender, s.guest) and s:Decline(now, a[2]) then self:Emit("declined", s, a[2]) end
    elseif t == MSG.CANCEL then
        if s:IsParticipant(sender) and s:Cancel(sender, a[2], now) then self:Emit("cancelled", s, a[2]) end
    end
end

ns.Hub:RegisterGame(DR)
