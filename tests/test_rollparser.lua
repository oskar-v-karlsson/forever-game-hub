local H = ...
local ns = H.NewClient("Alice")
local RollParser = ns.RollParser

H.test("parses the English roll message", function()
    local parse = RollParser.New(nil)
    local name, roll, lo, hi = parse("Alice rolls 42 (1-100)")
    H.eq(name, "Alice")
    H.eq(roll, 42)
    H.eq(lo, 1)
    H.eq(hi, 100)
end)

H.test("parses cross-realm names", function()
    local name = RollParser.New(nil)("Bob-Argent Dawn rolls 7 (1-10)")
    H.eq(name, "Bob-Argent Dawn")
end)

H.test("ignores unrelated or impossible system messages", function()
    local parse = RollParser.New(nil)
    H.eq(parse("Alice has come online."), nil)
    H.eq(parse("Alice rolls 101 (1-100)"), nil)
    H.eq(parse("Alice rolls 5 (1-100) extra"), nil)
    H.eq(parse(nil), nil)
end)

H.test("supports localized formats with reordered arguments", function()
    -- A hypothetical locale that puts the range first and the name last.
    local parse = RollParser.New("(%3$d-%4$d): %2$d gewürfelt von %1$s")
    local name, roll, lo, hi = parse("(1-50): 17 gewürfelt von Jürgen")
    H.eq(name, "Jürgen")
    H.eq(roll, 17)
    H.eq(lo, 1)
    H.eq(hi, 50)
end)

H.test("escapes pattern characters in the format", function()
    local parse = RollParser.New("%s würfelt. Ergebnis: %d (%d-%d)")
    H.eq(select(2, parse("Hans würfelt. Ergebnis: 3 (1-6)")), 3)
    H.eq(parse("Hans würfeltX Ergebnis: 3 (1-6)"), nil)
end)
