local H = ...
local ns = H.NewClient("Alice")
local Session = ns.DeathRollSession

local A, B, C = "Alice-Realm", "Bob-Realm", "Cara-Realm"
local n = 0

local function game(host, guest, limit, rolls)
    n = n + 1
    local s = assert(Session.New({ id = "g" .. n, host = host, guest = guest, limit = limit, now = 0, status = "active" }))
    for i, r in ipairs(rolls) do
        assert(s:ApplyRoll(s:CurrentRoller(), r, 1, s.max, "system", i) == "applied")
    end
    assert(s.status == "finished")
    return s
end

H.test("records wins, losses, streaks and opponents", function()
    local stats = ns.Stats.New({})
    H.ok(stats:Record(game(A, B, 100, { 50, 1 }), A, 1)) -- Bob rolls 1: Alice wins
    H.ok(stats:Record(game(A, B, 100, { 50, 20, 1 }), A, 2)) -- Alice rolls 1
    H.ok(stats:Record(game(A, C, 100, { 1 }), A, 3))
    H.ok(stats:Record(game(C, A, 100, { 1 }), A, 4)) -- Cara rolls 1: Alice wins
    local d = stats.db
    H.eq(d.games, 4)
    H.eq(d.wins, 2)
    H.eq(d.losses, 2)
    H.eq(d.streak, 1)
    H.eq(d.worstLossStreak, 2)
    H.eq(d.bestWinStreak, 1)
    H.eq(d.opponents["bob-realm"].wins, 1)
    H.eq(d.opponents["bob-realm"].losses, 1)
    H.eq(d.history[1].opponent, C)
end)

H.test("recording is idempotent per game", function()
    local stats = ns.Stats.New({})
    local s = game(A, B, 100, { 1 })
    H.ok(stats:Record(s, A, 1))
    local ok, reason = stats:Record(s, A, 2)
    H.eq(ok, false)
    H.eq(reason, "duplicate")
    H.eq(stats.db.games, 1)
end)

H.test("ignores unfinished games and non-participants", function()
    local stats = ns.Stats.New({})
    local open = assert(Session.New({ id = "o", host = A, guest = B, limit = 10, status = "active" }))
    H.eq(select(2, stats:Record(open, A, 1)), "not_finished")
    H.eq(select(2, stats:Record(game(A, B, 100, { 1 }), C, 1)), "not_participant")
end)

H.test("tracks the longest game and the closest call", function()
    local stats = ns.Stats.New({})
    stats:Record(game(A, B, 1000, { 500, 200, 3, 2, 1 }), A, 1)
    H.eq(stats.db.longestGame.rolls, 5)
    -- Alice rolled 500, 3, 1 -> closest survived roll is 3 (from 1-200).
    H.eq(stats.db.closestCall.value, 3)
    H.eq(stats.db.closestCall.max, 200)
    stats:Record(game(A, B, 100, { 1 }), A, 2)
    H.eq(stats.db.longestGame.rolls, 5)
end)

H.test("counts games with unverified rolls", function()
    local stats = ns.Stats.New({})
    local s = assert(Session.New({ id = "u", host = A, guest = B, limit = 100, status = "active" }))
    s:ApplyRoll(A, 1, 1, 100, "peer", 1)
    stats:Record(s, A, 1)
    H.eq(stats.db.unverifiedGames, 1)
    H.ok(H.contains(stats:SummaryLines(), "could not be verified"))
end)

H.test("leaderboard sorts by wins then fewest losses", function()
    local stats = ns.Stats.New({})
    stats:Record(game(A, B, 100, { 50, 1 }), A, 1) -- beat Bob
    stats:Record(game(A, C, 100, { 50, 1 }), A, 2) -- beat Cara
    stats:Record(game(A, C, 100, { 50, 1 }), A, 3) -- beat Cara
    stats:Record(game(A, B, 100, { 1 }), A, 4) -- lost to Bob
    local lb = stats:Leaderboard()
    H.eq(lb[1].name, C)
    H.eq(lb[2].name, B)
    H.eq(stats:LeaderboardLines(1)[1], "1. Cara - 2W / 0L")
end)

H.test("reset wipes stats in place", function()
    local db = {}
    local stats = ns.Stats.New(db)
    stats:Record(game(A, B, 100, { 1 }), A, 1)
    stats:Reset()
    H.eq(db.games, 0)
    H.eq(#db.history, 0)
end)

H.test("stats are stored per character and reset only that character", function()
    local account = { stats = { wins = 9 } }
    local ns1 = H.NewClient("Alice")
    local saved, char1 = ns1.InitDB(account, {})
    H.eq(saved.stats, nil, "legacy account-wide stats are not reused")
    H.eq(ns1.stats.db.wins, 0)
    ns1.stats.db.wins = 3
    local ns2 = H.NewClient("Alt")
    local _, char2 = ns2.InitDB(account, { stats = { wins = 2 } })
    H.eq(ns2.stats.db.wins, 2)
    ns2.stats:Reset()
    H.eq(char2.stats.wins, 0)
    H.eq(char1.stats.wins, 3, "other characters are untouched")
end)
