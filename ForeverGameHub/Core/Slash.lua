local _, ns = ...
local Settings = ns.Settings

local Slash = {}
ns.Slash = Slash

Slash.HELP = {
    "/fgh - open the game hub",
    "/fgh show - reopen your game's popup (or open the hub when you have no game)",
    "/fgh dr [name] [number] [wager]g - challenge a player (or your target) to a Death Roll, e.g. /fgh dr Percy Fawcett 1000 50g",
    "/fgh manual [name] [number] [wager]g - track a Death Roll vs. a player without the addon",
    "/fgh accept | decline - answer a challenge or a double-or-nothing offer",
    "/fgh double - after losing a wager, offer double or nothing (same starting number, twice the stake)",
    "/fgh wagers - open wagers; /fgh paid <n> marks one paid; /fgh pay opens a trade with who you owe",
    "/fgh roll - roll for your turn (same as /roll N)",
    "/fgh bj - show the Blackjack table; /fgh bj open | close | join | leave | ready | unready | hit | stand | start | stake <n>g",
    "/fgh cancel | rematch",
    "/fgh stats | lb - your stats and leaderboard",
    "/fgh set <option> on|off - options: " .. table.concat(Settings.toggles, ", "),
    "/fgh settings - show current options",
    "/fgh minimap on|off - show or hide the minimap button",
    "/fgh status - compatibility, messaging and name diagnostics",
    "/fgh debug names - show how the client reports player names",
    "/fgh resetstats confirm - wipe this character's stats",
    "Death Roll results always come from Blizzard's /roll; Blackjack is host-dealt with a deck check. Wagers are honour-based: the addon never moves gold; settle by trade or mail.",
}

local BOOL = { on = true, off = false, ["true"] = true, ["false"] = false, ["1"] = true, ["0"] = false, yes = true, no = false }

local function printLines(lines)
    for _, line in ipairs(lines) do ns.Print(line) end
end

local function report(ok, err)
    if not ok and err then ns.Print(err) end
end

-- Splits "<name words...> [number] [wager]g" into a name (nil when empty), a limit and a wager. Character names
-- never contain digits, so a last word with a digit ending in "g" is the wager and a last word with a digit
-- is the limit. Returns nil, nil, nil, err when one of them isn't a whole number.
function Slash.ParseChallenge(words, first)
    local last = #words
    local limit, wager
    if last >= first and words[last]:find("%d") and words[last]:lower():find("g$") then
        local err
        wager, err = ns.Ledger.ParseWager(words[last])
        if not wager then return nil, nil, nil, err .. " e.g. /fgh dr Percy Fawcett 1000 50g" end
        last = last - 1
    end
    if last >= first and words[last]:find("%d") then
        limit = words[last]
        if not limit:match("^%d+$") then
            return nil, nil, nil, string.format("\"%s\" isn't a valid starting number. Use a whole number, e.g. /fgh dr Percy Fawcett 1000", limit)
        end
        last = last - 1
    end
    local name = last >= first and table.concat(words, " ", first, last) or nil
    return name, limit, wager
end

function Slash.Blackjack(sub, arg)
    local BJ = ns.Blackjack
    if sub == "" or sub == "show" then
        if not (ns.BlackjackUI and ns.BlackjackUI:ShowPopup()) then
            if BJ.table then
                ns.Print(ns.Blackjack.DescribeTable(BJ.table, ns.PlayerName()))
            else
                ns.Print("No Blackjack table in your group. /fgh bj open starts one.")
            end
        end
    elseif sub == "open" then
        report(BJ:OpenTable())
        if ns.BlackjackUI then ns.BlackjackUI:ShowPopup() end
    elseif sub == "close" then report(BJ:CloseTable())
    elseif sub == "join" or sub == "sit" then report(BJ:Join())
    elseif sub == "leave" then report(BJ:Leave())
    elseif sub == "ready" then report(BJ:Ready(true))
    elseif sub == "unready" then report(BJ:Ready(false))
    elseif sub == "hit" then report(BJ:Hit())
    elseif sub == "stand" then report(BJ:Stand())
    elseif sub == "start" or sub == "deal" then report(BJ:StartRound())
    elseif sub == "stake" then
        local stake, err = BJ:SetStake(arg)
        if stake then ns.Print("Stake for the next round: " .. (stake > 0 and ns.Util.Gold(stake) or "free play")) else ns.Print(err) end
    else
        ns.Print("Usage: /fgh bj [open | close | join | leave | ready | unready | hit | stand | start | stake <n>g]")
    end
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
        local name, limit, wager, err = Slash.ParseChallenge(words, 2)
        if err then
            ns.Print(err)
        else
            report(DR:Challenge(name or ns.TargetName(), limit, cmd == "manual", wager))
        end
    elseif cmd == "accept" or cmd == "decline" then
        -- A pending challenge comes first; otherwise this answers a double-or-nothing offer.
        if not DR:PendingInvite() and DR:PendingDouble() then
            report(DR:AnswerDouble(nil, cmd == "accept"))
        elseif cmd == "accept" then
            report(DR:Accept())
        else
            report(DR:Decline())
        end
    elseif cmd == "double" or cmd == "don" then
        report(DR:OfferDouble())
    elseif cmd == "pay" then
        report(DR:PayNow())
    elseif cmd == "wagers" or cmd == "debts" then
        printLines(ns.ledger:Lines())
    elseif cmd == "paid" then
        local e, err = ns.ledger:MarkPaid(words[2] or 1, ns.ServerTime())
        if e then ns.Print("Marked as paid: " .. ns.Ledger.Describe(e)) else ns.Print(err) end
    elseif cmd == "cancel" then
        report(DR:Cancel())
    elseif cmd == "rematch" then
        report(DR:Rematch())
    elseif cmd == "roll" then
        report(DR:Roll())
    elseif cmd == "bj" or cmd == "blackjack" then
        Slash.Blackjack((words[2] or ""):lower(), words[3])
    elseif cmd == "stats" then
        printLines(ns.stats:SummaryLines())
        printLines(ns.stats:BlackjackLines())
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
