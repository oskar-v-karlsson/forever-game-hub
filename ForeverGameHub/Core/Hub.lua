local _, ns = ...
local Util = ns.Util

-- The game hub: a registry of games plus shared dispatch of system rolls,
-- addon messages and ticks. Future games plug in with Hub:RegisterGame.
local Hub = { games = {}, order = {} }
ns.Hub = Hub

--[[ Game definition contract (all callbacks optional except id/name):
    id            short alphanumeric id used on the wire (max 6 chars, e.g. "DR")
    name          display name
    description   one-line description
    :OnMessage(msg, sender, channel)   decoded addon message for this game
    :OnSystemRoll(name, value, min, max)  a Blizzard /roll result seen by this client
    :OnTick(now)                        called about twice a second
    :OnShutdown(now)                    logout or /reload (in-memory state is about to be lost)
    :CreatePanel(parent) -> frame       hub pane; frame:Refresh() is called when shown
]]
function Hub:RegisterGame(def)
    assert(type(def) == "table", "game definition must be a table")
    assert(type(def.id) == "string" and def.id:match("^%w+$") and #def.id <= 6, "game id must be 1-6 alphanumeric characters")
    assert(not self.games[def.id], "game id already registered: " .. tostring(def.id))
    assert(type(def.name) == "string" and def.name ~= "", "game needs a name")
    self.games[def.id] = def
    self.order[#self.order + 1] = def
    ns.Comm:RegisterHandler(def.id, function(msg, sender, channel)
        if def.OnMessage then def:OnMessage(msg, sender, channel) end
    end)
    ns.Fire("GAME_REGISTERED", def)
    return def
end

function Hub:GetGame(id) return self.games[id] end
function Hub:GetGames() return self.order end

function Hub:OnSystemRoll(name, value, lo, hi)
    for _, def in ipairs(self.order) do
        if def.OnSystemRoll then def:OnSystemRoll(name, value, lo, hi) end
    end
end

-- Entry point for CHAT_MSG_SYSTEM text.
function Hub:HandleSystemMessage(msg)
    if ns.IsSecret(msg) then
        if not ns.rollsHidden then
            ns.rollsHidden = true
            ns.Print("The game is hiding system messages here, so /roll results can't be verified. Games will rely on unverified addon reports.")
        end
        return
    end
    if not ns.rollParser then ns.rollParser = ns.RollParser.New(_G.RANDOM_ROLL_RESULT) end
    local name, value, lo, hi = ns.rollParser(msg)
    if not name then return end
    ns.lastRollMessage = msg
    name = Util.NormalizeName(ns.Comm.CanonicalName(name), ns.PlayerRealm())
    ns.lastRollName = name
    if name then self:OnSystemRoll(name, value, lo, hi) end
end

function Hub:Tick(now)
    for _, def in ipairs(self.order) do
        if def.OnTick then def:OnTick(now) end
    end
end

function Hub:Shutdown(now)
    for _, def in ipairs(self.order) do
        if def.OnShutdown then def:OnShutdown(now) end
    end
end

-- `saved` is account-wide (settings, frame positions); `charSaved` is per character (stats).
function ns.InitDB(saved, charSaved)
    saved = type(saved) == "table" and saved or {}
    charSaved = type(charSaved) == "table" and charSaved or {}
    saved.stats = nil -- pre-release builds kept stats account-wide; they can't be attributed to a character
    charSaved.stats = charSaved.stats or {}
    if type(charSaved.wagers) ~= "table" then charSaved.wagers = {} end
    ns.db, ns.charDb = saved, charSaved
    ns.Settings.Init(saved)
    ns.stats = ns.Stats.New(charSaved.stats)
    ns.ledger = ns.Ledger.New(charSaved.wagers)
    return saved, charSaved
end
