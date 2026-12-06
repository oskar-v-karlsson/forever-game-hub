local _, ns = ...
local Util, Settings, Style = ns.Util, ns.Settings, ns.Style

-- The game popup: a movable "duel card" for the current/just-finished game, shown to both players and
-- group spectators. It collapses to a slim one-line tracker (saved as the compactSpectator setting).
-- The Roll button lives only here, and only players see it.
--
-- Layout (full card, 320 wide; every row has a fixed top offset and height so nothing can overlap):
--   header    y=-8   h=16  title (left) | collapse + close buttons (top right)
--   players   y=-30  h=66  two 120-wide columns (portrait 40x40 over a one-line name), "VS" between them;
--             the stake (coin + "50g", 60x14) sits under VS at y=-72, inside the 60 px gap between the columns
--   max       y=-100 h=42  the current max, full width
--   turn      y=-144 h=16  whose turn it is / the result
--   bar       y=-164 h=8   danger bar, inset 12 on both sides
--   history   y=-178 h=28  roll chain, at most 2 lines
--   wager     y=-208 h=14  who owes whom / double-or-nothing state, wagered games only (+18 card height)
--   roll      bottom 10, 180x30, players only (card is 250 high with it, 214 without); its glow extends 5 px
--             on every side, the turn glow 4 px around each player column
--   end card  bottom 10, the loser's "Double or nothing (100g)" 170x26 at the left and "Pay now" 110x26 at the
--             right (centred when alone), in the same slot as the Roll button, which is hidden once a game ends
-- Collapsed: 320x30, one line of text from x=10 to the buttons on the right (a 64x20 Roll button for
-- players, glow 3 px, then collapse/close), plus a 3 px danger bar along the bottom.
local Spectator = {}
ns.Spectator = Spectator

Spectator.WIDTH = 320
Spectator.HEIGHT = 250
Spectator.HEIGHT_SPECTATOR = 214
Spectator.HEIGHT_COLLAPSED = 30
Spectator.WAGER_ROW = 18
Spectator.COLUMN_W = 120
Spectator.CHAIN_ITEMS = 9
Spectator.COUNTDOWN_SECONDS = 0.1
Spectator.ROLL_GLOW = 5 -- outset of the Roll button glow, the same on every side (3 on the small tracker button)
Spectator.ROLL_GLOW_SMALL = 3
Spectator.TURN_GLOW = 4
Spectator.SHAKE_SECONDS = 0.45

local SKULL = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"
local DEFAULT_PORTRAIT = "Interface\\Icons\\INV_Misc_Dice_01"
local GOLD = { 1, 0.82, 0 }
local COIN = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:0:0|t"

function Spectator.StakeLabel(s)
    if not s or (s.wager or 0) <= 0 then return "" end
    return COIN .. " " .. Util.Gold(s.wager)
end

local function call(obj, method, ...)
    if obj and type(obj[method]) == "function" then return obj[method](obj, ...) end
end

local function oneLine(fs, width)
    if width then fs:SetWidth(width) end
    call(fs, "SetWordWrap", false)
    call(fs, "SetMaxLines", 1)
    call(fs, "SetNonSpaceWrap", false)
end

local function makeText(parent, font, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetJustifyH(justify or "CENTER")
    call(fs, "SetJustifyV", "MIDDLE")
    return fs
end

local WHITE = "Interface\\Buttons\\WHITE8x8"

-- Fades `tex` from alpha aFrom (left/bottom) to aTo (right/top). Falls back to a flat colour when the client has
-- neither the modern SetGradient(orientation, colorA, colorB) nor the older SetGradientAlpha.
local function fade(tex, orientation, color, aFrom, aTo)
    local r, g, b = color[1], color[2], color[3]
    tex:SetTexture(WHITE)
    call(tex, "SetBlendMode", "ADD")
    if type(tex.SetGradient) == "function" and type(_G.CreateColor) == "function"
        and pcall(tex.SetGradient, tex, orientation, _G.CreateColor(r, g, b, aFrom), _G.CreateColor(r, g, b, aTo)) then
        return
    end
    if type(tex.SetGradientAlpha) == "function" and pcall(tex.SetGradientAlpha, tex, orientation, r, g, b, aFrom, r, g, b, aTo) then
        return
    end
    call(tex, "SetVertexColor", r, g, b, (aFrom + aTo) / 2)
end

-- A glow around `target` built from plain strips instead of a stretched glow texture (whose transparent padding
-- put the visible glow off-centre): four edges and four corners sit just outside the target's edges, all with
-- the same outset, and fade outward. The returned frame is shown/hidden/pulsed as one; :SetOutset(n) resizes it.
-- `fill` optionally tints the target's own area too.
function Spectator.MakeGlow(target, outset, color, alpha, fill)
    local glow = CreateFrame("Frame", nil, target)
    glow.target, glow.strips = target, {}
    -- One level below the target, so the tint never covers the button's art, a portrait or a name.
    local level = call(target, "GetFrameLevel")
    if type(level) == "number" and level > 0 then glow:SetFrameLevel(level - 1) end
    local function strip(name, orientation, aFrom, aTo, p1, r1, p2, r2)
        local t = glow:CreateTexture(nil, "OVERLAY")
        fade(t, orientation, color, aFrom, aTo)
        t:SetPoint(p1, target, r1)
        t:SetPoint(p2, target, r2)
        glow.strips[name] = t
        return t
    end
    local a, c = alpha or 0.8, (alpha or 0.8) * 0.5
    -- Edges span the target's sides; their thickness is the outset (set in SetOutset).
    strip("top", "VERTICAL", a, 0, "BOTTOMLEFT", "TOPLEFT", "BOTTOMRIGHT", "TOPRIGHT")
    strip("bottom", "VERTICAL", 0, a, "TOPLEFT", "BOTTOMLEFT", "TOPRIGHT", "BOTTOMRIGHT")
    strip("left", "HORIZONTAL", 0, a, "TOPRIGHT", "TOPLEFT", "BOTTOMRIGHT", "BOTTOMLEFT")
    strip("right", "HORIZONTAL", a, 0, "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT")
    -- Corners: outset x outset squares touching the target's corners.
    for _, k in ipairs({ { "topleft", "BOTTOMRIGHT", "TOPLEFT", 0, c }, { "topright", "BOTTOMLEFT", "TOPRIGHT", c, 0 },
        { "bottomleft", "TOPRIGHT", "BOTTOMLEFT", 0, c }, { "bottomright", "TOPLEFT", "BOTTOMRIGHT", c, 0 } }) do
        local t = glow:CreateTexture(nil, "OVERLAY")
        fade(t, "HORIZONTAL", color, k[4], k[5])
        t:SetPoint(k[2], target, k[3])
        glow.strips[k[1]] = t
    end
    if fill then
        glow.fill = glow:CreateTexture(nil, "BACKGROUND")
        glow.fill:SetAllPoints(target)
        glow.fill:SetColorTexture(color[1], color[2], color[3], fill)
    end
    function glow:SetOutset(n)
        self.outset = n
        self:ClearAllPoints()
        self:SetPoint("TOPLEFT", target, "TOPLEFT", -n, n)
        self:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", n, -n)
        local s = self.strips
        s.top:SetHeight(n)
        s.bottom:SetHeight(n)
        s.left:SetWidth(n)
        s.right:SetWidth(n)
        for _, k in ipairs({ "topleft", "topright", "bottomleft", "bottomright" }) do s[k]:SetSize(n, n) end
    end
    glow:SetOutset(outset)
    glow:Hide()
    return glow
end

-- Unit token for a player's portrait: you, a group member, or your target.
function Spectator.UnitFor(name)
    if not name then return nil end
    if Util.SameName(name, ns.PlayerName()) then return "player" end
    if ns.Comm and ns.Comm.FindGroupMember then
        local _, unit = ns.Comm.FindGroupMember(name)
        if unit then return unit end
    end
    if ns.TargetName and Util.SameName(name, ns.TargetName()) then return "target" end
end

local function buildColumn(parent, side)
    local col = CreateFrame("Frame", nil, parent)
    col:SetSize(Spectator.COLUMN_W, 66)
    if side == "left" then
        col:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, -30)
    else
        col:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -10, -30)
    end
    col.glow = Spectator.MakeGlow(col, Spectator.TURN_GLOW, GOLD, 0.6, 0.16)
    col.glowAnim = col.glow:CreateAnimationGroup()
    call(col.glowAnim, "SetLooping", "BOUNCE")
    local a = col.glowAnim:CreateAnimation("Alpha")
    a:SetFromAlpha(1)
    a:SetToAlpha(0.35)
    a:SetDuration(0.6)

    col.portrait = col:CreateTexture(nil, "ARTWORK")
    col.portrait:SetSize(40, 40)
    col.portrait:SetPoint("TOP", col, "TOP", 0, -4)
    col.skull = col:CreateTexture(nil, "OVERLAY")
    col.skull:SetSize(28, 28)
    col.skull:SetPoint("CENTER", col.portrait, "CENTER")
    col.skull:SetTexture(SKULL)
    col.skull:Hide()

    col.name = makeText(col, "GameFontNormal")
    col.name:SetPoint("TOP", col.portrait, "BOTTOM", 0, -4)
    col.name:SetHeight(14)
    oneLine(col.name, Spectator.COLUMN_W - 4)
    return col
end

function Spectator:Build()
    local f = CreateFrame("Frame", "ForeverGameHubTracker", UIParent, "BackdropTemplate")
    f:SetSize(self.WIDTH, self.HEIGHT)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(frame)
        frame:StopMovingOrSizing()
        local point, _, relPoint, x, y = frame:GetPoint()
        if ns.db then ns.db.trackerPos = { point, relPoint, x, y } end
    end)
    local pos = ns.db and ns.db.trackerPos
    if pos then
        f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -220)
    end
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.05, 0.03, 0.03, 0.9)
    end

    -- Everything but the backdrop sits in `body`, which is what shakes on a low roll.
    local body = CreateFrame("Frame", nil, f)
    body:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    f.body = body

    local close = CreateFrame("Button", nil, body, "UIPanelCloseButton")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", body, "TOPRIGHT", -2, -3)
    close:SetScript("OnClick", function()
        local s = ns.DeathRoll:FocusSession()
        Spectator.dismissedId = s and s.id
        f:Hide()
    end)
    f.closeButton = close

    local collapse = CreateFrame("Button", nil, body, "UIPanelButtonTemplate")
    collapse:SetSize(20, 18)
    collapse:SetPoint("RIGHT", close, "LEFT", -2, 0)
    collapse:SetScript("OnClick", function()
        Settings.Set("compactSpectator", not Settings.Get("compactSpectator"))
    end)
    f.collapseButton = collapse

    f.title = makeText(body, "GameFontNormal", "LEFT")
    f.title:SetPoint("TOPLEFT", body, "TOPLEFT", 12, -8)
    f.title:SetHeight(16)
    oneLine(f.title, 200)

    -- Full card ---------------------------------------------------------------------------------
    local full = CreateFrame("Frame", nil, body)
    full:SetAllPoints(body)
    f.full = full
    f.left = buildColumn(full, "left")
    f.right = buildColumn(full, "right")
    f.vs = makeText(full, "GameFontNormalLarge")
    f.vs:SetPoint("TOP", full, "TOP", 0, -48)
    f.vs:SetSize(50, 20)
    f.vs:SetText("VS")
    call(f.vs, "SetTextColor", 0.75, 0.75, 0.75)
    f.stake = makeText(full, "GameFontNormalSmall")
    f.stake:SetPoint("TOP", full, "TOP", 0, -72)
    f.stake:SetHeight(14)
    oneLine(f.stake, 60)

    f.max = makeText(full, "GameFontNormalHuge")
    f.max:SetPoint("TOP", full, "TOP", 0, -100)
    f.max:SetHeight(42)
    oneLine(f.max, self.WIDTH - 24)
    local font, _, flags = call(f.max, "GetFont")
    if font then call(f.max, "SetFont", font, 38, flags ~= "" and flags or "OUTLINE") end

    f.turn = makeText(full, "GameFontHighlight")
    f.turn:SetPoint("TOP", full, "TOP", 0, -144)
    f.turn:SetHeight(16)
    oneLine(f.turn, self.WIDTH - 24)

    f.bar = CreateFrame("StatusBar", nil, full)
    f.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    f.bar:SetMinMaxValues(0, 1)
    f.bar:SetHeight(8)
    f.bar:SetPoint("TOPLEFT", full, "TOPLEFT", 12, -164)
    f.bar:SetPoint("TOPRIGHT", full, "TOPRIGHT", -12, -164)
    f.barBg = f.bar:CreateTexture(nil, "BACKGROUND")
    f.barBg:SetAllPoints()
    f.barBg:SetColorTexture(0, 0, 0, 0.5)

    f.history = makeText(full, "GameFontHighlightSmall")
    f.history:SetPoint("TOP", full, "TOP", 0, -178)
    f.history:SetSize(self.WIDTH - 24, 28)
    call(f.history, "SetJustifyV", "TOP")
    call(f.history, "SetWordWrap", true)
    call(f.history, "SetMaxLines", 2)

    f.wager = makeText(full, "GameFontNormalSmall")
    f.wager:SetPoint("TOP", full, "TOP", 0, -208)
    f.wager:SetHeight(14)
    oneLine(f.wager, self.WIDTH - 24)

    -- End card actions for a lost wager: offer double or nothing, or open a trade to pay.
    f.doubleButton = CreateFrame("Button", nil, full, "UIPanelButtonTemplate")
    f.doubleButton:SetSize(170, 26)
    f.doubleButton:SetScript("OnClick", function()
        local _, err = ns.DeathRoll:OfferDouble(Spectator.shownId)
        if err then ns.Print(err) end
    end)
    f.payButton = CreateFrame("Button", nil, full, "UIPanelButtonTemplate")
    f.payButton:SetSize(110, 26)
    f.payButton:SetText("Pay now")
    f.payButton:SetScript("OnClick", function()
        local _, err = ns.DeathRoll:PayNow()
        if err then ns.Print(err) end
    end)

    -- Roll button: players only, glowing and pulsing on your turn.
    local roll = CreateFrame("Button", "ForeverGameHubRollButton", body, "UIPanelButtonTemplate")
    roll:SetScript("OnClick", function()
        local _, err = ns.DeathRoll:Roll()
        if err then ns.Print(err) end
    end)
    -- Anchored to the button frame (the template's art fills it), not to its text.
    roll.glow = Spectator.MakeGlow(roll, Spectator.ROLL_GLOW, GOLD, 0.9)
    roll.pulse = roll.glow:CreateAnimationGroup()
    call(roll.pulse, "SetLooping", "BOUNCE")
    local p = roll.pulse:CreateAnimation("Alpha")
    p:SetFromAlpha(1)
    p:SetToAlpha(0.25)
    p:SetDuration(0.55)
    f.rollButton = roll

    -- Collapsed tracker --------------------------------------------------------------------------
    local slim = CreateFrame("Frame", nil, body)
    slim:SetAllPoints(body)
    f.slim = slim
    f.slimText = makeText(slim, "GameFontHighlight", "LEFT")
    f.slimText:SetHeight(14)
    f.slimBar = CreateFrame("StatusBar", nil, slim)
    f.slimBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    f.slimBar:SetMinMaxValues(0, 1)
    f.slimBar:SetHeight(3)
    f.slimBar:SetPoint("BOTTOMLEFT", slim, "BOTTOMLEFT", 6, 4)
    f.slimBar:SetPoint("BOTTOMRIGHT", slim, "BOTTOMRIGHT", -6, 4)

    f:SetScript("OnUpdate", nil)
    f:Hide()
    self.frame = f
end

-- Animations (count-down and shake) run from one OnUpdate that removes itself when idle.
local function onUpdate(f, elapsed)
    local self = Spectator
    elapsed = tonumber(elapsed) or 0
    local busy = false
    local cd = self.countdown
    if cd then
        cd.t = cd.t + elapsed
        local progress = cd.t / self.COUNTDOWN_SECONDS
        self:SetMaxText(Style.Countdown(cd.from, cd.to, progress), cd.limit)
        if progress >= 1 then self.countdown = nil else busy = true end
    end
    local sh = self.shake
    if sh then
        sh.t = sh.t + elapsed
        local left = 1 - sh.t / self.SHAKE_SECONDS
        local dx, dy = 0, 0
        if left > 0 then
            local amp = 7 * left
            dx, dy = (math.random() * 2 - 1) * amp, (math.random() * 2 - 1) * amp
            busy = true
        else
            self.shake = nil
        end
        f.body:ClearAllPoints()
        f.body:SetPoint("TOPLEFT", f, "TOPLEFT", dx, dy)
        f.body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", dx, dy)
    end
    if not busy then f:SetScript("OnUpdate", nil) end
end

local function animate(f) f:SetScript("OnUpdate", onUpdate) end

function Spectator:SetMaxText(value, limit)
    local f = self.frame
    if not f then return end
    f.max:SetText(tostring(value))
    call(f.max, "SetTextColor", Style.DangerColor(value, limit))
end

-- Popup shake for low rolls (no camera manipulation). Respects the effects and shake settings.
function Spectator:Shake()
    local f = self.frame
    if not f or not f:IsShown() then return false end
    if not Settings.PresentationAllowed("effects") or not Settings.Get("shake") then return false end
    self.shake = { t = 0 }
    animate(f)
    return true
end

-- The number the card shows: the starting max before any roll, the result after the game ends.
local function shownMax(s)
    local last = s:LastRoll()
    if s.status == "finished" then return last and last.value or 1 end
    if s.status == "active" then return s.max end
    return last and last.value or s.limit
end

local function turnText(s, player)
    local short = Util.ShortName
    if s.status == "active" then
        local roller = s:CurrentRoller()
        local text = Util.SameName(roller, player) and string.format("Your turn! Roll 1-%d", s.max)
            or string.format("%s's turn: 1-%d", short(roller), s.max)
        if s.pending then text = text .. "  (checking a report)" end
        return text
    elseif s.status == "finished" then
        if Util.SameName(s.winner, player) then return string.format("|cff4dff4dYou win!|r %s loses", short(s.loser)) end
        if Util.SameName(s.loser, player) then return string.format("|cffff3333You lose!|r %s wins", short(s.winner)) end
        return string.format("|cff4dff4d%s wins|r / |cffff3333%s loses|r", short(s.winner), short(s.loser))
    end
    local status = ns.DeathRoll.DescribeStatus(s, player)
    return (status:match("^[^\n]+")) or ""
end

local function setPortrait(col, name)
    local unit = Spectator.UnitFor(name)
    local ok = false
    if unit and type(SetPortraitTexture) == "function" then
        ok = pcall(SetPortraitTexture, col.portrait, unit)
    end
    if not ok then col.portrait:SetTexture(DEFAULT_PORTRAIT) end
end

local function updateColumn(col, s, name, idx)
    col.name:SetText(Util.ShortName(name))
    setPortrait(col, name)
    local active = s.status == "active" and s.turn == idx
    local finished = s.status == "finished"
    col.glow:SetShown(active)
    if active then
        if not Settings.PresentationAllowed("effects") then
            col.glowAnim:Stop()
        elseif not col.glowAnim:IsPlaying() then
            col.glowAnim:Play()
        end
        call(col.name, "SetTextColor", GOLD[1], GOLD[2], GOLD[3])
    else
        col.glowAnim:Stop()
        if finished and Util.SameName(name, s.winner) then
            call(col.name, "SetTextColor", 0.3, 1, 0.3)
        elseif finished then
            call(col.name, "SetTextColor", 1, 0.25, 0.25)
        else
            call(col.name, "SetTextColor", 0.85, 0.85, 0.85)
        end
    end
    col.skull:SetShown(finished and Util.SameName(name, s.loser))
    call(col.portrait, "SetDesaturated", finished and Util.SameName(name, s.loser))
end

-- Roll button state: hidden for spectators; enabled and glowing only on your turn.
function Spectator:UpdateRollButton(s, player, small)
    local b = self.frame.rollButton
    local mine = s:IsParticipant(player) and s:IsOpen()
    b:SetShown(mine)
    if not mine then
        b.pulse:Stop()
        b.glow:Hide()
        return
    end
    local myTurn = s.status == "active" and Util.SameName(s:CurrentRoller(), player)
    b:SetEnabled(myTurn)
    b:SetAlpha(myTurn and 1 or 0.5)
    if small then
        b:SetText("Roll")
    else
        b:SetText(myTurn and string.format("ROLL 1-%d", s.max) or (s.status == "active" and "Waiting..." or "Roll"))
    end
    b.glow:SetShown(myTurn)
    if myTurn and Settings.PresentationAllowed("effects") then
        if not b.pulse:IsPlaying() then b.pulse:Play() end
    else
        b.pulse:Stop()
    end
end

-- The loser's end-card buttons. Returns true when at least one is shown.
function Spectator:UpdateWagerButtons(s, player)
    local f = self.frame
    local dbl, pay = f.doubleButton, f.payButton
    local stake = s.status == "finished" and ns.DeathRoll:CanOfferDouble(s)
    local debtor, _, amount = ns.DeathRoll.WagerOutcome(s)
    local owe = amount and amount > 0 and Util.SameName(debtor, player)
        and not (s.don and (s.don.state == "offered" or s.don.state == "accepted"))
    if stake then dbl:SetText(string.format("Double or nothing (%s)", Util.Gold(stake))) end
    dbl:SetShown(stake and true or false)
    pay:SetShown(owe and true or false)
    dbl:ClearAllPoints()
    pay:ClearAllPoints()
    if stake and owe then
        dbl:SetPoint("BOTTOMLEFT", f.full, "BOTTOMLEFT", 12, 12)
        pay:SetPoint("BOTTOMRIGHT", f.full, "BOTTOMRIGHT", -12, 12)
    else
        dbl:SetPoint("BOTTOM", f.full, "BOTTOM", 0, 12)
        pay:SetPoint("BOTTOM", f.full, "BOTTOM", 0, 12)
    end
    return (stake or owe) and true or false
end

-- Reopens the popup after it was closed. Returns false when there is no game to show.
function Spectator:ShowPopup()
    self.dismissedId = nil
    self:Update()
    return self.frame ~= nil and self.frame:IsShown() and true or false
end

function Spectator:Update()
    local s = ns.DeathRoll:FocusSession()
    -- Your own game always has a popup (it holds the Roll button); `spectate` only covers games you watch.
    local own = s and s:IsParticipant(ns.PlayerName())
    local hidden = not s or (not own and not Settings.Get("spectate")) or s.id == self.dismissedId
        or (Settings.Get("hideInCombat") and ns.InCombat())
    if hidden then
        if self.frame then self.frame:Hide() end
        return
    end
    if not self.frame then self:Build() end
    local f = self.frame
    local player = ns.PlayerName()
    local collapsed = Settings.Get("compactSpectator")
    local target = shownMax(s)

    -- Count down from the number on screen to the new one when it drops.
    local animated = false
    if self.shownId == s.id and self.shownValue and target < self.shownValue
        and Settings.PresentationAllowed("effects") then
        self.countdown = { from = self.shownValue, to = target, limit = s.limit, t = 0 }
        animate(f)
        animated = true
    elseif self.shownId ~= s.id then
        self.countdown = nil
    end
    self.shownId, self.shownValue = s.id, target

    local danger = s.status == "finished" and 0 or Style.Remaining(target, s.limit)
    local r, g, b = Style.DangerColor(target, s.limit)
    if s.status ~= "active" and s.status ~= "finished" then r, g, b = 0.6, 0.6, 0.6 end

    f.title:SetText(s:IsVerified() and "Death Roll" or "Death Roll |cffff9933(unverified)|r")
    f.collapseButton:SetText(collapsed and "+" or "-")
    f.full:SetShown(not collapsed)
    f.slim:SetShown(collapsed)
    f.title:SetShown(not collapsed)

    if collapsed then
        f:SetHeight(self.HEIGHT_COLLAPSED)
        local last = s:LastRoll()
        local parts = {
            string.format("%s v %s", Util.ShortName(s.host), Util.ShortName(s.guest)),
            Style.Colorize(tostring(target), r, g, b),
            turnText(s, player),
        }
        if (s.wager or 0) > 0 then table.insert(parts, 2, Spectator.StakeLabel(s)) end
        if last and s.status == "active" then parts[#parts + 1] = string.format("last %s %d", Util.ShortName(last.roller), last.value) end
        f.slimText:SetText(table.concat(parts, "  |cff888888|||r  "))
        local roll = f.rollButton
        roll:ClearAllPoints()
        roll:SetSize(64, 20)
        roll.glow:SetOutset(self.ROLL_GLOW_SMALL)
        roll:SetPoint("RIGHT", f.collapseButton, "LEFT", -4, 0)
        self:UpdateRollButton(s, player, true)
        f.slimText:ClearAllPoints()
        f.slimText:SetPoint("LEFT", f.slim, "LEFT", 10, 1)
        f.slimText:SetPoint("RIGHT", roll:IsShown() and roll or f.collapseButton, "LEFT", -6, 0)
        oneLine(f.slimText)
        f.slimBar:SetStatusBarColor(r, g, b)
        f.slimBar:SetValue(danger)
    else
        local wagered = (s.wager or 0) > 0
        f.stake:SetText(Spectator.StakeLabel(s))
        f.wager:SetShown(wagered)
        f.wager:SetText(wagered and ns.DeathRoll.WagerLine(s, player) or "")
        local actions = self:UpdateWagerButtons(s, player)
        local height = (s:IsParticipant(player) and s:IsOpen() or actions) and self.HEIGHT or self.HEIGHT_SPECTATOR
        f:SetHeight(height + (wagered and self.WAGER_ROW or 0))
        updateColumn(f.left, s, s.host, 1)
        updateColumn(f.right, s, s.guest, 2)
        if not animated and not self.countdown then self:SetMaxText(target, s.limit) end
        if s.status ~= "active" and s.status ~= "finished" then call(f.max, "SetTextColor", r, g, b) end
        f.turn:SetText(turnText(s, player))
        f.bar:SetStatusBarColor(r, g, b)
        f.bar:SetValue(danger)
        f.history:SetText(Style.FormatChain(s.limit, s.rolls, self.CHAIN_ITEMS))
        f.rollButton:ClearAllPoints()
        f.rollButton:SetSize(180, 30)
        f.rollButton.glow:SetOutset(self.ROLL_GLOW)
        f.rollButton:SetPoint("BOTTOM", f.body, "BOTTOM", 0, 10)
        self:UpdateRollButton(s, player)
    end
    f:Show()

    -- Re-check later so a finished game fades out of the tracker on its own.
    if not s:IsOpen() and not self.recheckPending then
        self.recheckPending = true
        ns.After(21, function()
            Spectator.recheckPending = false
            Spectator:Update()
        end)
    end
end

local function update() Spectator:Update() end
ns.On("DEATHROLL", function(kind, s)
    if kind == "invited" or kind == "started" then Spectator.dismissedId = nil end
    update()
end)
ns.On("COMBAT", update)
ns.On("SETTINGS_CHANGED", update)
