-- Pure presentation helpers used by the duel card and effects.
local H = ...

local ns = {}
assert(loadfile(H.ROOT .. "UI/Style.lua"))("ForeverGameHub", ns)
local Style = ns.Style

local function near(actual, expected, msg)
    H.ok(math.abs(actual - expected) < 0.001, string.format("%s: expected %.3f, got %.3f", msg, expected, actual))
end

H.test("danger color is green at the start, yellow halfway on a log scale and red at 1", function()
    local r, g, b = Style.DangerColor(1000, 1000)
    near(r, Style.GREEN[1], "start r"); near(g, Style.GREEN[2], "start g"); near(b, Style.GREEN[3], "start b")
    r, g, b = Style.DangerColor(5000, 1000) -- above the limit clamps to green
    near(g, Style.GREEN[2], "clamped g")
    r, g, b = Style.DangerColor(math.sqrt(1000), 1000) -- log-scale midpoint
    near(r, Style.YELLOW[1], "mid r"); near(g, Style.YELLOW[2], "mid g"); near(b, Style.YELLOW[3], "mid b")
    r, g, b = Style.DangerColor(1, 1000)
    near(r, Style.RED[1], "end r"); near(g, Style.RED[2], "end g"); near(b, Style.RED[3], "end b")
    r, g = Style.DangerColor(500, 1000)
    H.ok(r < 0.5 and g > 0.8, "500/1000 is still mostly green")
    r, g = Style.DangerColor(2, 1000)
    H.ok(r == 1 and g < 0.4, "2/1000 is red")
    H.eq(Style.Remaining(nil, 1000), 0)
    H.eq(Style.Remaining(10, 1), 0, "a limit of 1 doesn't divide by zero")
end)

H.test("low-roll trigger fires at 10 or less, or 5% of the range or less", function()
    H.ok(Style.IsLowRoll(10, 1000))
    H.ok(not Style.IsLowRoll(11, 100))
    H.ok(Style.IsLowRoll(50, 1000), "exactly 5%")
    H.ok(not Style.IsLowRoll(51, 1000))
    H.ok(Style.IsLowRoll(5000, 100000))
    H.ok(not Style.IsLowRoll(5001, 100000))
    H.ok(Style.IsLowRoll(1, 2))
    H.ok(not Style.IsLowRoll(nil, 100))
    H.ok(not Style.IsLowRoll(0, 100))
end)

H.test("roll history chain keeps the start and the latest rolls and marks unverified rolls", function()
    local function rolls(...)
        local list = {}
        for i, v in ipairs({ ... }) do list[i] = { value = v, source = "system" } end
        return list
    end
    H.eq(Style.FormatChain(1000, rolls(523, 88, 12, 1), 7, true), "1000 > 523 > 88 > 12 > 1")
    H.eq(Style.FormatChain(1000, {}, 7, true), "1000")
    local long = rolls(900000, 800000, 700000, 600000, 500000, 400000, 300000, 200000, 100000, 5)
    H.eq(Style.FormatChain(999999, long, 7, true), "999999 > ... > 400000 > 300000 > 200000 > 100000 > 5")
    local list = rolls(500, 20)
    list[2].source = "report"
    H.eq(Style.FormatChain(1000, list, 7, true), "1000 > 500 > 20*")
    local colored = Style.FormatChain(1000, rolls(1), 7)
    H.ok(colored:find("|cff33d940", 1, true) and colored:find("|cffff261a1|r", 1, true), "colored by danger")
    H.eq(Style.FormatChain(nil, {}), "")
end)

H.test("count-down eases from the old max to the rolled value", function()
    H.eq(Style.Countdown(1000, 88, 0), 1000)
    H.eq(Style.Countdown(1000, 88, 1), 88)
    H.eq(Style.Countdown(1000, 88, 2), 88)
    local mid = Style.Countdown(1000, 88, 0.5)
    H.ok(mid < 1000 and mid > 88 and mid < 544, "eased past the halfway point")
end)
