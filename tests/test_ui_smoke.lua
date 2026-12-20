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
    CreateFontString = function(self) local w = newWidget(); w._parent = self; w._type = "FontString"; return w end,
    CreateTexture = function(self) local w = newWidget(); w._parent = self; w._type = "Texture"; return w end,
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
    SetAlpha = function(self, v) self._alpha = v end,
    SetHeight = function(self, v) self._height = v end,
    SetTexture = function(self, v) self._texture = v end,
    SetMaxLines = function(self, v) self._maxLines = v end,
    SetWordWrap = function(self, v) self._wordWrap = v end,
    GetPoint = function() return "CENTER", nil, "CENTER", 0, 0 end,
    SetPoint = function(self, point, rel, relPoint, x, y)
        if type(rawget(self, "_points")) ~= "table" then rawset(self, "_points", {}) end
        self._points[point] = { rel = rel, relPoint = relPoint, x = x or 0, y = y or 0 }
    end,
    ClearAllPoints = function(self) self._points = {} end,
    SetWidth = function(self, v) self._width = v end,
    SetSize = function(self, w, h) self._width, self._height = w, h end,
    Play = function(self) self._playing = true end,
    Stop = function(self) self._playing = false end,
    IsPlaying = function(self) return self._playing or false end,
    GetChecked = function(self) return self._checked end,
    SetChecked = function(self, v) self._checked = v end,
}
local realNew = newWidget
newWidget = function(name)
    local w = realNew(name)
    for k, fn in pairs(methods) do rawset(w, k, fn) end
    return w
end

-- Shown and every ancestor shown.
local function visible(w)
    while w do
        if not w._shown then return false end
        w = rawget(w, "_parent")
    end
    return true
end

local function inside(w, ancestor)
    while w do
        if w == ancestor then return true end
        w = rawget(w, "_parent")
    end
    return false
end

-- A glow must extend the same distance past every edge of `target`, and its strips must hug the target.
local function assertSymmetricGlow(glow, target, outset, label)
    local p = glow._points
    H.ok(p and p.TOPLEFT and p.BOTTOMRIGHT, label .. ": glow anchored")
    for _, c in ipairs({ { "TOPLEFT", -1, 1 }, { "BOTTOMRIGHT", 1, -1 } }) do
        local a = p[c[1]]
        H.eq(a.rel, target, label .. ": anchored to the button itself")
        H.eq(a.relPoint, c[1], label)
        H.eq(a.x, c[2] * outset, label .. " " .. c[1] .. " x")
        H.eq(a.y, c[3] * outset, label .. " " .. c[1] .. " y")
    end
    H.eq(glow.outset, outset, label)
    local st = glow.strips
    H.eq(st.top._height, outset, label)
    H.eq(st.bottom._height, outset, label)
    H.eq(st.left._width, outset, label)
    H.eq(st.right._width, outset, label)
    for _, k in ipairs({ "top", "bottom", "left", "right", "topleft", "topright", "bottomleft", "bottomright" }) do
        for _, a in pairs(st[k]._points) do H.eq(a.rel, target, label .. ": " .. k .. " strip anchored to the button") end
    end
    for _, k in ipairs({ "topleft", "topright", "bottomleft", "bottomright" }) do
        H.eq(st[k]._width, outset, label)
        H.eq(st[k]._height, outset, label)
    end
end

-- Loads the full TOC against the mocked API with `overrides` on top of the default globals, then runs fn.
local function withAddon(overrides, fn)
    local env = { popups = {}, sounds = {}, printed = {}, compartment = {}, rolls = {}, portraits = {}, inCombat = false, now = 500 }
    local globals = {
        CreateFrame = function(kind, name, parent)
            local w = newWidget(name)
            w._shown, w._type, w._parent = true, kind, parent
            return w
        end,
        UIParent = newWidget("UIParent"),
        UISpecialFrames = {},
        StaticPopupDialogs = {},
        StaticPopup_Show = function(which, a, b, data) env.popups[#env.popups + 1] = { which = which, a = a, b = b, data = data } end,
        StaticPopup_Hide = function() env.popups.hidden = true end,
        SOUNDKIT = { READY_CHECK = 8960, IG_QUEST_LOG_OPEN = 844, RAID_WARNING = 8959, IG_QUEST_LIST_COMPLETE = 878 },
        PlaySound = function(id) env.sounds[#env.sounds + 1] = id end,
        GameTooltip = newWidget("GameTooltip"),
        Minimap = newWidget("Minimap"),
        GetCursorPosition = function() return 0, 0 end,
        AddonCompartmentFrame = { RegisterAddon = function(_, data) env.compartment[#env.compartment + 1] = data end },
        SlashCmdList = {},
        C_Timer = { After = function() end, NewTicker = function() return {} end },
        GetTime = function() return env.now end,
        InCombatLockdown = function() return env.inCombat end,
        UnitName = function() return "Bob" end,
        GetNormalizedRealmName = function() return "Realm" end,
        RandomRoll = function(lo, hi) env.rolls[#env.rolls + 1] = { lo, hi } end,
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) env.printed[#env.printed + 1] = m end },
        C_ChatInfo = {
            RegisterAddonMessagePrefix = function() return 0 end,
            SendAddonMessage = function() return 0 end,
        },
    }
    for k, v in pairs(overrides or {}) do globals[k] = v end
    local saved = {}
    for k, v in pairs(globals) do saved[k] = _G[k]; _G[k] = v end
    env.firstFrame = #frames + 1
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
        fn(ns, fire, env)
    end)
    for k in pairs(globals) do _G[k] = saved[k] end
    ForeverGameHubDB, ForeverGameHubCharDB, SLASH_FOREVERGAMEHUB1, SLASH_FOREVERGAMEHUB2 = nil, nil, nil
    if not ok then error(err, 0) end
end

H.test("full addon loads and runs a game through real events with UI enabled", function()
    withAddon(nil, function(ns, fire, env)
        local popups, sounds, printed, compartment = env.popups, env.sounds, env.printed, env.compartment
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
        env.inCombat = true
        fire("PLAYER_REGEN_DISABLED")
        H.ok(not ns.Spectator.frame:IsShown(), "tracker hidden in combat")
        env.inCombat = false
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
        H.ok(ns.Spectator.frame:IsShown(), "spectate only covers watched games, not your own")
    end)
end)

-- Forever client: UnitName returns (first name, surname) and there is no realm.
local function foreverGlobals()
    local units = {
        player = { "Cyrian", "Hollowlight" },
        party1 = { "Percy", "Fawcett" },
        party2 = { "Agatha", "Christiansen" },
    }
    local portraits = {}
    return {
        UnitName = function(u) local n = units[u]; if n then return n[1], n[2] end end,
        GetUnitName = function(u) local n = units[u]; if n then return n[1] .. " " .. n[2] end end,
        GetNormalizedRealmName = function() return "" end,
        UnitExists = function(u) return units[u] ~= nil end,
        UnitIsPlayer = function(u) return units[u] ~= nil end,
        IsInGroup = function() return true end,
        IsInRaid = function() return false end,
        GetNumSubgroupMembers = function() return 2 end,
        SetPortraitTexture = function(tex, unit) portraits[#portraits + 1] = unit; tex._portrait = unit end,
    }, portraits
end

H.test("duel card: spectator, host, guest, collapsed and end states with long two-word names", function()
    local globals, portraits = foreverGlobals()
    withAddon(globals, function(ns, fire, env)
        fire("ADDON_LOADED", "ForeverGameHub")
        fire("PLAYER_LOGIN")
        local P, Sp, Effects, Settings = ns.Protocol, ns.Spectator, ns.Effects, ns.Settings
        H.eq(ns.PlayerName(), "Cyrian Hollowlight")
        local function msg(sender, ...) fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("DR", ...), "PARTY", sender) end
        local function roll(name, value, max) fire("CHAT_MSG_SYSTEM", string.format("%s rolls %d (1-%d)", name, value, max)) end
        local function settle(f) if f._scripts.OnUpdate then f._scripts.OnUpdate(f, 5) end end

        -- Spectating Percy Fawcett vs Agatha Christiansen from 999999.
        msg("Percy", "INV", "g1", "Percy Fawcett", "Agatha Christiansen", 999999, "i")
        msg("Agatha", "ACC", "g1")
        msg("Percy", "STA", "g1")
        local s = ns.DeathRoll.sessions.g1
        H.eq(s.status, "active")
        local f = Sp.frame
        H.ok(visible(f), "duel card shown to spectators")
        H.ok(not visible(f.rollButton), "spectators get no roll button")
        H.eq(f._height, Sp.HEIGHT_SPECTATOR)
        H.eq(f.left.name:GetText(), "Percy Fawcett")
        H.eq(f.right.name:GetText(), "Agatha Christiansen")
        for _, fs in ipairs({ f.left.name, f.right.name, f.max, f.turn }) do
            H.eq(fs._wordWrap, false, "single-line text never wraps into the next row")
            H.eq(fs._maxLines, 1)
        end
        H.eq(f.history._maxLines, 2)
        H.eq(f.max:GetText(), "999999")
        H.ok(f.left.glow._shown and not f.right.glow._shown, "Percy's turn is highlighted")
        H.eq(f.left.portrait._portrait, "party1")
        H.eq(f.right.portrait._portrait, "party2")

        local names, max = { "Percy Fawcett", "Agatha Christiansen" }, 999999
        local values = { 876543, 765432, 654321, 543210, 432109, 321098, 210987, 109876, 98765, 8765, 765 }
        for i, v in ipairs(values) do
            roll(names[(i - 1) % 2 + 1], v, max)
            max = v
        end
        settle(f)
        H.eq(s.max, 765)
        H.eq(f.max:GetText(), "765", "count-down lands on the rolled value")
        local chain = f.history:GetText()
        H.ok(chain:find("999999", 1, true) and chain:find("...", 1, true) and chain:find("765", 1, true), chain)
        H.ok(f.right.glow._shown and not f.left.glow._shown, "Agatha's turn is highlighted")
        H.ok(not (Effects.flash and visible(Effects.flash)), "no low-roll flash yet")

        roll("Agatha Christiansen", 5, 765)
        H.ok(Effects.flash and Effects.flash._shown, "low roll flashes the screen")
        H.ok(Sp.shake, "low roll shakes the card")
        H.ok(f._scripts.OnUpdate, "animation running")
        settle(f)
        H.eq(Sp.shake, nil)
        H.eq(f._scripts.OnUpdate, nil, "OnUpdate removed when idle")

        roll("Percy Fawcett", 1, 5)
        H.eq(s.status, "finished")
        settle(f)
        H.eq(f.max:GetText(), "1")
        H.ok(f.turn:GetText():find("Agatha Christiansen wins", 1, true) and f.turn:GetText():find("Percy Fawcett loses", 1, true))
        H.ok(f.left.skull._shown and not f.right.skull._shown, "skull on the loser")
        H.eq(Effects.banner.title:GetText(), "Agatha Christiansen wins / Percy Fawcett loses")
        H.eq(Effects.banner.iconPath, Effects.SKULL)

        -- Collapse to the slim tracker and back; the state is saved in settings.
        f.collapseButton._scripts.OnClick(f.collapseButton)
        H.eq(Settings.Get("compactSpectator"), true)
        H.ok(visible(f.slim) and not visible(f.full), "slim tracker shown")
        H.eq(f._height, Sp.HEIGHT_COLLAPSED)
        H.ok(f.slimText:GetText():find("Percy Fawcett v Agatha Christiansen", 1, true))
        H.eq(f.slimText._wordWrap, false)
        f.collapseButton._scripts.OnClick(f.collapseButton)
        H.ok(visible(f.full) and not visible(f.slim))

        -- Host view: Cyrian Hollowlight challenges Percy Fawcett from 123456.
        env.now = 510
        H.ok(ns.DeathRoll:Challenge("Percy Fawcett", 123456))
        local host = ns.DeathRoll:MyGame()
        msg("Percy", "ACC", host.id)
        H.eq(host.status, "active")
        H.eq(f._height, Sp.HEIGHT)
        local b = f.rollButton
        H.ok(visible(b) and b._enabled, "roll button enabled on your turn")
        H.eq(b:GetText(), "ROLL 1-123456")
        H.ok(b.glow._shown and b.pulse._playing, "glowing and pulsing")
        assertSymmetricGlow(b.glow, b, Sp.ROLL_GLOW, "roll button")
        assertSymmetricGlow(f.left.glow, f.left, Sp.TURN_GLOW, "turn glow")
        assertSymmetricGlow(f.right.glow, f.right, Sp.TURN_GLOW, "turn glow")
        b._scripts.OnClick(b)
        H.eq(env.rolls[1][1], 1)
        H.eq(env.rolls[1][2], 123456)
        roll("Cyrian Hollowlight", 4000, 123456)
        H.ok(Sp.countdown and Sp.countdown.from == 123456 and Sp.countdown.to == 4000, "counts down from the old max")
        f._scripts.OnUpdate(f, 0.05)
        H.ok(Sp.countdown and f.max:GetText() ~= "4000", "still counting halfway")
        f._scripts.OnUpdate(f, 0.05)
        H.eq(Sp.countdown, nil, "the count-down finishes within 0.1s")
        H.eq(f.max:GetText(), "4000", "and lands exactly on the roll")
        H.ok(Sp.shake, "4000 of 123456 is a low roll")
        H.ok(visible(b) and not b._enabled and b._alpha == 0.5, "dimmed on the opponent's turn")
        H.ok(not b.glow._shown and not b.pulse._playing)
        settle(f)
        H.eq(f.max:GetText(), "4000")

        SlashCmdList.FOREVERGAMEHUB("set compactSpectator on")
        H.ok(visible(f.slim) and visible(b) and not b._enabled, "collapsed tracker keeps a small roll button")
        H.eq(b:GetText(), "Roll")
        assertSymmetricGlow(b.glow, b, Sp.ROLL_GLOW_SMALL, "small roll button")
        SlashCmdList.FOREVERGAMEHUB("set compactSpectator off")
        assertSymmetricGlow(b.glow, b, Sp.ROLL_GLOW, "roll button after expanding")

        -- The roll button lives only in the popup: the hub window has none.
        SlashCmdList.FOREVERGAMEHUB("")
        ns.UI:ShowPane("DR")
        for i = env.firstFrame, #frames do
            local w = frames[i]
            if w._type == "Button" and type(w._text) == "string" and w._text:upper():find("^ROLL") then
                H.ok(inside(w, f), "roll button outside the popup: " .. w._text)
            end
        end

        roll("Percy Fawcett", 1, 4000)
        H.eq(host.status, "finished")
        H.eq(Effects.banner.title:GetText(), "VICTORY!")
        H.eq(Effects.banner.iconPath, Effects.VICTORY)
        H.ok(not visible(b), "no roll button after the game")
        H.ok(f.right.skull._shown and not f.left.skull._shown)

        -- Guest view: Percy challenges Cyrian; it's Percy's turn first.
        env.now = 520
        msg("Percy", "INV", "g3", "Percy Fawcett", "Cyrian Hollowlight", 100, "i")
        StaticPopupDialogs.FOREVERGAMEHUB_DEATHROLL_INVITE.OnAccept(nil, env.popups[#env.popups].data)
        msg("Percy", "STA", "g3")
        H.eq(ns.DeathRoll.sessions.g3.status, "active")
        H.ok(visible(b) and not b._enabled, "guest waits for the host's roll")
        H.ok(f.left.glow._shown and not f.right.glow._shown)
        roll("Percy Fawcett", 60, 100)
        H.ok(b._enabled and b:GetText() == "ROLL 1-60", "guest's turn")
        H.ok(H.contains(portraits, "player"), "own portrait drawn")
    end)
end)

H.test("own game popup ignores the spectate setting and can be reopened after closing", function()
    withAddon(foreverGlobals(), function(ns, fire, env)
        fire("ADDON_LOADED", "ForeverGameHub")
        fire("PLAYER_LOGIN")
        local P, Sp, Effects = ns.Protocol, ns.Spectator, ns.Effects
        local function msg(sender, ...) fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("DR", ...), "PARTY", sender) end
        local function roll(name, value, max) fire("CHAT_MSG_SYSTEM", string.format("%s rolls %d (1-%d)", name, value, max)) end
        local slash = SlashCmdList.FOREVERGAMEHUB

        slash("set spectate off")
        msg("Percy", "INV", "w1", "Percy Fawcett", "Agatha Christiansen", 100, "i")
        msg("Agatha", "ACC", "w1")
        msg("Percy", "STA", "w1")
        H.eq(ns.DeathRoll.sessions.w1.status, "active")
        H.ok(not (Sp.frame and visible(Sp.frame)), "watched games stay hidden with spectate off")
        roll("Percy Fawcett", 1, 100)

        env.now = 600
        H.ok(ns.DeathRoll:Challenge("Percy Fawcett", 500))
        local game = ns.DeathRoll:MyGame()
        msg("Percy", "ACC", game.id)
        H.eq(game.status, "active")
        local f = Sp.frame
        H.ok(visible(f), "own game shows the popup with spectate off")
        H.ok(visible(f.rollButton) and f.rollButton._enabled, "roll button available on your turn")

        -- Close it, then reopen from the hub's Death Roll panel.
        f.closeButton._scripts.OnClick(f.closeButton)
        H.ok(not visible(f), "closed")
        roll("Cyrian Hollowlight", 300, 500)
        H.ok(not visible(f), "stays closed while the game goes on")
        slash("")
        ns.UI:ShowPane("DR")
        local panel = ns.UI.panes.DR.frame
        local reopen = panel.popupButton
        H.ok(visible(reopen), "Show game popup button while you have a game")
        reopen._scripts.OnClick(reopen)
        H.ok(visible(f) and f.rollButton._shown, "reopened from the panel")

        -- Close again, then reopen with /fgh show; the hub stays as it was.
        f.closeButton._scripts.OnClick(f.closeButton)
        H.ok(not visible(f))
        local hubShown = ns.UI.frame:IsShown()
        slash("show")
        H.ok(visible(f), "reopened with /fgh show")
        H.eq(ns.UI.frame:IsShown(), hubShown, "/fgh show doesn't toggle the hub during a game")

        roll("Percy Fawcett", 120, 300)
        roll("Cyrian Hollowlight", 1, 120)
        H.eq(game.status, "finished")
        H.eq(Effects.banner.title:GetText(), "DEFEAT!")
        H.ok(Effects.banner.sub:GetText():find("Percy Fawcett wins", 1, true), Effects.banner.sub:GetText())
        H.eq(Effects.banner.iconPath, Effects.SKULL)
        panel:Refresh()
        H.ok(not visible(reopen), "no reopen button without a game")
        local before = ns.UI.frame:IsShown()
        slash("show")
        H.ok(ns.UI.frame:IsShown() ~= before, "/fgh show toggles the hub when you have no game")
    end)
end)

H.test("wagers: invite text, stake on the card, double or nothing, pay now and the Wagers pane", function()
    local globals = foreverGlobals()
    local trades = {}
    globals.InitiateTrade = function(unit) trades[#trades + 1] = unit end
    globals.SetTradeMoney = function() error("the addon must never set trade money") end
    withAddon(globals, function(ns, fire, env)
        fire("ADDON_LOADED", "ForeverGameHub")
        fire("PLAYER_LOGIN")
        local P, Sp, Effects, DR = ns.Protocol, ns.Spectator, ns.Effects, ns.DeathRoll
        local function msg(sender, ...) fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("DR", ...), "PARTY", sender) end
        local function roll(name, value, max) fire("CHAT_MSG_SYSTEM", string.format("%s rolls %d (1-%d)", name, value, max)) end
        SlashCmdList.FOREVERGAMEHUB("")
        ns.UI:ShowPane("wagers")
        H.ok(ns.UI.panes.wagers.frame, "wagers pane builds with an empty ledger")

        -- Percy Fawcett challenges Cyrian Hollowlight from 100 for a 6-digit stake.
        msg("Percy", "INV", "g1", "Percy Fawcett", "Cyrian Hollowlight", 100, "i", 999999, "g1", "", 1)
        local invite = env.popups[#env.popups]
        H.eq(invite.which, ns.UI.INVITE_POPUP)
        H.eq(invite.a, "Percy Fawcett")
        H.eq(invite.b, "100 for 999999g")
        H.ok(StaticPopupDialogs[ns.UI.INVITE_POPUP].text:find("honour-based", 1, true))
        StaticPopupDialogs[ns.UI.INVITE_POPUP].OnAccept(nil, invite.data)
        msg("Percy", "STA", "g1")
        local s = DR.sessions.g1
        H.eq(s.status, "active")
        local f = Sp.frame
        H.ok(visible(f.stake) and f.stake:GetText():find("999999g", 1, true), "stake under VS")
        H.ok(visible(f.wager) and f.wager:GetText():find("Wager: 999999g", 1, true))
        H.eq(f._height, Sp.HEIGHT + Sp.WAGER_ROW)
        H.eq(f.stake._wordWrap, false)
        H.eq(f.wager._wordWrap, false)

        roll("Percy Fawcett", 50, 100)
        roll("Cyrian Hollowlight", 1, 50)
        H.eq(s.status, "finished")
        H.eq(Effects.banner.title:GetText(), "DEFEAT!")
        H.eq(Effects.banner.sub:GetText(), "You owe Percy Fawcett 999999g")
        H.ok(f.wager:GetText():find("You owe Percy Fawcett 999999g", 1, true))
        H.ok(visible(f.doubleButton) and visible(f.payButton), "loser's end card offers double or nothing and pay now")
        H.eq(f.doubleButton:GetText(), "Double or nothing (1999998g)")
        H.ok(not visible(f.rollButton))
        H.eq(f._height, Sp.HEIGHT + Sp.WAGER_ROW)

        f.payButton._scripts.OnClick(f.payButton)
        H.eq(trades[1], "party1", "pay now opens a trade with the winner")
        H.ok(H.contains(env.printed, "Enter 999999g in the trade window."))

        -- Collapsed tracker shows the stake too.
        SlashCmdList.FOREVERGAMEHUB("set compactSpectator on")
        H.ok(f.slimText:GetText():find("999999g", 1, true))
        SlashCmdList.FOREVERGAMEHUB("set compactSpectator off")

        f.doubleButton._scripts.OnClick(f.doubleButton)
        H.eq(s.don.state, "offered")
        H.ok(not visible(f.doubleButton) and not visible(f.payButton), "no buttons while the offer is open")
        H.ok(f.wager:GetText():find("Double or nothing offered (1999998g)", 1, true))

        -- Percy accepts and hosts the linked game; Cyrian's client accepts it automatically.
        msg("Percy", "DNA", "g1", "a")
        H.eq(s.don.state, "accepted")
        msg("Percy", "INV", s.don.newId, "Percy Fawcett", "Cyrian Hollowlight", 100, "i", 1999998, "g1", "Cyrian Hollowlight", 2)
        local link = DR.sessions[s.don.newId]
        H.eq(link.status, "accepting")
        H.eq(env.popups[#env.popups], invite, "no invite popup for the linked game")
        msg("Percy", "STA", link.id)
        H.eq(link.status, "active")
        H.ok(f.stake:GetText():find("1999998g", 1, true))
        H.ok(f.wager:GetText():find("(double or nothing)", 1, true))
        roll("Percy Fawcett", 1, 100)
        H.eq(link.status, "finished")
        H.eq(Effects.banner.title:GetText(), "VICTORY!")
        H.eq(Effects.banner.sub:GetText(), "Double or nothing: the debt is cancelled")
        H.ok(not visible(f.doubleButton) and not visible(f.payButton))

        -- Cyrian wins a 50g game from the hub panel's wager box; Agatha answers with double or nothing.
        env.now = env.now + 1
        ns.UI:ShowPane("DR")
        local panel = ns.UI.panes.DR.frame
        panel.opponentBox:SetText("Agatha Christiansen")
        panel.limitBox:SetText("100")
        panel.wagerBox:SetText("50")
        panel.challengeButton._scripts.OnClick(panel.challengeButton)
        local g2 = DR:MyGame()
        H.eq(g2.wager, 50)
        msg("Agatha", "ACC", g2.id)
        roll("Cyrian Hollowlight", 10, 100)
        roll("Agatha Christiansen", 1, 10)
        H.eq(Effects.banner.sub:GetText(), "Agatha Christiansen owes you 50g")
        H.ok(not visible(f.doubleButton) and not visible(f.payButton), "the winner gets no wager buttons")
        msg("Agatha", "DON", g2.id, "x1", 100)
        local offer = env.popups[#env.popups]
        H.eq(offer.which, ns.UI.DOUBLE_POPUP)
        H.eq(offer.a, "Agatha Christiansen")
        H.eq(offer.b, "100 for 100g")
        env.popups.hidden = nil
        StaticPopupDialogs[ns.UI.DOUBLE_POPUP].OnCancel(nil, offer.data, "clicked")
        H.eq(g2.don.state, "declined")
        H.ok(env.popups.hidden, "offer popup closed")

        -- Everything settles; the Wagers pane lists the open debt and Mark paid moves it to the history.
        env.now = env.now + DR.DOUBLE_WINDOW + 1
        ns.Hub:Tick(env.now)
        H.eq(#ns.ledger:Open(), 1)
        H.ok(ForeverGameHubCharDB.wagers.entries[1], "stored per character")
        ns.UI:ShowPane("wagers")
        local pane = ns.UI.panes.wagers.frame
        local row = pane.rows[1]
        H.ok(visible(row))
        H.eq(row.text:GetText(), "Agatha Christiansen owes you 50g")
        H.ok(not row.pay._shown, "no pay button for money you're owed")
        H.ok(not pane.rows[2]._shown)
        row.paid._scripts.OnClick(row.paid)
        H.eq(#ns.ledger:Open(), 0)
        H.ok(not pane.rows[1]._shown, "pane refreshed after mark paid")
        H.eq(#trades, 1)
    end)
end)

H.test("blackjack table popup: join, ready, deal, stand and the deck check, without touching the duel card", function()
    local globals = foreverGlobals()
    withAddon(globals, function(ns, fire, env)
        fire("ADDON_LOADED", "ForeverGameHub")
        fire("PLAYER_LOGIN")
        local P, BJ, R, UIT = ns.Protocol, ns.Blackjack, ns.BlackjackRules, ns.BlackjackUI
        local seq = 0
        local function host(msgType, ...)
            seq = seq + 1
            fire("CHAT_MSG_ADDON", P.PREFIX, P.Encode("BJ", msgType, "t1", seq, ...), "PARTY", "Percy Fawcett")
        end
        local function sent(kind)
            for _, item in ipairs(ns.Comm.queue) do
                if item.payload:find("^%d+%^BJ%^" .. kind .. "%^") then return item.payload end
            end
        end
        local function click(b) b._scripts.OnClick(b) end

        SlashCmdList.FOREVERGAMEHUB("")
        ns.UI:ShowPane("BJ")
        local pane = ns.UI.panes.BJ.frame
        H.ok(pane, "Blackjack has a hub pane")

        host("OPN", 0)
        local f = UIT.frame
        H.ok(f and visible(f), "the table popup shows for a table in your group")
        H.ok(visible(f.joinButton) and not visible(f.hitButton) and not visible(f.startButton), "spectator view: Join only")
        click(f.joinButton)
        H.ok(sent("JON"), "Join asks the host for a seat")
        host("SEA", 1, "Cyrian Hollowlight", 0)
        H.eq(f.seats[1].name:GetText(), "Cyrian Hollowlight")
        H.eq(f.joinButton:GetText(), "Leave")
        click(f.readyButton)
        H.ok(sent("RDY"))
        host("SEA", 1, "Cyrian Hollowlight", 1)

        -- One player: positions 1 and 3 are the player's, 2 the dealer's up card. 10s 9s = 19 vs a 5s.
        local deck = { 10, 5, 9 }
        for c = 1, 52 do if c ~= 10 and c ~= 5 and c ~= 9 then deck[#deck + 1] = c end end
        local deckText, salt = R.EncodeDeck(deck), "pepperpepper1234"
        local fp = R.Fingerprint("t1", 1, salt, deckText)
        local opening = R.EncodeCards({ { c = 10, i = 1 }, { c = 5, i = 2 }, { c = 9, i = 3 } })
        host("DEA", 1, 0, fp, "1", opening)
        H.eq(f.seats[1].cards:GetText(), "10s 9s")
        H.eq(f.seats[1].label:GetText(), "19")
        H.eq(f.dealerTotal:GetText(), "Shows 5")
        H.ok(visible(f.hitButton) and f.hitButton._enabled, "your hand can hit")
        H.ok(f.deck:GetText():find(fp:sub(1, 10), 1, true), "fingerprint shown")
        click(f.standButton)
        H.ok(sent("STA"))
        host("STD", 1, 1, "s")
        local dealer = R.EncodeCards((R.DealerPlay(deck, { c = 5, i = 2 }, 4)))
        host("END", 1, dealer, salt, deckText)
        local last = BJ.table.last
        H.ok(last and last.verified, "deck verified")
        H.ok(f.deck:GetText():find("verified", 1, true))
        H.ok(f.seats[1].result:GetText() ~= "", "result shown")
        env.now = env.now + BJ.SETTLE_DELAY
        ns.Hub:Tick(env.now)
        H.eq(ns.stats.db.blackjack.rounds, 1)
        H.ok(#env.sounds > 0, "card and reveal sounds")
        ns.UI:ShowPane("stats")
        H.ok(ns.UI.panes.stats.frame and true)
        H.eq(ns.Spectator.frame, nil, "the Death Roll duel card was never built")

        -- Closing hides it; /fgh bj brings it back.
        click(f.closeButton)
        H.ok(not f._shown)
        SlashCmdList.FOREVERGAMEHUB("bj")
        H.ok(f._shown)
        host("CLS")
        H.ok(not f._shown, "the popup hides when the table closes")
        H.eq(BJ.table, nil)
    end)
end)
