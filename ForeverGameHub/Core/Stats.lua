local _, ns = ...
local Util = ns.Util

-- Local, per-character stats for games the player took part in.
local Stats = {}
Stats.__index = Stats
ns.Stats = Stats

local HISTORY_MAX = 25

local function defaults()
    return {
        version = 1,
        games = 0, wins = 0, losses = 0,
        streak = 0, -- positive = current win streak, negative = current loss streak
        bestWinStreak = 0, worstLossStreak = 0,
        unverifiedGames = 0,
        longestGame = nil, -- { rolls, opponent, at }
        closestCall = nil, -- { value, max, opponent, at }: lowest roll the player survived
        opponents = {}, -- [lowercase name] = { name, wins, losses, last }
        history = {}, -- newest first
    }
end

local BLACKJACK_RECENT = 50

local function blackjackDefaults()
    return { rounds = 0, wins = 0, losses = 0, pushes = 0, naturals = 0, busts = 0, recent = {} }
end

function Stats.New(db)
    for k, v in pairs(defaults()) do
        if db[k] == nil then db[k] = v end
    end
    if type(db.blackjack) ~= "table" then db.blackjack = blackjackDefaults() end
    for k, v in pairs(blackjackDefaults()) do
        if db.blackjack[k] == nil then db.blackjack[k] = v end
    end
    return setmetatable({ db = db }, Stats)
end

function Stats:Reset()
    local db = self.db
    for k in pairs(db) do db[k] = nil end
    for k, v in pairs(defaults()) do db[k] = v end
    db.blackjack = blackjackDefaults()
end

local function alreadyRecorded(db, id)
    for _, h in ipairs(db.history) do
        if h.id == id then return true end
    end
    return false
end

function Stats:Record(session, me, now)
    if not session or session.status ~= "finished" then return false, "not_finished" end
    if not session:IsParticipant(me) then return false, "not_participant" end
    local db = self.db
    if alreadyRecorded(db, session.id) then return false, "duplicate" end

    local won = Util.SameName(session.winner, me)
    local opponent = session:Opponent(me)
    local verified = session:IsVerified()

    db.games = db.games + 1
    if won then
        db.wins = db.wins + 1
        db.streak = db.streak > 0 and db.streak + 1 or 1
        if db.streak > db.bestWinStreak then db.bestWinStreak = db.streak end
    else
        db.losses = db.losses + 1
        db.streak = db.streak < 0 and db.streak - 1 or -1
        if -db.streak > db.worstLossStreak then db.worstLossStreak = -db.streak end
    end
    if not verified then db.unverifiedGames = db.unverifiedGames + 1 end

    if not db.longestGame or session.step > db.longestGame.rolls then
        db.longestGame = { rolls = session.step, opponent = opponent, at = now }
    end

    for _, r in ipairs(session.rolls) do
        if Util.SameName(r.roller, me) and r.value >= 2 and not r.resync then
            local cc = db.closestCall
            if not cc or r.value < cc.value or (r.value == cc.value and r.max > cc.max) then
                db.closestCall = { value = r.value, max = r.max, opponent = opponent, at = now }
            end
        end
    end

    local key = opponent:lower()
    local o = db.opponents[key] or { name = opponent, wins = 0, losses = 0 }
    if won then o.wins = o.wins + 1 else o.losses = o.losses + 1 end
    o.last = now
    db.opponents[key] = o

    table.insert(db.history, 1, {
        id = session.id, opponent = opponent, won = won, limit = session.limit,
        rolls = session.step, verified = verified, at = now,
    })
    while #db.history > HISTORY_MAX do table.remove(db.history) end
    return true, won
end

-- Opponents ranked by your wins against them, then fewest losses, then name.
function Stats:Leaderboard(n)
    local list = {}
    for _, o in pairs(self.db.opponents) do list[#list + 1] = o end
    table.sort(list, function(a, b)
        if a.wins ~= b.wins then return a.wins > b.wins end
        if a.losses ~= b.losses then return a.losses < b.losses end
        return a.name:lower() < b.name:lower()
    end)
    if n then
        while #list > n do table.remove(list) end
    end
    return list
end

function Stats:SummaryLines()
    local d = self.db
    local lines = {}
    lines[#lines + 1] = string.format("Games: %d   Wins: %d   Losses: %d", d.games, d.wins, d.losses)
    local streak = "-"
    if d.streak > 0 then streak = d.streak .. " win(s)" elseif d.streak < 0 then streak = -d.streak .. " loss(es)" end
    lines[#lines + 1] = "Current streak: " .. streak
    lines[#lines + 1] = string.format("Best win streak: %d   Worst losing streak: %d", d.bestWinStreak, d.worstLossStreak)
    if d.longestGame then
        lines[#lines + 1] = string.format("Longest game: %d rolls vs %s", d.longestGame.rolls, Util.ShortName(d.longestGame.opponent))
    end
    if d.closestCall then
        lines[#lines + 1] = string.format("Closest call: survived with %d (1-%d) vs %s",
            d.closestCall.value, d.closestCall.max, Util.ShortName(d.closestCall.opponent))
    end
    if d.unverifiedGames > 0 then
        lines[#lines + 1] = string.format("%d game(s) included rolls that could not be verified.", d.unverifiedGames)
    end
    return lines
end

function Stats:LeaderboardLines(n)
    local lines = {}
    for i, o in ipairs(self:Leaderboard(n or 10)) do
        lines[#lines + 1] = string.format("%d. %s - %dW / %dL", i, Util.ShortName(o.name), o.wins, o.losses)
    end
    return lines
end

-- One Blackjack round you played, recorded once per `key` (table and round id). `result` is "win", "lose" or "push".
function Stats:RecordBlackjack(key, result, natural, bust, now)
    local bj = self.db.blackjack
    if result ~= "win" and result ~= "lose" and result ~= "push" then return false, "invalid" end
    for _, k in ipairs(bj.recent) do
        if k == key then return false, "duplicate" end
    end
    table.insert(bj.recent, 1, key)
    while #bj.recent > BLACKJACK_RECENT do table.remove(bj.recent) end
    bj.rounds = bj.rounds + 1
    if result == "win" then bj.wins = bj.wins + 1 elseif result == "lose" then bj.losses = bj.losses + 1 else bj.pushes = bj.pushes + 1 end
    if natural then bj.naturals = bj.naturals + 1 end
    if bust then bj.busts = bj.busts + 1 end
    bj.last = now
    return true
end

function Stats:BlackjackLines()
    local bj = self.db.blackjack
    if bj.rounds == 0 then return { "Blackjack: no rounds yet." } end
    return {
        string.format("Blackjack rounds: %d   Wins: %d   Losses: %d   Pushes: %d", bj.rounds, bj.wins, bj.losses, bj.pushes),
        string.format("Naturals: %d   Busts: %d", bj.naturals, bj.busts),
    }
end
