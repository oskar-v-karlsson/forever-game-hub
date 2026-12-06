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

local MSG = { INVITE = "INV", ACCEPT = "ACC", START = "STA", DECLINE = "DEC", CANCEL = "CAN", ROLL = "ROL" }
DR.MSG = MSG

local MAX_SESSIONS = 20
local RECENT_SECONDS = 20
local BUFFER_SECONDS = 60 -- how long an unclaimed /roll may wait for session metadata
local BUFFER_MAX = 30
local ACCEPT_RETRY = 5 -- resend an unconfirmed acceptance once after this many seconds
local SPECTATOR_IDLE = 300 -- drop a spectated game with no activity for this long
DR.BUFFER_SECONDS, DR.SPECTATOR_IDLE = BUFFER_SECONDS, SPECTATOR_IDLE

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

function DR:Challenge(target, limit, manual)
    local player = me()
    target = resolveOpponent(target)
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
        if not Util.SameName(sender, host) or Util.SameName(host, player) then return end
        if self.sessions[id] then return end -- duplicate delivery
        local manual = mode == "m"
        local isGuest = Util.SameName(guest, player)
        if not isGuest and not canSpectate(host, guest, channel) then return end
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
    end
end

ns.Hub:RegisterGame(DR)
