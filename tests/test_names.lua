local H = ...

-- Forever character names have two words, e.g. "Percy Fawcett".

local function withGlobals(values, fn)
    local saved = {}
    for k, v in pairs(values) do saved[k] = { v = _G[k] } _G[k] = v end
    local ok, err = pcall(fn)
    for k, s in pairs(saved) do _G[k] = s.v end
    if not ok then error(err, 0) end
end

-- A party as the client's unit APIs report it; UnitInParty/UnitInRaid don't recognise the names.
local function partyGlobals(members)
    local byUnit = { player = members[1] }
    for i = 2, #members do byUnit["party" .. (i - 1)] = members[i] end
    return {
        IsInGroup = function() return true end,
        IsInRaid = function() return false end,
        GetNumSubgroupMembers = function() return #members - 1 end,
        GetUnitName = function(unit) return byUnit[unit] end,
        UnitName = function(unit) return byUnit[unit] end,
        UnitInParty = function() return false end,
        UnitInRaid = function() return nil end,
        GetNormalizedRealmName = function() return "Realm" end,
    }
end

H.test("name helpers keep two-word names and compare case-insensitively with or without realm", function()
    local ns = H.NewClient("Percy Fawcett")
    local U = ns.Util
    H.eq(ns.PlayerName(), "Percy Fawcett-Realm")
    H.eq(U.NormalizeName("Percy Fawcett", "Realm"), "Percy Fawcett-Realm")
    H.eq(U.NormalizeName("  Percy   Fawcett-Other Realm ", "Realm"), "Percy Fawcett-OtherRealm")
    H.eq(U.ShortName("Percy Fawcett-Realm"), "Percy Fawcett")
    H.eq(U.CapitalizeName("percy fawcett"), "Percy Fawcett")
    H.eq(U.CapitalizeName("PERCY fAWCETT-Other"), "Percy Fawcett-Other")
    H.ok(U.SameName("percy fawcett", "Percy Fawcett-Realm"))
    H.ok(U.SameName("PERCY FAWCETT-realm", "Percy Fawcett"))
    H.ok(not U.SameName("Percy Fawcett-Other", "Percy Fawcett"))
    H.ok(not U.SameName("Percy", "Percy Fawcett"))
    H.ok(U.SameRealm("Other Realm", "OtherRealm"))
end)

H.test("protocol and roll parser carry two-word names", function()
    local ns = H.NewClient("Percy Fawcett")
    local msg = ns.Protocol.Decode(assert(ns.Protocol.Encode("DR", "INV", "id1", "Percy Fawcett-Realm", "Mary Jane-Realm")))
    H.eq(msg.args[2], "Percy Fawcett-Realm")
    H.eq(msg.args[3], "Mary Jane-Realm")
    local name, roll, lo, hi = ns.RollParser.New("%s rolls %d (%d-%d)")("Percy Fawcett rolls 42 (1-100)")
    H.eq(name, "Percy Fawcett")
    H.eq(roll, 42)
    H.eq(lo, 1)
    H.eq(hi, 100)
end)

H.test("full game between two-word names, challenged by target, with a spectator", function()
    local net = H.NewNetwork()
    local percy, mary, ada = net:Add("Percy Fawcett"), net:Add("Mary Jane"), net:Add("Ada Lovelace")
    percy.TargetName = function() return "Mary Jane" end
    percy.Slash.Handle("dr 100")
    local s = assert(percy.DeathRoll:MyGame(), "challenge created")
    H.eq(s.guest, "Mary Jane-Realm", "target name kept exactly")
    net:Deliver()
    H.ok(H.contains(mary.printed, "Percy Fawcett challenges you"))
    H.eq(ada.DeathRoll.sessions[s.id].role, "spectator")

    mary.Slash.Handle("accept")
    net:Deliver()
    local function agree(status, step, max)
        for _, c in ipairs({ percy, mary, ada }) do
            local cs = c.DeathRoll.sessions[s.id]
            H.eq(cs.status, status, c.PlayerName() .. " status")
            H.eq(cs.step, step, c.PlayerName() .. " step")
            H.eq(cs.max, max, c.PlayerName() .. " max")
        end
    end
    agree("active", 0, 100)
    net:Roll("Percy Fawcett", 60, 100)
    net:Deliver()
    agree("active", 1, 60)
    net:Roll("Mary Jane", 7, 60)
    net:Deliver()
    agree("active", 2, 7)
    net:Roll("Percy Fawcett", 1, 7)
    net:Deliver()
    for _, c in ipairs({ percy, mary, ada }) do
        local cs = c.DeathRoll.sessions[s.id]
        H.eq(cs.status, "finished")
        H.eq(cs.winner, "Mary Jane-Realm")
        H.eq(cs.loser, "Percy Fawcett-Realm")
        H.ok(cs:IsVerified(), c.PlayerName() .. " saw every roll")
    end
    H.eq(mary.stats.db.wins, 1)
    H.eq(percy.stats.db.losses, 1)
    H.eq(percy.stats.db.opponents["mary jane-realm"].name, "Mary Jane-Realm")
    H.eq(ada.stats.db.games, 0)
end)

H.test("a typed two-word name is capitalized per word and reaches the player", function()
    local net = H.NewNetwork()
    local percy, mary = net:Add("Percy Fawcett"), net:Add("Mary Jane")
    mary.Slash.Handle("dr percy fawcett 1000")
    local s = assert(mary.DeathRoll:MyGame(), "challenge created")
    H.eq(s.guest, "Percy Fawcett-Realm")
    H.eq(s.limit, 1000)
    net:Deliver()
    H.ok(H.contains(percy.printed, "Mary Jane challenges you"))
    H.ok(percy.DeathRoll:Accept())
end)

H.test("a typed name resolves to the group member's exact name", function()
    local ns = H.NewClient("Percy Fawcett")
    function ns.Comm:Send() return true end
    withGlobals(partyGlobals({ "Percy Fawcett", "Mary McJane" }), function()
        H.ok(ns.Comm.InMyGroup("mary mcjane"), "found by walking the group units")
        H.ok(ns.Comm.InMyGroup("Mary McJane-Realm"))
        H.ok(not ns.Comm.InMyGroup("Mary McJane-Other"))
        H.eq(ns.Comm.FindGroupMember("MARY MCJANE"), "Mary McJane")
        local s = assert(ns.DeathRoll:Challenge("mary mcjane", 50))
        H.eq(s.guest, "Mary McJane-Realm", "client casing kept, not re-capitalized")
    end)
    ns.DeathRoll:Cancel()
    local s = assert(ns.DeathRoll:Challenge("mary mcjane", 50))
    H.eq(s.guest, "Mary Mcjane-Realm", "unknown typed names are capitalized per word")
end)

H.test("dr reads all words as the name and a trailing number as the limit", function()
    local net = H.NewNetwork()
    local percy = net:Add("Percy Fawcett")
    net:Add("Mary Jane")
    percy.Settings.Set("defaultLimit", 300)
    percy.Slash.Handle("dr Mary Jane")
    local s = percy.DeathRoll:MyGame()
    H.eq(s.guest, "Mary Jane-Realm")
    H.eq(s.limit, 300)
    percy.Slash.Handle("cancel")

    percy.Slash.Handle("challenge Mary Jane 10.5")
    H.eq(percy.DeathRoll:MyGame(), nil)
    H.ok(H.contains(percy.printed, '"10.5" isn\'t a valid starting number'))
    percy.Slash.Handle("dr Mary Jane 1k")
    H.ok(H.contains(percy.printed, '"1k" isn\'t a valid starting number'))
    percy.Slash.Handle("dr Mary Jane 0")
    H.ok(H.contains(percy.printed, "whole number from"))
    H.eq(percy.DeathRoll:MyGame(), nil)

    percy.Slash.Handle("manual Mary Jane 77")
    H.eq(percy.DeathRoll:MyGame().manual, true)
    H.eq(percy.DeathRoll:MyGame().limit, 77)
    percy.Slash.Handle("cancel")

    percy.TargetName = function() return "Mary Jane" end
    percy.Slash.Handle("dr")
    H.eq(percy.DeathRoll:MyGame().guest, "Mary Jane-Realm")
end)

H.test("debug names prints the raw client values quoted", function()
    local ns = H.NewClient("Percy Fawcett")
    local g = partyGlobals({ "Percy Fawcett", "Mary Jane" })
    g.GetUnitName = function(unit) return ({ target = "Mary Jane", player = "Percy Fawcett", party1 = "Mary Jane" })[unit] end
    withGlobals(g, function()
        ns.Slash.Handle("debug names")
    end)
    H.ok(H.contains(ns.printed, 'UnitName("player") = "Percy Fawcett", nil'))
    H.ok(H.contains(ns.printed, 'GetNormalizedRealmName() = "Realm"'))
    H.ok(H.contains(ns.printed, 'GetUnitName("target", true) = "Mary Jane"'))
    H.ok(H.contains(ns.printed, 'party1: GetUnitName = "Mary Jane", UnitName = "Mary Jane", nil'))
    ns.printed = {}
    ns.Slash.Handle("status")
    H.ok(H.contains(ns.printed, "Names as the client reports them:"))
    H.ok(H.contains(ns.printed, "Group: not in a group"))
end)
