local _, ns = ...

-- Pure presentation helpers (no frames), shared by the duel card, effects and the hub.
local Style = {}
ns.Style = Style

Style.GREEN = { 0.2, 0.85, 0.25 }
Style.YELLOW = { 1, 0.85, 0.1 }
Style.RED = { 1, 0.15, 0.1 }

-- A roll this low shakes the card and flashes the screen: 10 or less, or 5% of the range or less.
Style.LOW_ROLL_ABS = 10
Style.LOW_ROLL_FRACTION = 0.05

local function lerp(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
end

-- How much of the starting range is left, on a log scale: 1 at the start, 0 at a max of 1.
function Style.Remaining(max, limit)
    max, limit = tonumber(max), tonumber(limit)
    if not max or not limit or limit <= 1 or max <= 1 then return 0 end
    if max >= limit then return 1 end
    return math.log(max) / math.log(limit)
end

-- Green at the starting max, yellow halfway (log scale), red at 1. Returns r, g, b.
function Style.DangerColor(max, limit)
    local t = Style.Remaining(max, limit)
    local c
    if t >= 0.5 then
        c = lerp(Style.YELLOW, Style.GREEN, (t - 0.5) * 2)
    else
        c = lerp(Style.RED, Style.YELLOW, t * 2)
    end
    return c[1], c[2], c[3]
end

function Style.Hex(r, g, b)
    local function byte(v) return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5) end
    return string.format("%02x%02x%02x", byte(r), byte(g), byte(b))
end

function Style.Colorize(text, r, g, b)
    return "|cff" .. Style.Hex(r, g, b) .. tostring(text) .. "|r"
end

function Style.IsLowRoll(value, max)
    value, max = tonumber(value), tonumber(max)
    if not value or not max or value < 1 then return false end
    return value <= Style.LOW_ROLL_ABS or value <= max * Style.LOW_ROLL_FRACTION
end

Style.ARROW = " > "
Style.GAP = "..."

-- The game as a chain of numbers: "1000 > 523 > 88 > 12 > 1". With more than `maxItems` numbers the
-- start is kept and the middle is replaced by "...". Unverified rolls get a "*". Colored unless `plain`.
function Style.FormatChain(limit, rolls, maxItems, plain)
    limit = tonumber(limit)
    if not limit then return "" end
    maxItems = math.max(3, maxItems or 7)
    local items = { { value = limit } }
    for _, r in ipairs(rolls or {}) do
        items[#items + 1] = { value = r.value, unverified = r.source ~= "system" }
    end
    local shown = items
    if #items > maxItems then
        shown = { items[1], { gap = true } }
        for i = #items - maxItems + 3, #items do shown[#shown + 1] = items[i] end
    end
    local parts = {}
    for i, item in ipairs(shown) do
        local text
        if item.gap then
            text = plain and Style.GAP or Style.Colorize(Style.GAP, 0.6, 0.6, 0.6)
        else
            text = tostring(item.value) .. (item.unverified and "*" or "")
            if not plain then text = Style.Colorize(text, Style.DangerColor(item.value, limit)) end
        end
        parts[i] = text
    end
    return table.concat(parts, Style.ARROW)
end

-- Count-down animation: the number shown `progress` (0..1) of the way from `from` to `to`, eased out.
function Style.Countdown(from, to, progress)
    from, to = tonumber(from) or 0, tonumber(to) or 0
    local p = math.max(0, math.min(1, tonumber(progress) or 1))
    local eased = 1 - (1 - p) ^ 3
    local v = from + (to - from) * eased
    if p >= 1 then return to end
    return to < from and math.ceil(v) or math.floor(v)
end
