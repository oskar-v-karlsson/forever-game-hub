-- Minimap button and addon compartment entry, against a small mock of the frame API.
local H = ...

local function widget(name, parent)
    local w = { name = name, parent = parent, shown = true, scripts = {}, points = {}, lines = {} }
    function w:SetScript(k, fn) self.scripts[k] = fn end
    function w:Show() self.shown = true end
    function w:Hide() self.shown = false end
    function w:IsShown() return self.shown end
    function w:ClearAllPoints() self.points = {} end
    function w:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function w:CreateTexture() return widget() end
    function w:SetTexture(t) self.texture = t end
    function w:SetText(t) self.lines = { t } end
    function w:AddLine(t) self.lines[#self.lines + 1] = t end
    return setmetatable(w, { __index = function() return function() end end })
end

-- Runs fn(env) with WoW globals mocked; opts.compartment = false leaves AddonCompartmentFrame out,
-- opts.minimap = false leaves Minimap out.
local function withEnv(opts, fn)
    opts = opts or {}
    local env = { created = {}, cursor = { 0, 0 }, registered = {}, toggles = 0 }
    local minimap = widget("Minimap")
    function minimap:GetWidth() return 140 end
    function minimap:GetCenter() return 500, 400 end
    function minimap:GetEffectiveScale() return 2 end
    env.tooltip = widget("GameTooltip")
    local globals = {
        CreateFrame = function(kind, name, parent)
            local w = widget(name, parent)
            w.kind = kind
            env.created[#env.created + 1] = w
            return w
        end,
        Minimap = opts.minimap ~= false and minimap or nil,
        GetCursorPosition = function() return env.cursor[1], env.cursor[2] end,
        GameTooltip = env.tooltip,
        AddonCompartmentFrame = opts.compartment ~= false and {
            RegisterAddon = function(self, data)
                if opts.compartmentError then error("boom") end
                env.registered[#env.registered + 1] = data
            end,
        } or nil,
    }
    local saved = {}
    for k, v in pairs(globals) do saved[k] = _G[k]; _G[k] = v end
    env.load = function(ns)
        assert(loadfile(H.ROOT .. "UI/MinimapButton.lua"))("ForeverGameHub", ns)
        ns.UI = { Toggle = function() env.toggles = env.toggles + 1 end }
        return ns.MinimapButton
    end
    -- Puts the cursor (in screen pixels, so scaled by the minimap's effective scale 2) at an angle on the ring.
    env.cursorAt = function(angle)
        local r = math.rad(angle)
        env.cursor = { (500 + math.cos(r) * 100) * 2, (400 + math.sin(r) * 100) * 2 }
    end
    local ok, err = pcall(fn, env)
    for k in pairs(globals) do _G[k] = saved[k] end
    if not ok then error(err, 0) end
end

local function near(a, b, msg) H.ok(math.abs(a - b) < 0.01, (msg or "") .. ": expected " .. b .. ", got " .. tostring(a)) end

local function offset(button)
    local p = button.points[#button.points]
    H.eq(p[1], "CENTER")
    H.eq(p[3], "CENTER")
    return p[4], p[5]
end

H.test("minimap button is created on the minimap ring with the dice icon", function()
    withEnv(nil, function(env)
        local ns = H.NewClient("Alice")
        local MB = env.load(ns)
        H.eq(MB.button, nil, "nothing is built before login")
        MB:Init()
        local b = MB.button
        H.ok(b and b.shown, "button shown by default")
        H.eq(b.kind, "Button")
        H.eq(b.parent, Minimap)
        H.eq(MB.ICON, "Interface\\Icons\\INV_Misc_Dice_01")
        local x, y = offset(b)
        near(x, math.cos(math.rad(225)) * 80, "x at the default angle")
        near(y, math.sin(math.rad(225)) * 80, "y at the default angle")
        MB:Init()
        H.eq(#env.created, 1, "Init doesn't build a second button")
    end)
end)

H.test("clicking the minimap button toggles the hub", function()
    withEnv(nil, function(env)
        local MB = env.load(H.NewClient("Alice"))
        MB:Init()
        MB.button.scripts.OnClick(MB.button, "LeftButton")
        H.eq(env.toggles, 1)
        MB.button.scripts.OnClick(MB.button, "LeftButton")
        H.eq(env.toggles, 2)
    end)
end)

H.test("dragging moves the button around the ring and the angle is saved and restored", function()
    withEnv(nil, function(env)
        local ns = H.NewClient("Alice")
        local MB = env.load(ns)
        MB:Init()
        local b = MB.button
        local changed = {}
        ns.On("SETTINGS_CHANGED", function(key, value) changed[#changed + 1] = key end)
        b.scripts.OnDragStart(b)
        H.ok(b.scripts.OnUpdate, "follows the cursor while dragging")
        env.cursorAt(90)
        b.scripts.OnUpdate(b)
        local x, y = offset(b)
        near(x, 0, "x while dragging")
        near(y, 80, "y while dragging")
        env.cursorAt(180)
        b.scripts.OnDragStop(b)
        H.eq(b.scripts.OnUpdate, nil, "stops following the cursor")
        near(ns.db.settings.minimapAngle, 180, "angle saved in account-wide settings")
        H.eq(changed[#changed], "minimapAngle")

        -- After a reload, a new client with the same saved variables puts the button back.
        local ns2 = H.NewClient("Alice")
        ns2.InitDB(ns.db, {})
        local MB2 = env.load(ns2)
        MB2:Init()
        x, y = offset(MB2.button)
        near(x, -80, "restored x")
        near(y, 0, "restored y")
    end)
end)

H.test("the minimap setting and /fgh minimap hide and show the button", function()
    withEnv(nil, function(env)
        local ns = H.NewClient("Alice")
        local MB = env.load(ns)
        MB:Init()
        ns.Slash.Handle("minimap off")
        H.eq(ns.Settings.Get("minimap"), false)
        H.ok(not MB.button.shown, "hidden by /fgh minimap off")
        H.ok(H.contains(ns.printed, "Show minimap button: off"))
        ns.Slash.Handle("minimap ON")
        H.ok(MB.button.shown, "shown by /fgh minimap on")
        ns.Slash.Handle("set minimap off")
        H.ok(not MB.button.shown, "hidden by /fgh set minimap off")
        ns.Slash.Handle("settings")
        H.ok(H.contains(ns.printed, "Show minimap button (minimap): off"))
        ns.Settings.Set("minimap", true)
        H.ok(MB.button.shown, "shown when the setting is turned back on")
        ns.Slash.Handle("minimap maybe")
        H.ok(H.contains(ns.printed, "Usage: /fgh minimap on|off (now on)"))
        ns.Slash.Handle("help")
        H.ok(H.contains(ns.printed, "/fgh minimap on|off"))
    end)
end)

H.test("a hidden-at-login button isn't built until it's turned on", function()
    withEnv(nil, function(env)
        local ns = H.NewClient("Alice")
        ns.Settings.Set("minimap", false)
        local MB = env.load(ns)
        MB:Init()
        H.eq(MB.button, nil)
        H.eq(#env.registered, 1, "the compartment entry is still there")
        ns.Slash.Handle("minimap on")
        H.ok(MB.button and MB.button.shown)
    end)
end)

H.test("the hub is added to the addon compartment once when the client has it", function()
    withEnv(nil, function(env)
        local ns = H.NewClient("Alice")
        local MB = env.load(ns)
        MB:Init()
        MB:Init()
        H.eq(#env.registered, 1, "registered once")
        local entry = env.registered[1]
        H.eq(entry.text, "Forever Game Hub")
        H.eq(entry.icon, MB.ICON)
        entry.func()
        H.eq(env.toggles, 1, "the compartment entry toggles the hub")
        entry.funcOnEnter(widget("menu button"))
        H.eq(env.tooltip.lines[1], "Forever Game Hub")
        H.ok(env.tooltip.shown)
        entry.funcOnLeave()
        H.ok(not env.tooltip.shown)
    end)
end)

H.test("no addon compartment or minimap in the client: no errors, nothing registered", function()
    withEnv({ compartment = false }, function(env)
        local MB = env.load(H.NewClient("Alice"))
        MB:Init()
        H.eq(MB:RegisterCompartment(), false)
        H.ok(not MB.compartmentRegistered)
        H.ok(MB.button and MB.button.shown, "the minimap button still works")
    end)
    withEnv({ compartmentError = true }, function(env)
        local MB = env.load(H.NewClient("Alice"))
        MB:Init()
        H.eq(MB:RegisterCompartment(), false, "a failing RegisterAddon is contained")
    end)
    withEnv({ minimap = false }, function(env)
        local ns = H.NewClient("Alice")
        local MB = env.load(ns)
        MB:Init()
        H.eq(MB.button, nil)
        ns.Slash.Handle("minimap on")
        H.eq(MB.button, nil)
    end)
end)

H.test("the tooltip shows the current Death Roll game's opponent and status", function()
    withEnv(nil, function(env)
        local net = H.NewNetwork()
        local alice, bob = net:Add("Alice"), net:Add("Bob")
        local MB = env.load(alice)
        local function line() return MB.TooltipLines()[3] end
        H.eq(MB.TooltipLines()[1], "Forever Game Hub")
        H.ok(MB.TooltipLines()[2]:find("Click", 1, true), "click hint")
        H.eq(line(), "No Death Roll game in progress.")
        alice.DeathRoll:Challenge("Bob", 100)
        H.eq(line(), "Death Roll vs Bob: waiting for Bob to accept (1-100)")
        net:Deliver()
        bob.DeathRoll:Accept()
        net:Deliver()
        H.eq(line(), "Death Roll vs Bob: your turn: /roll 100")
        net:Roll("Alice", 40, 100)
        H.eq(line(), "Death Roll vs Bob: Bob's turn (1-40)")
        net:Roll("Bob", 1, 40)
        H.eq(line(), "No Death Roll game in progress.")

        local MBb = env.load(bob)
        bob.DeathRoll:Rematch()
        net:Deliver()
        H.eq(MB.TooltipLines()[3], "Death Roll vs Bob: Bob challenged you (1-100)")
        H.ok(MBb.TooltipLines()[3]:find("waiting for Alice", 1, true))
    end)
end)
