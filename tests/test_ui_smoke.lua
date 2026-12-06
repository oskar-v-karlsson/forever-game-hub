-- Smoke test: loads every file in TOC order against a minimal mock of the WoW frame API,
-- then drives a game through real events. Catches nil-call and wiring mistakes in UI code;
-- it is not a substitute for testing in the actual client.
local H = ...

local function readToc()
    local files = {}
    for line in io.lines(H.ROOT .. "ForeverGameHub.toc") do
        if line:match("%.lua%s*$") then files[#files + 1] = (line:gsub("\\", "/"):gsub("%s+$", "")) end
    end
    return files
end

local frames = {}
local function newWidget(name)
    local w = { _name = name, _shown = true, _scripts = {}, _events = {}, _text = nil }
    frames[#frames + 1] = w
    return setmetatable(w, {
        __index = function(_, key)
            if key == "TitleText" then return nil end -- template child regions may not exist
            return function() end -- any other widget method is a harmless no-op
        end,
    })
end

local methods = {
    CreateFontString = function() return newWidget() end,
    CreateTexture = function() return newWidget() end,
    CreateAnimationGroup = function() return newWidget() end,
    CreateAnimation = function() return newWidget() end,
    SetText = function(self, t) self._text = t end,
    GetText = function(self) return self._text end,
    GetName = function(self) return self._name end,
    Show = function(self) self._shown = true end,
    Hide = function(self) self._shown = false end,
    IsShown = function(self) return self._shown end,
    SetShown = function(self, v) self._shown = v and true or false end,
    SetScript = function(self, k, fn) self._scripts[k] = fn end,
    RegisterEvent = function(self, e) self._events[e] = true end,
    SetEnabled = function(self, v) self._enabled = v end,
    GetPoint = function() return "CENTER", nil, "CENTER", 0, 0 end,
    IsPlaying = function() return false end,
    GetChecked = function(self) return self._checked end,
    SetChecked = function(self, v) self._checked = v end,
}
local realNew = newWidget
newWidget = function(name)
    local w = realNew(name)
    for k, fn in pairs(methods) do rawset(w, k, fn) end
    return w
end

H.test("full addon loads and runs a game through real events with UI enabled", function()
    local popups, sounds, printed, compartment = {}, {}, {}, {}
    local inCombat = false
    local globals = {
        CreateFrame = function(_, name) local w = newWidget(name); w._shown = true; return w end,
        UIParent = newWidget("UIParent"),
        UISpecialFrames = {},
        StaticPopupDialogs = {},
        StaticPopup_Show = function(which, a, b, data) popups[#popups + 1] = { which = which, a = a, b = b, data = data } end,
        StaticPopup_Hide = function() popups.hidden = true end,
        SOUNDKIT = { READY_CHECK = 8960, IG_QUEST_LOG_OPEN = 844, RAID_WARNING = 8959, IG_QUEST_LIST_COMPLETE = 878 },
        PlaySound = function(id) sounds[#sounds + 1] = id end,
        GameTooltip = newWidget("GameTooltip"),
        Minimap = newWidget("Minimap"),
        GetCursorPosition = function() return 0, 0 end,
        AddonCompartmentFrame = { RegisterAddon = function(_, data) compartment[#compartment + 1] = data end },
        SlashCmdList = {},
        C_Timer = { After = function() end, NewTicker = function() return {} end },
        GetTime = function() return 500 end,
        InCombatLockdown = function() return inCombat end,
        UnitName = function() return "Bob" end,
        GetNormalizedRealmName = function() return "Realm" end,
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) printed[#printed + 1] = m end },
        C_ChatInfo = {
            RegisterAddonMessagePrefix = function() return 0 end,
            SendAddonMessage = function() return 0 end,
        },
    }
    local saved = {}
    for k, v in pairs(globals) do saved[k] = _G[k]; _G[k] = v end
    local ok, err = pcall(function()
        local ns = {}
        for _, file in ipairs(readToc()) do
            assert(loadfile(H.ROOT .. file))("ForeverGameHub", ns)
        end
        local eventFrame
        for _, f in ipairs(frames) do
            if f._events.ADDON_LOADED then eventFrame = f end
        end
        H.ok(eventFrame, "Init registers events")
        local fire = function(...) eventFrame._scripts.OnEvent(eventFrame, ...) end
        fire("ADDON_LOADED", "ForeverGameHub")
        H.ok(type(ForeverGameHubDB) == "table", "saved variables initialized")
        H.ok(type(ForeverGameHubCharDB) == "table" and ForeverGameHubCharDB.stats, "stats live in per-character saved variables")
        H.eq(ForeverGameHubDB.stats, nil)
        fire("PLAYER_LOGIN")
        H.ok(ns.Comm.available)
        H.ok(H.contains(printed, "not WoW Forever"), "compat warning shown without GetBuildInfo")

        -- Minimap button and compartment entry; the button opens and closes the real hub window.
        local mb = ns.MinimapButton.button
        H.ok(mb and mb:IsShown(), "minimap button shown after login")
        H.eq(#compartment, 1, "registered in the addon compartment")
        mb._scripts.OnEnter(mb)
        mb._scripts.OnClick(mb, "LeftButton")
        H.ok(ns.UI.frame:IsShown(), "minimap click opens the hub")
        compartment[1].func()
        H.ok(not ns.UI.frame:IsShown(), "compartment click closes the hub")
        mb._scripts.OnDragStart(mb)
        mb._scripts.OnDragStop(mb)

        -- Open the hub and visit every pane.
        SlashCmdList.FOREVERGAMEHUB("")
        H.ok(ns.UI.frame:IsShown())
        ns.UI:ShowPane("stats")
        ns.UI:ShowPane("settings")
        ns.UI:ShowPane("DR")

        -- Alice challenges Bob over the party channel.
        local P = ns.Protocol
        fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("DR", "INV", "g1", "Alice-Realm", "Bob-Realm", 20, "i"), "PARTY", "Alice")
        H.eq(popups[1].which, "FOREVERGAMEHUB_DEATHROLL_INVITE")
        H.eq(popups[1].a, "Alice")
        H.ok(#sounds >= 1, "invite sound played")
        StaticPopupDialogs.FOREVERGAMEHUB_DEATHROLL_INVITE.OnAccept(nil, popups[1].data)
        local s = ns.DeathRoll.sessions.g1
        H.eq(s.status, "accepting", "waits for Alice to confirm")
        H.ok(popups.hidden, "invite popup closed after accepting")
        fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("DR", "STA", "g1"), "PARTY", "Alice")
        H.eq(s.status, "active")
        H.ok(ns.Spectator.frame and ns.Spectator.frame:IsShown(), "tracker shown")

        fire("CHAT_MSG_SYSTEM", "Alice rolls 5 (1-20)")
        H.eq(s.max, 5)
        H.eq(s:Tension(), "extreme")
        inCombat = true
        fire("PLAYER_REGEN_DISABLED")
        H.ok(not ns.Spectator.frame:IsShown(), "tracker hidden in combat")
        inCombat = false
        fire("PLAYER_REGEN_ENABLED")
        H.ok(ns.Spectator.frame:IsShown())
        fire("CHAT_MSG_SYSTEM", "Bob rolls 1 (1-5)")
        H.eq(s.status, "finished")
        H.eq(ns.stats.db.losses, 1)
        ns.UI:ShowPane("stats")

        mb._scripts.OnEnter(mb)
        SlashCmdList.FOREVERGAMEHUB("minimap off")
        H.ok(not mb:IsShown(), "minimap button hidden")
        SlashCmdList.FOREVERGAMEHUB("set spectate off")
        H.ok(not ns.Spectator.frame:IsShown())
    end)
    for k in pairs(globals) do _G[k] = saved[k] end
    ForeverGameHubDB, ForeverGameHubCharDB, SLASH_FOREVERGAMEHUB1, SLASH_FOREVERGAMEHUB2 = nil, nil, nil
    if not ok then error(err, 0) end
end)
