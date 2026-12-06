local _, ns = ...
local Settings = ns.Settings

-- Main hub window: one pane per registered game, plus Stats and Settings.
local UI = { panes = {}, navOrder = {} }
ns.UI = UI

local WIDTH, HEIGHT, NAV_W = 480, 400, 110

function UI.MakeButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w or 100, h or 22)
    b:SetText(text)
    return b
end

function UI.MakeEditBox(parent, w)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(w, 20)
    e:SetAutoFocus(false)
    e:SetScript("OnEscapePressed", e.ClearFocus)
    e:SetScript("OnEnterPressed", e.ClearFocus)
    return e
end

function UI.MakeText(parent, font, w)
    local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    t:SetJustifyH("LEFT")
    t:SetJustifyV("TOP")
    if w then t:SetWidth(w) end
    return t
end

function UI:Build()
    local f = CreateFrame("Frame", "ForeverGameHubFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(WIDTH, HEIGHT)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:Hide()
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, f:GetName()) end

    local title = f.TitleText
    if not title then
        title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        title:SetPoint("TOP", 0, -5)
    end
    title:SetText(ns.title)

    local nav = CreateFrame("Frame", nil, f)
    nav:SetPoint("TOPLEFT", 12, -32)
    nav:SetPoint("BOTTOMLEFT", 12, 12)
    nav:SetWidth(NAV_W)
    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT", nav, "TOPRIGHT", 12, 0)
    content:SetPoint("BOTTOMRIGHT", -14, 12)
    self.frame, self.content = f, content

    local y = 0
    local function addNav(key, label, factory)
        local b = UI.MakeButton(nav, label, NAV_W, 22)
        b:SetPoint("TOPLEFT", 0, -y)
        b:SetScript("OnClick", function() UI:ShowPane(key) end)
        y = y + 26
        self.panes[key] = { factory = factory }
    end
    for _, game in ipairs(ns.Hub:GetGames()) do
        if game.CreatePanel then
            addNav(game.id, game.name, function(parent) return game:CreatePanel(parent) end)
        end
    end
    y = y + 12
    addNav("stats", "Stats", function(parent) return UI:CreateStatsPane(parent) end)
    addNav("settings", "Settings", function(parent) return UI:CreateSettingsPane(parent) end)

    local first = ns.Hub:GetGames()[1]
    self.current = first and first.id or "stats"
end

function UI:ShowPane(key)
    if not self.panes[key] then return end
    for k, pane in pairs(self.panes) do
        if k == key then
            if not pane.frame then
                pane.frame = pane.factory(self.content)
                pane.frame:SetAllPoints(self.content)
            end
            pane.frame:Show()
            if pane.frame.Refresh then pane.frame:Refresh() end
        elseif pane.frame then
            pane.frame:Hide()
        end
    end
    self.current = key
end

function UI:Show(key)
    if not self.frame then self:Build() end
    self.frame:Show()
    self:ShowPane(key or self.current)
end

function UI:Toggle()
    if self.frame and self.frame:IsShown() then
        self.frame:Hide()
    else
        self:Show()
    end
end

function UI:Refresh()
    if not (self.frame and self.frame:IsShown()) then return end
    local pane = self.panes[self.current]
    if pane and pane.frame and pane.frame.Refresh then pane.frame:Refresh() end
end

function UI:CreateStatsPane(parent)
    local p = CreateFrame("Frame", nil, parent)
    local header = UI.MakeText(p, "GameFontNormalLarge")
    header:SetPoint("TOPLEFT")
    header:SetText("Your stats")
    local summary = UI.MakeText(p, "GameFontHighlight", 320)
    summary:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -8)
    local lbHeader = UI.MakeText(p, "GameFontNormal")
    lbHeader:SetPoint("TOPLEFT", summary, "BOTTOMLEFT", 0, -14)
    lbHeader:SetText("Leaderboard (your record vs. each opponent)")
    local lb = UI.MakeText(p, "GameFontHighlightSmall", 320)
    lb:SetPoint("TOPLEFT", lbHeader, "BOTTOMLEFT", 0, -6)
    local note = UI.MakeText(p, "GameFontDisableSmall", 320)
    note:SetPoint("BOTTOMLEFT")
    note:SetText("Stats are stored locally per character. Reset with /fgh resetstats confirm")

    function p:Refresh()
        if not ns.stats then return end
        summary:SetText(table.concat(ns.stats:SummaryLines(), "\n"))
        local lines = ns.stats:LeaderboardLines(10)
        lb:SetText(#lines > 0 and table.concat(lines, "\n") or "No games yet.")
    end
    return p
end

function UI:CreateSettingsPane(parent)
    local p = CreateFrame("Frame", nil, parent)
    local header = UI.MakeText(p, "GameFontNormalLarge")
    header:SetPoint("TOPLEFT")
    header:SetText("Settings")
    local boxes = {}
    local anchor = header
    for _, key in ipairs(Settings.toggles) do
        local cb = CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, anchor == header and -8 or -2)
        local label = UI.MakeText(p, "GameFontHighlight")
        label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        label:SetText(Settings.labels[key])
        cb:SetScript("OnClick", function(self) Settings.Set(key, self:GetChecked() and true or false) end)
        boxes[key] = cb
        anchor = cb
    end
    local preview = UI.MakeButton(p, "Preview effects", 130)
    preview:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -12)
    preview:SetScript("OnClick", function() ns.Effects:Preview() end)

    function p:Refresh()
        for key, cb in pairs(boxes) do cb:SetChecked(Settings.Get(key)) end
    end
    return p
end

-- Invitation dialog ---------------------------------------------------------------

local INVITE_POPUP = "FOREVERGAMEHUB_DEATHROLL_INVITE"

local function registerInvitePopup()
    if type(StaticPopupDialogs) ~= "table" or StaticPopupDialogs[INVITE_POPUP] then return end
    StaticPopupDialogs[INVITE_POPUP] = {
        text = "%s challenges you to a Death Roll from 1-%s.\n\nNo gold is handled by this addon.",
        button1 = ACCEPT or "Accept",
        button2 = DECLINE or "Decline",
        OnAccept = function(_, data)
            local ok, err = ns.DeathRoll:Accept(data and data.id)
            if not ok and err then ns.Print(err) end
        end,
        OnCancel = function(_, data, reason)
            if reason == "clicked" then ns.DeathRoll:Decline(data and data.id) end
        end,
        timeout = Settings.Get("inviteTimeout"),
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
end

ns.On("DEATHROLL", function(kind, s)
    if not s then
        -- a spectated game was dropped; just redraw
    elseif kind == "invited" and ns.Util.SameName(s.guest, ns.PlayerName()) and type(StaticPopup_Show) == "function" then
        registerInvitePopup()
        UI.inviteId = s.id
        StaticPopup_Show(INVITE_POPUP, ns.Util.ShortName(s.host), tostring(s.limit), { id = s.id })
    elseif s.id == UI.inviteId and s.status ~= "invited" then
        UI.inviteId = nil
        if type(StaticPopup_Hide) == "function" then StaticPopup_Hide(INVITE_POPUP) end
    end
    UI:Refresh()
end)
ns.On("SETTINGS_CHANGED", function() UI:Refresh() end)
