local ADDON_NAME, ns = ...

local TICK_INTERVAL = 0.5

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("CHAT_MSG_SYSTEM")
frame:RegisterEvent("PLAYER_REGEN_DISABLED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
-- Fires on logout and /reload, before SavedVariables are written. PLAYER_LEAVING_WORLD isn't used: it also fires on
-- every loading screen, which would settle wagers while a double or nothing could still be offered.
frame:RegisterEvent("PLAYER_LOGOUT")

local function onLogin()
    local compat = ns.Compat:Check()
    ns.Comm:Init()
    ns.rollParser = ns.RollParser.New(_G.RANDOM_ROLL_RESULT)
    if C_Timer and C_Timer.NewTicker then
        C_Timer.NewTicker(TICK_INTERVAL, function() ns.Hub:Tick(ns.Now()) end)
    end
    if ns.MinimapButton then ns.MinimapButton:Init() end
    for _, w in ipairs(compat.warnings) do ns.Print("|cffff6060" .. w .. "|r") end
    if not ns.db.welcomed then
        ns.db.welcomed = true
        ns.Print("Loaded. Type /fgh to open the hub or /fgh help for commands.")
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... == ADDON_NAME then
            ForeverGameHubDB, ForeverGameHubCharDB = ns.InitDB(ForeverGameHubDB, ForeverGameHubCharDB)
        end
    elseif event == "PLAYER_LOGIN" then
        onLogin()
    elseif event == "CHAT_MSG_ADDON" then
        ns.Comm:OnAddonMessage(...)
    elseif event == "CHAT_MSG_SYSTEM" then
        ns.Hub:HandleSystemMessage((...))
    elseif event == "PLAYER_REGEN_DISABLED" then
        ns.Fire("COMBAT", true)
    elseif event == "PLAYER_REGEN_ENABLED" then
        ns.Fire("COMBAT", false)
    elseif event == "GROUP_ROSTER_UPDATE" then
        ns.Fire("GROUP_CHANGED")
    elseif event == "PLAYER_LOGOUT" then
        ns.Hub:Shutdown(ns.Now())
    end
end)
