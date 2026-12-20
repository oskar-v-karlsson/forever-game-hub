local _, ns = ...
local BJ = ns.Blackjack

local function report(ok, err)
    if not ok and err then ns.Print(err) end
end

-- Hub pane: open/close the group's table, set the stake (host), join or watch, and reopen the table popup.
function BJ:CreatePanel(parent)
    local UI = ns.UI
    local p = CreateFrame("Frame", nil, parent)

    local header = UI.MakeText(p, "GameFontNormalLarge")
    header:SetPoint("TOPLEFT")
    header:SetText(self.name)
    local desc = UI.MakeText(p, "GameFontHighlightSmall", 320)
    desc:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
    desc:SetText(self.description .. " Dealer stands on soft 17; a natural beats any other 21.")

    local open = UI.MakeButton(p, "Open table", 100)
    open:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -12)
    local closeTable = UI.MakeButton(p, "Close table", 100)
    closeTable:SetPoint("LEFT", open, "RIGHT", 6, 0)
    local show = UI.MakeButton(p, "Show table", 100)
    show:SetPoint("LEFT", closeTable, "RIGHT", 6, 0)

    local stakeLabel = UI.MakeText(p, "GameFontNormal")
    stakeLabel:SetPoint("TOPLEFT", open, "BOTTOMLEFT", 0, -14)
    stakeLabel:SetText("Stake (g)")
    local stake = UI.MakeEditBox(p, 70)
    stake:SetPoint("LEFT", stakeLabel, "LEFT", 80, 0)
    stake:SetNumeric(true)
    stake:SetMaxLetters(7)
    local setStake = UI.MakeButton(p, "Set for next round", 140)
    setStake:SetPoint("LEFT", stake, "RIGHT", 8, 0)

    local join = UI.MakeButton(p, "Join", 80)
    join:SetPoint("TOPLEFT", stakeLabel, "BOTTOMLEFT", 0, -14)
    local leave = UI.MakeButton(p, "Leave", 80)
    leave:SetPoint("LEFT", join, "RIGHT", 6, 0)

    local status = UI.MakeText(p, "GameFontHighlight", 320)
    status:SetPoint("TOPLEFT", join, "BOTTOMLEFT", 0, -14)

    local footer = UI.MakeText(p, "GameFontDisableSmall", 320)
    footer:SetPoint("BOTTOMLEFT")
    footer:SetText("Host-dealt: the host's addon shuffles, deals and reveals the deck after each round so it can be checked. "
        .. "Gold is off by default and honour-based (friends and guild only): the addon never moves gold.")
    p.openButton, p.closeButton, p.showButton, p.stakeBox, p.stakeButton = open, closeTable, show, stake, setStake
    p.joinButton, p.leaveButton = join, leave

    open:SetScript("OnClick", function()
        report(BJ:OpenTable())
        if ns.BlackjackUI then ns.BlackjackUI:ShowPopup() end
    end)
    closeTable:SetScript("OnClick", function() report(BJ:CloseTable()) end)
    show:SetScript("OnClick", function()
        if not (ns.BlackjackUI and ns.BlackjackUI:ShowPopup()) then ns.Print("There's no Blackjack table to show.") end
    end)
    setStake:SetScript("OnClick", function() report(BJ:SetStake(stake:GetText())) end)
    join:SetScript("OnClick", function() report(BJ:Join()) end)
    leave:SetScript("OnClick", function() report(BJ:Leave()) end)

    function p:Refresh()
        local t = BJ.table
        local host = t and t.isHost
        status:SetText(BJ.DescribeTable(t, ns.PlayerName()))
        open:SetEnabled(t == nil)
        closeTable:SetEnabled(host and true or false)
        show:SetEnabled(t ~= nil)
        setStake:SetEnabled(host and not t.round or false)
        stake:SetEnabled(host and true or false)
        local seated = BJ:MySeat() ~= nil
        join:SetEnabled(t ~= nil and not seated and not t.round)
        leave:SetEnabled(seated)
    end
    return p
end

ns.On("BLACKJACK", function() if ns.UI then ns.UI:Refresh() end end)
