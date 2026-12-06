local _, ns = ...
local Settings = ns.Settings

-- Dice button on the minimap ring (drag to move, click to open the hub) and an addon compartment entry when the
-- client has one. Neither touches protected frames, so both work in combat.
local MinimapButton = {}
ns.MinimapButton = MinimapButton

MinimapButton.ICON = "Interface\\Icons\\INV_Misc_Dice_01"
MinimapButton.RING_OFFSET = 10 -- how far outside the minimap edge the button's center sits

function MinimapButton.Offset(angle, radius)
    local r = math.rad(angle)
    return math.cos(r) * radius, math.sin(r) * radius
end

-- Angle in degrees [0, 360) of point (x, y) around center (cx, cy), 0 = east, counter-clockwise.
function MinimapButton.AngleAround(cx, cy, x, y)
    return math.deg(math.atan2(y - cy, x - cx)) % 360
end

local function toggleHub()
    if ns.UI and type(CreateFrame) == "function" then ns.UI:Toggle() end
end

local function statusText(s, me)
    local opponent = ns.Util.ShortName(s:Opponent(me))
    if s.status == "invited" then
        if ns.Util.SameName(s.host, me) then
            return string.format("waiting for %s to accept (1-%d)", opponent, s.limit)
        end
        return string.format("%s challenged you (1-%d)", opponent, s.limit)
    elseif s.status == "accepting" then
        return "starting..."
    end
    if ns.Util.SameName(s:CurrentRoller(), me) then
        return string.format("your turn: /roll %d", s.max)
    end
    return string.format("%s's turn (1-%d)", opponent, s.max)
end

function MinimapButton.TooltipLines()
    local lines = { ns.title, "Click to open or close the hub. Drag to move." }
    local s = ns.DeathRoll and ns.DeathRoll:MyGame()
    if s then
        local me = ns.PlayerName()
        lines[#lines + 1] = string.format("Death Roll vs %s: %s", ns.Util.ShortName(s:Opponent(me)), statusText(s, me))
    else
        lines[#lines + 1] = "No Death Roll game in progress."
    end
    return lines
end

function MinimapButton:ShowTooltip(owner)
    local tip = _G.GameTooltip
    if not (tip and owner) then return end
    tip:SetOwner(owner, "ANCHOR_LEFT")
    for i, line in ipairs(MinimapButton.TooltipLines()) do
        if i == 1 then tip:SetText(line) else tip:AddLine(line, 1, 1, 1, true) end
    end
    tip:Show()
end

local function hideTooltip()
    if _G.GameTooltip then _G.GameTooltip:Hide() end
end

function MinimapButton:Position()
    local b, minimap = self.button, _G.Minimap
    if not (b and minimap) then return end
    local radius = (minimap:GetWidth() or 140) / 2 + MinimapButton.RING_OFFSET
    local x, y = MinimapButton.Offset(Settings.Get("minimapAngle"), radius)
    b:ClearAllPoints()
    b:SetPoint("CENTER", minimap, "CENTER", x, y)
end

-- Follows the cursor around the ring while dragging.
function MinimapButton:UpdateDrag()
    local minimap = _G.Minimap
    if not (minimap and type(GetCursorPosition) == "function") then return end
    local cx, cy = minimap:GetCenter()
    if not (cx and cy) then return end
    local x, y = GetCursorPosition()
    local scale = minimap:GetEffectiveScale() or 1
    self.dragAngle = MinimapButton.AngleAround(cx, cy, x / scale, y / scale)
    Settings.db.minimapAngle = self.dragAngle -- saved quietly while moving; OnDragStop announces it
    self:Position()
end

function MinimapButton:Build()
    if self.button then return self.button end
    if type(CreateFrame) ~= "function" or not _G.Minimap then return nil end
    local b = CreateFrame("Button", "ForeverGameHubMinimapButton", _G.Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER")
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(MinimapButton.ICON)
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER")
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    b:SetScript("OnClick", toggleHub)
    b:SetScript("OnDragStart", function(btn)
        hideTooltip()
        btn:SetScript("OnUpdate", function() MinimapButton:UpdateDrag() end)
    end)
    b:SetScript("OnDragStop", function(btn)
        btn:SetScript("OnUpdate", nil)
        MinimapButton:UpdateDrag()
        Settings.Set("minimapAngle", Settings.Get("minimapAngle"))
    end)
    b:SetScript("OnEnter", function(btn) MinimapButton:ShowTooltip(btn) end)
    b:SetScript("OnLeave", hideTooltip)
    self.button = b
    return b
end

-- Shows (building on first use) or hides the button according to the minimap setting.
function MinimapButton:Refresh()
    if Settings.Get("minimap") then
        if self:Build() then
            self:Position()
            self.button:Show()
        end
    elseif self.button then
        self.button:Hide()
    end
end

-- Adds an entry to the addon compartment (the minimap's addon list) when the client provides it.
function MinimapButton:RegisterCompartment()
    if self.compartmentRegistered then return true end
    local compartment = _G.AddonCompartmentFrame
    if type(compartment) ~= "table" or type(compartment.RegisterAddon) ~= "function" then return false end
    local ok = pcall(compartment.RegisterAddon, compartment, {
        text = ns.title,
        icon = MinimapButton.ICON,
        notCheckable = true,
        func = toggleHub,
        funcOnEnter = function(btn) MinimapButton:ShowTooltip(btn) end,
        funcOnLeave = hideTooltip,
    })
    self.compartmentRegistered = ok
    return ok
end

function MinimapButton:Init()
    self.initialized = true
    self:RegisterCompartment()
    self:Refresh()
end

ns.On("SETTINGS_CHANGED", function(key)
    if MinimapButton.initialized and (key == "minimap" or key == "minimapAngle") then MinimapButton:Refresh() end
end)
