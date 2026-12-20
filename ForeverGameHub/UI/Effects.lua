local _, ns = ...
local Util, Settings, Style = ns.Util, ns.Settings, ns.Style

-- Banners, screen flashes and sounds. Every call respects the user's settings
-- (including "hide in combat") and silently does nothing if a client API is missing.
local Effects = {}
ns.Effects = Effects

-- SOUNDKIT keys tried in order; missing keys are skipped.
local SOUNDS = {
    invite = { "READY_CHECK", "IG_PLAYER_INVITE" },
    start = { "IG_QUEST_LOG_OPEN", "IG_MAINMENU_OPEN" },
    roll = { "U_CHAT_SCROLL_BUTTON", "IG_MAINMENU_OPTION_CHECKBOX_ON" },
    tension = { "RAID_WARNING", "ALARM_CLOCK_WARNING_3" },
    win = { "IG_QUEST_LIST_COMPLETE", "READY_CHECK" },
    lose = { "IG_QUEST_FAILED", "IG_QUEST_LOG_ABANDON_QUEST", "RAID_WARNING" },
    finale = { "RAID_WARNING", "READY_CHECK" },
    -- Blackjack
    card = { "U_CHAT_SCROLL_BUTTON", "IG_MAINMENU_OPTION_CHECKBOX_ON" },
    bust = { "IG_QUEST_FAILED", "IG_QUEST_LOG_ABANDON_QUEST" },
    natural = { "IG_QUEST_LIST_COMPLETE", "READY_CHECK" },
    reveal = { "IG_QUEST_LOG_OPEN", "IG_MAINMENU_OPEN" },
}

function Effects:Sound(key)
    if not Settings.PresentationAllowed("sounds") or type(PlaySound) ~= "function" or type(SOUNDKIT) ~= "table" then return end
    for _, soundName in ipairs(SOUNDS[key] or {}) do
        local id = SOUNDKIT[soundName]
        if id then
            PlaySound(id, "SFX")
            return
        end
    end
end

local function fadeGroup(frame, fadeIn, hold, fadeOut)
    local group = frame:CreateAnimationGroup()
    local a = group:CreateAnimation("Alpha")
    a:SetFromAlpha(0)
    a:SetToAlpha(1)
    a:SetDuration(fadeIn)
    a:SetOrder(1)
    local b = group:CreateAnimation("Alpha")
    b:SetFromAlpha(1)
    b:SetToAlpha(0)
    b:SetDuration(fadeOut)
    b:SetStartDelay(hold)
    b:SetOrder(2)
    group:SetScript("OnFinished", function() frame:Hide() end)
    return group
end

function Effects:GetBanner()
    if self.banner then return self.banner end
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetSize(640, 90)
    f:SetPoint("TOP", UIParent, "TOP", 0, -170)
    f:SetFrameStrata("HIGH")
    f:Hide()
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    f.title:SetPoint("TOP")
    f.sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    f.sub:SetPoint("TOP", f.title, "BOTTOM", 0, -6)
    -- Optional icon to the left of the title: a skull for the loser, a victory icon for the winner.
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetSize(48, 48)
    f.icon:SetPoint("RIGHT", f.title, "LEFT", -10, -8)
    f.icon:Hide()
    f.anim = fadeGroup(f, 0.2, 2.6, 0.7)
    self.banner = f
    return f
end

function Effects:Banner(title, sub, r, g, b, icon)
    if not Settings.PresentationAllowed("popups") or not CreateFrame then return end
    local f = self:GetBanner()
    f.title:SetText(title or "")
    f.title:SetTextColor(r or 1, g or 0.82, b or 0)
    f.sub:SetText(sub or "")
    f.iconPath = icon
    if icon then f.icon:SetTexture(icon) end
    f.icon:SetShown(icon ~= nil)
    f.anim:Stop()
    f:SetAlpha(1)
    f:Show()
    f.anim:Play()
end

function Effects:Flash(r, g, b)
    if not Settings.PresentationAllowed("effects") or not CreateFrame then return end
    local f = self.flash
    if not f then
        f = CreateFrame("Frame", nil, UIParent)
        f:SetAllPoints(UIParent)
        f:SetFrameStrata("BACKGROUND")
        f.tex = f:CreateTexture(nil, "BACKGROUND")
        f.tex:SetAllPoints()
        f.anim = fadeGroup(f, 0.12, 0.15, 0.6)
        f:Hide()
        self.flash = f
    end
    f.tex:SetColorTexture(r or 1, g or 0, b or 0, 0.22)
    f.anim:Stop()
    f:Show()
    f.anim:Play()
end

Effects.SKULL = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"
Effects.VICTORY = "Interface\\Icons\\INV_Misc_Dice_01"

-- Flash the screen and shake the game popup when a roll lands low. Returns true if it fired.
function Effects:LowRoll(r)
    if not r or not Style.IsLowRoll(r.value, r.max) then return false end
    self:Flash(1, 0.1, 0.1)
    if ns.Spectator then ns.Spectator:Shake() end
    return true
end

function Effects:Preview()
    self:Banner(ns.title, "Effects preview: banner, flash and sound")
    self:Flash(1, 0.8, 0.2)
    self:Sound("finale")
end

-- Hide any running effect immediately (e.g. when entering combat).
function Effects:StopAll()
    if self.banner then self.banner.anim:Stop(); self.banner:Hide() end
    if self.flash then self.flash.anim:Stop(); self.flash:Hide() end
end

-- The end-banner subtitle for a wagered game, or nil when nothing was at stake.
function Effects.WagerSub(s, player)
    local debtor, creditor, amount = ns.DeathRoll.WagerOutcome(s)
    if not amount then return nil end
    if amount == 0 then return "Double or nothing: the debt is cancelled" end
    local gold = Util.Gold(amount)
    if Util.SameName(creditor, player) then return string.format("%s owes you %s", Util.ShortName(debtor), gold) end
    if Util.SameName(debtor, player) then return string.format("You owe %s %s", Util.ShortName(creditor), gold) end
    return string.format("%s owes %s %s", Util.ShortName(debtor), Util.ShortName(creditor), gold)
end

local function onDeathRoll(kind, s)
    if not s then return end
    local player = ns.PlayerName()
    local mine = s:IsParticipant(player)
    if not mine and not Settings.Get("spectate") then return end
    local host, guest = Util.ShortName(s.host), Util.ShortName(s.guest)

    if kind == "invited" then
        if Util.SameName(s.guest, player) then
            Effects:Sound("invite")
            Effects:Banner("Death Roll challenge!", string.format("%s challenges you (1-%d%s)", host, s.limit, ns.DeathRoll.StakeText(s)))
        elseif not mine then
            Effects:Banner("Death Roll challenge", string.format("%s challenged %s (1-%d%s)", host, guest, s.limit, ns.DeathRoll.StakeText(s)))
        end
    elseif kind == "accepted" or kind == "started" then
        Effects:Sound("start")
        Effects:Banner("Death Roll!", string.format("%s vs %s from 1-%d%s", host, guest, s.limit, ns.DeathRoll.StakeText(s)))
    elseif kind == "rolled" then
        Effects:Sound("roll")
        Effects:LowRoll(s:LastRoll())
        if s:Tension() == "extreme" and not s.fxExtreme then
            s.fxExtreme = true
            Effects:Sound("tension")
            Effects:Banner("Danger zone!", string.format("Next roll: 1-%d", s.max), 1, 0.25, 0.2)
        end
    elseif kind == "finished" then
        local loser, winner = Util.ShortName(s.loser), Util.ShortName(s.winner)
        local wager = Effects.WagerSub(s, player)
        if ns.Spectator then ns.Spectator:Shake() end
        if Util.SameName(s.winner, player) then
            Effects:Sound("win")
            Effects:Flash(1, 0.82, 0)
            Effects:Banner("VICTORY!", wager or string.format("%s rolled a 1. You win the Death Roll!", loser), 1, 0.82, 0, Effects.VICTORY)
        elseif Util.SameName(s.loser, player) then
            Effects:Sound("lose")
            Effects:Flash(1, 0, 0)
            Effects:Banner("DEFEAT!", wager or string.format("You rolled a 1. %s wins the Death Roll", winner), 1, 0.2, 0.2, Effects.SKULL)
        else
            Effects:Sound("finale")
            Effects:Flash(1, 0.5, 0)
            Effects:Banner(string.format("%s wins / %s loses", winner, loser), wager or "Death Roll: a 1 was rolled", 1, 0.82, 0, Effects.SKULL)
        end
    elseif kind == "double_offered" and s.don then
        local loser, winner = Util.ShortName(s.loser), Util.ShortName(s.winner)
        local stake = Util.Gold(s.don.stake)
        if Util.SameName(s.winner, player) then
            Effects:Sound("invite")
            Effects:Banner("Double or nothing?", string.format("%s wants a rematch from 1-%d for %s", loser, s.limit, stake))
        elseif not mine then
            Effects:Banner("Double or nothing!", string.format("%s offers %s 1-%d for %s", loser, winner, s.limit, stake))
        end
    elseif kind == "double_accepted" then
        Effects:Sound("tension")
        Effects:Banner("Double or nothing accepted!", string.format("%s vs %s from 1-%d for %s", Util.ShortName(s.winner),
            Util.ShortName(s.loser), s.limit, Util.Gold(s.don and s.don.stake or s.wager * 2)), 1, 0.82, 0)
    end
end

ns.On("DEATHROLL", onDeathRoll)
ns.On("COMBAT", function(inCombat)
    if inCombat and Settings.Get("hideInCombat") then Effects:StopAll() end
end)
