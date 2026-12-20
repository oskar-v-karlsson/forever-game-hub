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
    addNav("wagers", "Wagers", function(parent) return UI:CreateWagersPane(parent) end)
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
    lbHeader:SetText("Death Roll leaderboard (your record vs. each opponent)")
    local lb = UI.MakeText(p, "GameFontHighlightSmall", 320)
    lb:SetPoint("TOPLEFT", lbHeader, "BOTTOMLEFT", 0, -6)
    local note = UI.MakeText(p, "GameFontDisableSmall", 320)
    note:SetPoint("BOTTOMLEFT")
    note:SetText("Stats are stored locally per character. Reset with /fgh resetstats confirm")

    function p:Refresh()
        if not ns.stats then return end
        local lines = ns.stats:SummaryLines()
        lines[#lines + 1] = ""
        for _, line in ipairs(ns.stats:BlackjackLines()) do lines[#lines + 1] = line end
        summary:SetText(table.concat(lines, "\n"))
        local lines = ns.stats:LeaderboardLines(10)
        lb:SetText(#lines > 0 and table.concat(lines, "\n") or "No games yet.")
    end
    return p
end

-- Open wagers (with Mark paid, and Pay now for debts you owe) and a settled history.
UI.WAGER_ROWS = 6

function UI:CreateWagersPane(parent)
    local p = CreateFrame("Frame", nil, parent)
    local header = UI.MakeText(p, "GameFontNormalLarge")
    header:SetPoint("TOPLEFT")
    header:SetText("Wagers")
    local openHeader = UI.MakeText(p, "GameFontNormal")
    openHeader:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -8)
    openHeader:SetText("Open")
    local empty = UI.MakeText(p, "GameFontDisable", 320)
    empty:SetPoint("TOPLEFT", openHeader, "BOTTOMLEFT", 0, -6)
    empty:SetText("No open wagers.")

    -- Each row: description (one line, 160 wide), then "Pay now" (60) and "Paid" (50) buttons on the right.
    p.rows = {}
    for i = 1, UI.WAGER_ROWS do
        local row = CreateFrame("Frame", nil, p)
        row:SetSize(332, 22)
        row:SetPoint("TOPLEFT", openHeader, "BOTTOMLEFT", 0, -4 - (i - 1) * 24)
        row.text = UI.MakeText(row, "GameFontHighlightSmall", 210)
        row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
        if row.text.SetWordWrap then row.text:SetWordWrap(false) end
        row.paid = UI.MakeButton(row, "Paid", 50, 20)
        row.paid:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row.pay = UI.MakeButton(row, "Pay now", 64, 20)
        row.pay:SetPoint("RIGHT", row.paid, "LEFT", -4, 0)
        row.paid:SetScript("OnClick", function()
            if row.entry then ns.ledger:MarkPaid(row.entry, ns.ServerTime()) end
        end)
        row.pay:SetScript("OnClick", function()
            local e = row.entry
            if not e then return end
            local ok, err = ns.DeathRoll:PayNow(e.opponent, e.amount)
            if not ok and err then ns.Print(err) end
        end)
        row:Hide()
        p.rows[i] = row
    end

    local settledHeader = UI.MakeText(p, "GameFontNormal")
    settledHeader:SetPoint("TOPLEFT", openHeader, "BOTTOMLEFT", 0, -8 - UI.WAGER_ROWS * 24)
    settledHeader:SetText("Settled")
    local settled = UI.MakeText(p, "GameFontHighlightSmall", 320)
    settled:SetPoint("TOPLEFT", settledHeader, "BOTTOMLEFT", 0, -6)
    if settled.SetMaxLines then settled:SetMaxLines(5) end
    local note = UI.MakeText(p, "GameFontDisableSmall", 320)
    note:SetPoint("BOTTOMLEFT")
    note:SetText("Wagers are honour-based and stored per character. The addon never moves gold: settle by trade or mail.")

    function p:Refresh()
        if not ns.ledger then return end
        local open = ns.ledger:Open()
        empty:SetShown(#open == 0)
        for i, row in ipairs(p.rows) do
            local e = open[i]
            row.entry = e
            row:SetShown(e ~= nil)
            if e then
                row.text:SetText(ns.Ledger.Describe(e))
                row.pay:SetShown(e.dir == "owe")
            end
        end
        local lines = {}
        local done = ns.ledger:Settled()
        for i = 1, math.min(5, #done) do lines[i] = ns.Ledger.Describe(done[i]) end
        settled:SetText(#lines > 0 and table.concat(lines, "\n") or "Nothing settled yet.")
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
local DOUBLE_POPUP = "FOREVERGAMEHUB_DEATHROLL_DOUBLE"
UI.INVITE_POPUP, UI.DOUBLE_POPUP = INVITE_POPUP, DOUBLE_POPUP
local HONOUR = "Wagers are honour-based: this addon never moves gold."

local function registerInvitePopup()
    if type(StaticPopupDialogs) ~= "table" or StaticPopupDialogs[INVITE_POPUP] then return end
    StaticPopupDialogs[INVITE_POPUP] = {
        text = "%s challenges you to a Death Roll: 1-%s\n\n" .. HONOUR,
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

-- The winner's answer to a double-or-nothing offer. Letting it time out declines it (DeathRoll does that too).
local function registerDoublePopup()
    if type(StaticPopupDialogs) ~= "table" or StaticPopupDialogs[DOUBLE_POPUP] then return end
    StaticPopupDialogs[DOUBLE_POPUP] = {
        text = "%s offers double or nothing: 1-%s\n\nIf they win, nobody owes anything. " .. HONOUR,
        button1 = ACCEPT or "Accept",
        button2 = DECLINE or "Decline",
        OnAccept = function(_, data)
            local ok, err = ns.DeathRoll:AnswerDouble(data and data.id, true)
            if not ok and err then ns.Print(err) end
        end,
        OnCancel = function(_, data, reason)
            if reason == "clicked" or reason == "timeout" then
                ns.DeathRoll:AnswerDouble(data and data.id, false, reason == "timeout" and "timeout" or nil)
            end
        end,
        timeout = ns.DeathRoll.DOUBLE_TIMEOUT,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
end

local function hidePopup(which)
    if type(StaticPopup_Hide) == "function" then StaticPopup_Hide(which) end
end

ns.On("DEATHROLL", function(kind, s)
    local player = ns.PlayerName()
    if not s then
        -- a spectated game was dropped; just redraw
    elseif kind == "invited" and ns.Util.SameName(s.guest, player) and type(StaticPopup_Show) == "function" then
        registerInvitePopup()
        UI.inviteId = s.id
        StaticPopup_Show(INVITE_POPUP, ns.Util.ShortName(s.host), tostring(s.limit) .. ns.DeathRoll.StakeText(s), { id = s.id })
    elseif kind == "double_offered" and s.don and ns.Util.SameName(s.winner, player) and type(StaticPopup_Show) == "function" then
        registerDoublePopup()
        UI.doubleId = s.id
        StaticPopup_Show(DOUBLE_POPUP, ns.Util.ShortName(s.loser),
            string.format("%d for %s", s.limit, ns.Util.Gold(s.don.stake)), { id = s.id })
    elseif s.id == UI.inviteId and s.status ~= "invited" then
        UI.inviteId = nil
        hidePopup(INVITE_POPUP)
    elseif s.id == UI.doubleId and not (s.don and s.don.state == "offered") then
        UI.doubleId = nil
        hidePopup(DOUBLE_POPUP)
    end
    UI:Refresh()
end)
ns.On("WAGERS", function() UI:Refresh() end)
ns.On("SETTINGS_CHANGED", function() UI:Refresh() end)
