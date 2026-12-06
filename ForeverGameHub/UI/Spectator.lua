local _, ns = ...
local Util, Settings = ns.Util, ns.Settings

-- Compact, movable tracker for the current/just-finished game (players and group spectators).
local Spectator = {}
ns.Spectator = Spectator

local TENSION_COLORS = {
    none = { 0.5, 0.5, 0.5 },
    low = { 0.2, 0.8, 0.2 },
    medium = { 0.9, 0.85, 0.1 },
    high = { 1, 0.5, 0.1 },
    extreme = { 1, 0.1, 0.1 },
}

function Spectator:Build()
    local f = CreateFrame("Frame", "ForeverGameHubTracker", UIParent, "BackdropTemplate")
    f:SetSize(250, 82)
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
        f:SetPoint("TOP", UIParent, "TOP", 0, -260)
    end
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0, 0, 0, 0.8)
    end

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOPLEFT", 10, -8)
    f.title:SetPoint("RIGHT", -24, 0)
    f.title:SetJustifyH("LEFT")
    f.line1 = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.line1:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -4)
    f.line1:SetPoint("RIGHT", -10, 0)
    f.line1:SetJustifyH("LEFT")
    f.line2 = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.line2:SetPoint("TOPLEFT", f.line1, "BOTTOMLEFT", 0, -3)
    f.line2:SetPoint("RIGHT", -10, 0)
    f.line2:SetJustifyH("LEFT")

    f.bar = CreateFrame("StatusBar", nil, f)
    f.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    f.bar:SetMinMaxValues(0, 1)
    f.bar:SetHeight(6)
    f.bar:SetPoint("BOTTOMLEFT", 8, 8)
    f.bar:SetPoint("BOTTOMRIGHT", -8, 8)

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function()
        local s = ns.DeathRoll:FocusSession()
        Spectator.dismissedId = s and s.id
        f:Hide()
    end)

    -- Gentle pulse while the range is in the danger zone.
    f.pulse = f:CreateAnimationGroup()
    f.pulse:SetLooping("BOUNCE")
    local a = f.pulse:CreateAnimation("Alpha")
    a:SetFromAlpha(1)
    a:SetToAlpha(0.55)
    a:SetDuration(0.5)

    f:Hide()
    self.frame = f
end

function Spectator:Update()
    local s = ns.DeathRoll:FocusSession()
    local hidden = not s or not Settings.Get("spectate") or s.id == self.dismissedId
        or (Settings.Get("hideInCombat") and ns.InCombat())
    if hidden then
        if self.frame then self.frame:Hide() end
        return
    end
    if not self.frame then self:Build() end
    local f = self.frame
    local player = ns.PlayerName()
    local compact = Settings.Get("compactSpectator")

    f.title:SetText(string.format("Death Roll: %s vs %s", Util.ShortName(s.host), Util.ShortName(s.guest)))
    local status = ns.DeathRoll.DescribeStatus(s, player)
    f.line1:SetText((status:match("^[^\n]+")) or "")

    local last = s:LastRoll()
    local detail = last and ns.DeathRoll.DescribeRoll(last) or string.format("Starting at 1-%d", s.limit)
    if not s:IsVerified() then detail = detail .. " |cffff9933[unverified]|r" end
    f.line2:SetText(detail)
    f.line2:SetShown(not compact)
    f:SetHeight(compact and 60 or 82)

    local tension = s:Tension()
    local c = TENSION_COLORS[tension] or TENSION_COLORS.none
    f.bar:SetStatusBarColor(c[1], c[2], c[3])
    local value = 0
    if s.status == "active" and s.limit > 1 then value = math.log(s.max) / math.log(s.limit) end
    f.bar:SetValue(value)

    if tension == "extreme" and Settings.PresentationAllowed("effects") then
        if not f.pulse:IsPlaying() then f.pulse:Play() end
    else
        f.pulse:Stop()
        f:SetAlpha(1)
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
