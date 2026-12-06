local _, ns = ...

local Settings = {}
ns.Settings = Settings

Settings.defaults = {
    effects = true,
    shake = true,
    popups = true,
    sounds = true,
    hideInCombat = true,
    spectate = true,
    compactSpectator = false,
    minimap = true,
    minimapAngle = 225, -- degrees around the minimap, counter-clockwise from east
    defaultLimit = 1000,
    inviteTimeout = 60,
    acceptTimeout = 20, -- seconds a guest waits for the host to confirm an acceptance
    peerGrace = 3,
}

-- Boolean options exposed in the settings pane and via /fgh set.
Settings.toggles = { "effects", "shake", "popups", "sounds", "hideInCombat", "spectate", "compactSpectator", "minimap" }

Settings.labels = {
    effects = "Screen flashes and tension effects",
    shake = "Shake the game popup on low rolls",
    popups = "Popup banners",
    sounds = "Sound effects",
    hideInCombat = "Mute and hide effects/tracker in combat",
    spectate = "Show the game popup for games you watch",
    compactSpectator = "Collapse the game popup to a slim tracker",
    minimap = "Show minimap button",
}

function Settings.Init(saved)
    saved.settings = saved.settings or {}
    for k, v in pairs(Settings.defaults) do
        if saved.settings[k] == nil or type(saved.settings[k]) ~= type(v) then
            saved.settings[k] = v
        end
    end
    Settings.db = saved.settings
end

function Settings.Get(key)
    local v = Settings.db and Settings.db[key]
    if v == nil then return Settings.defaults[key] end
    return v
end

function Settings.Set(key, value)
    local default = Settings.defaults[key]
    if default == nil or type(value) ~= type(default) then return false end
    Settings.db = Settings.db or {}
    Settings.db[key] = value
    ns.Fire("SETTINGS_CHANGED", key, value)
    return true
end

-- Case-insensitive lookup so "/fgh set hideincombat off" works.
function Settings.FindToggle(name)
    if type(name) ~= "string" then return nil end
    for _, key in ipairs(Settings.toggles) do
        if key:lower() == name:lower() then return key end
    end
end

-- Whether a presentation channel ("effects", "popups", "sounds") may run right now.
function Settings.PresentationAllowed(kind)
    if not Settings.Get(kind) then return false end
    if Settings.Get("hideInCombat") and ns.InCombat() then return false end
    return true
end
