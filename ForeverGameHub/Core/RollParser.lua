local _, ns = ...

-- Parses Blizzard's system roll message using the client's own localized format string
-- (RANDOM_ROLL_RESULT), so it is not tied to English text.
local RollParser = {}
ns.RollParser = RollParser

RollParser.DEFAULT_FORMAT = "%s rolls %d (%d-%d)"

local MAGIC = "[%^%$%(%)%%%.%[%]%*%+%-%?]"

-- Converts a printf-style format ("%s", "%d", "%1$s" ...) into a Lua pattern
-- plus the argument position of each capture.
function RollParser.Compile(fmt)
    local parts, order = { "^" }, {}
    local i, seq = 1, 0
    while i <= #fmt do
        local s, e, pos, spec = fmt:find("^%%(%d+)%$([sd])", i)
        if not s then
            s, e, spec = fmt:find("^%%([sd])", i)
            if s then
                seq = seq + 1
                pos = seq
            end
        end
        if s then
            order[#order + 1] = tonumber(pos)
            parts[#parts + 1] = spec == "s" and "(.+)" or "(%d+)"
            i = e + 1
        elseif fmt:sub(i, i + 1) == "%%" then
            parts[#parts + 1] = "%%"
            i = i + 2
        else
            parts[#parts + 1] = (fmt:sub(i, i):gsub(MAGIC, "%%%0"))
            i = i + 1
        end
    end
    parts[#parts + 1] = "$"
    return table.concat(parts), order
end

-- Returns a function(message) -> name, roll, min, max (or nil when not a roll message).
function RollParser.New(fmt)
    if type(fmt) ~= "string" or fmt == "" then fmt = RollParser.DEFAULT_FORMAT end
    local pattern, order = RollParser.Compile(fmt)
    return function(msg)
        if type(msg) ~= "string" then return nil end
        local caps = { msg:match(pattern) }
        if #caps ~= #order or #order < 4 then return nil end
        local vals = {}
        for k, pos in ipairs(order) do vals[pos] = caps[k] end
        local name = vals[1]
        local roll, lo, hi = tonumber(vals[2]), tonumber(vals[3]), tonumber(vals[4])
        if not (name and roll and lo and hi) or roll < lo or roll > hi then return nil end
        return name, roll, lo, hi
    end
end
