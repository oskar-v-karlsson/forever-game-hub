local _, ns = ...
local Settings = ns.Settings

local Slash = {}
ns.Slash = Slash

Slash.HELP = {
    "/fgh - open the game hub",
    "/fgh show - reopen your game's popup (or open the hub when you have no game)",
    "/fgh dr [name] [number] - challenge a player (or your target) to a Death Roll, e.g. /fgh dr Percy Fawcett 1000",
    "/fgh manual [name] [number] - track a Death Roll vs. a player without the addon",
    "/fgh accept | decline - answer a challenge",
    "/fgh roll - roll for your turn (same as /roll N)",
    "/fgh cancel | rematch",
    "/fgh stats | lb - your stats and leaderboard",
    "/fgh set <option> on|off - options: " .. table.concat(Settings.toggles, ", "),
    "/fgh settings - show current options",
    "/fgh minimap on|off - show or hide the minimap button",
    "/fgh status - compatibility, messaging and name diagnostics",
    "/fgh debug names - show how the client reports player names",
    "/fgh resetstats confirm - wipe this character's stats",
    "Roll results always come from Blizzard's /roll. No gold is handled.",
}

local BOOL = { on = true, off = false, ["true"] = true, ["false"] = false, ["1"] = true, ["0"] = false, yes = true, no = false }

local function printLines(lines)
    for _, line in ipairs(lines) do ns.Print(line) end
end

local function report(ok, err)
    if not ok and err then ns.Print(err) end
end

-- Splits "<name words...> [number]" into a name (nil when empty) and a limit. Character names never contain
-- digits, so a last word with a digit is the limit; returns nil, nil, err when that word isn't a whole number.
function Slash.ParseChallenge(words, first)
    local last = #words
    local limit
    if last >= first and words[last]:find("%d") then
        limit = words[last]
        if not limit:match("^%d+$") then
            return nil, nil, string.format("\"%s\" isn't a valid starting number. Use a whole number, e.g. /fgh dr Percy Fawcett 1000", limit)
        end
        last = last - 1
    end
    local name = last >= first and table.concat(words, " ", first, last) or nil
    return name, limit
end

function Slash.Handle(input)
    local words = {}
    for w in (input or ""):gmatch("%S+") do words[#words + 1] = w end
    local cmd = (words[1] or ""):lower()
    local DR = ns.DeathRoll

    if cmd == "show" and DR:MyGame() and ns.Spectator then
        if not ns.Spectator:ShowPopup() then ns.Print("The game popup can't be shown right now.") end
    elseif cmd == "" or cmd == "show" then
        if ns.UI and CreateFrame then ns.UI:Toggle() else printLines(Slash.HELP) end
    elseif cmd == "help" or cmd == "?" then
        printLines(Slash.HELP)
    elseif cmd == "dr" or cmd == "deathroll" or cmd == "challenge" or cmd == "manual" then
        local name, limit, err = Slash.ParseChallenge(words, 2)
        if err then
            ns.Print(err)
        else
            report(DR:Challenge(name or ns.TargetName(), limit, cmd == "manual"))
        end
    elseif cmd == "accept" then
        report(DR:Accept())
    elseif cmd == "decline" then
        report(DR:Decline())
    elseif cmd == "cancel" then
        report(DR:Cancel())
    elseif cmd == "rematch" then
        report(DR:Rematch())
    elseif cmd == "roll" then
        report(DR:Roll())
    elseif cmd == "stats" then
        printLines(ns.stats:SummaryLines())
    elseif cmd == "lb" or cmd == "leaderboard" then
        local lines = ns.stats:LeaderboardLines(10)
        printLines(#lines > 0 and lines or { "No games yet." })
    elseif cmd == "set" then
        local key, value = Settings.FindToggle(words[2]), BOOL[(words[3] or ""):lower()]
        if not key or value == nil then
            ns.Print("Usage: /fgh set <option> on|off - options: " .. table.concat(Settings.toggles, ", "))
        else
            Settings.Set(key, value)
            ns.Print(string.format("%s: %s", Settings.labels[key], value and "on" or "off"))
        end
    elseif cmd == "minimap" then
        local value = BOOL[(words[2] or ""):lower()]
        if value == nil then
            ns.Print(string.format("Usage: /fgh minimap on|off (now %s)", Settings.Get("minimap") and "on" or "off"))
        else
            Settings.Set("minimap", value)
            ns.Print(string.format("%s: %s", Settings.labels.minimap, value and "on" or "off"))
        end
    elseif cmd == "settings" or cmd == "options" then
        for _, key in ipairs(Settings.toggles) do
            ns.Print(string.format("%s (%s): %s", Settings.labels[key], key, Settings.Get(key) and "on" or "off"))
        end
    elseif cmd == "status" then
        printLines(ns.Compat:StatusLines())
        printLines(ns.Compat:NameLines())
    elseif cmd == "debug" then
        if (words[2] or ""):lower() == "names" then
            printLines(ns.Compat:NameLines())
        else
            ns.Print("Usage: /fgh debug names")
        end
    elseif cmd == "resetstats" then
        if (words[2] or ""):lower() == "confirm" then
            ns.stats:Reset()
            ns.Print("Stats reset for this character.")
        else
            ns.Print("This wipes this character's stats. Type /fgh resetstats confirm")
        end
    else
        ns.Print("Unknown command. Type /fgh help")
    end
end

if type(SlashCmdList) == "table" then
    SLASH_FOREVERGAMEHUB1 = "/fgh"
    SLASH_FOREVERGAMEHUB2 = "/gamehub"
    SlashCmdList.FOREVERGAMEHUB = Slash.Handle
end
