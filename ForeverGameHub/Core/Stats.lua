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

function Stats.New(db)
    for k, v in pairs(defaults()) do
        if db[k] == nil then db[k] = v end
    end
    return setmetatable({ db = db }, Stats)
end

function Stats:Reset()
    local db = self.db
    for k in pairs(db) do db[k] = nil end
    for k, v in pairs(defaults()) do db[k] = v end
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
