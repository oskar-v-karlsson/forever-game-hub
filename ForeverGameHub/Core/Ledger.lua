local _, ns = ...
local Util = ns.Util

-- Per-character record of settled wagers: who owes whom. Honour-based; the addon never moves gold.
local Ledger = {}
Ledger.__index = Ledger
ns.Ledger = Ledger

Ledger.MAX_WAGER = 9999999 -- the gold cap
local SETTLED_MAX = 50

function Util.Gold(n) return string.format("%dg", tonumber(n) or 0) end

-- "50g", "50", 50 -> 50; nil/"" -> 0. Returns nil, err for anything that isn't a whole number of gold.
function Ledger.ParseWager(v)
    if v == nil then return 0 end
    local text = Util.Trim(tostring(v)):lower():gsub("g$", "")
    if text == "" then return 0 end
    local n = text:match("^%d+$") and Util.ToInt(text, 0, Ledger.MAX_WAGER)
    if not n then
        return nil, string.format("\"%s\" isn't a valid wager. Use a whole number of gold, e.g. 50g.", tostring(v))
    end
    return n
end

function Ledger.New(db)
    if type(db.entries) ~= "table" then db.entries = {} end
    return setmetatable({ db = db }, Ledger)
end

--[[ entry = { chain, step, game, kind, opponent, amount, dir = "owe" | "owed" | "none", at, verified }
    One entry per double-or-nothing chain: a later game in the chain replaces an earlier one (debts aren't summed).
    Blackjack (kind = "BJ") uses one chain per round, debtor and creditor (step 1), so a replayed round is a duplicate. ]]
function Ledger:Record(e)
    if type(e) ~= "table" or not e.chain or not e.opponent then return false, "invalid" end
    local entries = self.db.entries
    for i, old in ipairs(entries) do
        if old.chain == e.chain then
            if (old.step or 1) >= (e.step or 1) then return false, "duplicate" end
            table.remove(entries, i)
            break
        end
    end
    e.amount = tonumber(e.amount) or 0
    e.paid = e.amount <= 0 or e.dir == "none"
    table.insert(entries, 1, e)
    local settled = 0
    for i = #entries, 1, -1 do
        if entries[i].paid then
            settled = settled + 1
            if settled > SETTLED_MAX then table.remove(entries, i) end
        end
    end
    return true
end

function Ledger:Open()
    local list = {}
    for _, e in ipairs(self.db.entries) do
        if not e.paid then list[#list + 1] = e end
    end
    return list
end

function Ledger:Settled()
    local list = {}
    for _, e in ipairs(self.db.entries) do
        if e.paid then list[#list + 1] = e end
    end
    return list
end

-- Marks the n-th open entry (or the given entry) as paid.
function Ledger:MarkPaid(which, now)
    local e = type(which) == "table" and which or self:Open()[tonumber(which) or 0]
    if not e or e.paid then return nil, "No such open wager. Type /fgh wagers to list them." end
    e.paid, e.paidAt = true, now
    ns.Fire("WAGERS")
    return e
end

function Ledger:Find(chain)
    for _, e in ipairs(self.db.entries) do
        if e.chain == chain then return e end
    end
end

-- The most recent open debt you owe.
function Ledger:LatestDebt()
    for _, e in ipairs(self:Open()) do
        if e.dir == "owe" then return e end
    end
end

function Ledger.Describe(e)
    local who = Util.ShortName(e.opponent)
    local text
    if e.dir == "owe" then
        text = string.format("You owe %s %s", who, Util.Gold(e.amount))
    elseif e.dir == "owed" then
        text = string.format("%s owes you %s", who, Util.Gold(e.amount))
    else
        text = string.format("vs %s: debt cancelled by double or nothing", who)
    end
    if e.step and e.step > 1 then text = text .. string.format(" (double or nothing x%d)", e.step - 1) end
    if e.kind == "BJ" then text = text .. " (Blackjack)" end
    if e.verified == false then text = text .. " (unverified rolls)" end
    return text
end

function Ledger:Lines()
    local open = self:Open()
    if #open == 0 then return { "No open wagers." } end
    local lines = { "Open wagers (honour-based; settle by trade or mail):" }
    for i, e in ipairs(open) do lines[#lines + 1] = string.format("%d. %s", i, Ledger.Describe(e)) end
    lines[#lines + 1] = "/fgh paid <number> marks one as paid; /fgh pay opens a trade with who you owe."
    return lines
end
