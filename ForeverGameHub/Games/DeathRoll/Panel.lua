local _, ns = ...
local DR = ns.DeathRoll

local HISTORY_LINES = 8

local function report(ok, err)
    if not ok and err then ns.Print(err) end
end

function DR:CreatePanel(parent)
    local UI = ns.UI
    local p = CreateFrame("Frame", nil, parent)

    local header = UI.MakeText(p, "GameFontNormalLarge")
    header:SetPoint("TOPLEFT")
    header:SetText(self.name)
    local desc = UI.MakeText(p, "GameFontHighlightSmall", 320)
    desc:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
    desc:SetText(self.description)

    local oppLabel = UI.MakeText(p, "GameFontNormal")
    oppLabel:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -14)
    oppLabel:SetText("Opponent")
    local opp = UI.MakeEditBox(p, 130)
    opp:SetPoint("LEFT", oppLabel, "LEFT", 80, 0)
    local useTarget = UI.MakeButton(p, "Target", 64, 20)
    useTarget:SetPoint("LEFT", opp, "RIGHT", 6, 0)

    local limLabel = UI.MakeText(p, "GameFontNormal")
    limLabel:SetPoint("TOPLEFT", oppLabel, "BOTTOMLEFT", 0, -14)
    limLabel:SetText("Start at")
    local lim = UI.MakeEditBox(p, 80)
    lim:SetPoint("LEFT", limLabel, "LEFT", 80, 0)
    lim:SetNumeric(true)
    lim:SetMaxLetters(7)
    lim:SetText(tostring(ns.Settings.Get("defaultLimit")))
    local wagerLabel = UI.MakeText(p, "GameFontNormal")
    wagerLabel:SetPoint("LEFT", lim, "RIGHT", 14, 0)
    wagerLabel:SetText("Wager (g)")
    local wager = UI.MakeEditBox(p, 64)
    wager:SetPoint("LEFT", wagerLabel, "RIGHT", 8, 0)
    wager:SetNumeric(true)
    wager:SetMaxLetters(7)
    p.wagerBox = wager

    local challenge = UI.MakeButton(p, "Challenge", 100)
    challenge:SetPoint("TOPLEFT", limLabel, "BOTTOMLEFT", 0, -12)
    local manual = UI.MakeButton(p, "Manual game", 110)
    manual:SetPoint("LEFT", challenge, "RIGHT", 6, 0)
    manual:SetScript("OnEnter", function(btn)
        if not GameTooltip then return end
        GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        GameTooltip:SetText("Manual game")
        GameTooltip:AddLine("Track a Death Roll against someone without this addon. They roll with /roll.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    manual:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

    local status = UI.MakeText(p, "GameFontHighlight", 320)
    status:SetPoint("TOPLEFT", challenge, "BOTTOMLEFT", 0, -14)
    local history = UI.MakeText(p, "GameFontHighlightSmall", 320)
    history:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -8)

    local footer = UI.MakeText(p, "GameFontDisableSmall", 320)
    footer:SetPoint("BOTTOMLEFT")
    footer:SetText("Roll from the game popup; results come from Blizzard's /roll. Wagers are honour-based: no gold is moved, settle by trade or mail.")
    local cancel = UI.MakeButton(p, "Cancel", 80)
    cancel:SetPoint("BOTTOMLEFT", footer, "TOPLEFT", 0, 8)
    local rematch = UI.MakeButton(p, "Rematch", 90)
    rematch:SetPoint("LEFT", cancel, "RIGHT", 6, 0)
    local popup = UI.MakeButton(p, "Show game popup", 130)
    popup:SetPoint("LEFT", rematch, "RIGHT", 6, 0)
    popup:SetScript("OnClick", function()
        if not (ns.Spectator and ns.Spectator:ShowPopup()) then ns.Print("The game popup can't be shown right now.") end
    end)
    p.popupButton = popup
    p.challengeButton, p.opponentBox, p.limitBox = challenge, opp, lim

    useTarget:SetScript("OnClick", function()
        local target = ns.TargetName()
        if target then opp:SetText(target) else ns.Print("Target a player first.") end
    end)
    challenge:SetScript("OnClick", function() report(DR:Challenge(opp:GetText(), lim:GetText(), false, wager:GetText())) end)
    manual:SetScript("OnClick", function() report(DR:Challenge(opp:GetText(), lim:GetText(), true, wager:GetText())) end)
    cancel:SetScript("OnClick", function() report(DR:Cancel()) end)
    rematch:SetScript("OnClick", function() report(DR:Rematch()) end)

    function p:Refresh()
        local player = ns.PlayerName()
        local s = DR:FocusSession() or DR:LastOwnSession()
        status:SetText(DR.DescribeStatus(s, player))
        local lines = {}
        if s then
            for i = math.max(1, #s.rolls - HISTORY_LINES + 1), #s.rolls do
                lines[#lines + 1] = DR.DescribeRoll(s.rolls[i])
            end
        end
        history:SetText(table.concat(lines, "\n"))

        local mine = DR:MyGame()
        cancel:SetEnabled(mine ~= nil)
        challenge:SetEnabled(mine == nil)
        manual:SetEnabled(mine == nil)
        rematch:SetEnabled(mine == nil and DR:LastOwnSession() ~= nil)
        popup:SetShown(mine ~= nil)
    end
    return p
end
