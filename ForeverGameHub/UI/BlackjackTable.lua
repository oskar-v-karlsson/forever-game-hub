local _, ns = ...
local Util, Settings, Style = ns.Util, ns.Settings, ns.Style
local BJ, Rules = ns.Blackjack, ns.BlackjackRules

-- The Blackjack table popup: dealer, five seats, stake and deck check, and the player's buttons.
-- It only shows state; every action goes through ns.Blackjack. Separate from the Death Roll duel card.
local Table = { WIDTH = 610, HEIGHT = 318, SEAT_W = 114, flips = {} }
ns.BlackjackUI = Table

local RED_SUIT = { h = true, d = true }
local DISCLAIMER = "Honour-based gold for friends and guildmates only: the addon never holds, moves or checks gold."

local function call(obj, method, ...)
    if obj and type(obj[method]) == "function" then return obj[method](obj, ...) end
end

local function text(parent, font, justify)
    local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    t:SetJustifyH(justify or "CENTER")
    return t
end

-- "As 10h" with red hearts and diamonds.
function Table.CardsMarkup(cards)
    local out = {}
    for i, e in ipairs(cards or {}) do
        local label = Rules.CardText(e.c)
        if RED_SUIT[Rules.Suit(e.c)] then label = Style.Colorize(label, 1, 0.35, 0.35) end
        out[i] = label
    end
    return table.concat(out, " ")
end

local function seatColumn(parent, i)
    local col = CreateFrame("Frame", nil, parent)
    col:SetSize(Table.SEAT_W - 6, 120)
    col:SetPoint("TOPLEFT", parent, "TOPLEFT", 12 + (i - 1) * Table.SEAT_W, -128)
    col.bg = col:CreateTexture(nil, "BACKGROUND")
    col.bg:SetAllPoints(col)
    call(col.bg, "SetColorTexture", 0.1, 0.25, 0.12, 0.6)
    col.seatNo = text(col, "GameFontDisableSmall")
    col.seatNo:SetPoint("TOP", col, "TOP", 0, -4)
    col.seatNo:SetText("Seat " .. i)
    col.name = text(col, "GameFontNormal")
    col.name:SetPoint("TOP", col.seatNo, "BOTTOM", 0, -2)
    col.name:SetWidth(Table.SEAT_W - 10)
    call(col.name, "SetWordWrap", false)
    col.cards = text(col, "GameFontHighlightLarge")
    col.cards:SetPoint("TOP", col.name, "BOTTOM", 0, -8)
    col.cards:SetWidth(Table.SEAT_W - 8)
    col.label = text(col, "GameFontHighlight")
    col.label:SetPoint("TOP", col.cards, "BOTTOM", 0, -6)
    col.result = text(col, "GameFontNormal")
    col.result:SetPoint("TOP", col.label, "BOTTOM", 0, -4)
    col.info = text(col, "GameFontDisableSmall")
    col.info:SetPoint("BOTTOM", col, "BOTTOM", 0, 4)
    return col
end

function Table:Build()
    local f = CreateFrame("Frame", "ForeverGameHubBlackjack", UIParent, "BackdropTemplate")
    f:SetSize(self.WIDTH, self.HEIGHT)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(frame)
        frame:StopMovingOrSizing()
        local point, _, relPoint, x, y = frame:GetPoint()
        if ns.db then ns.db.blackjackPos = { point, relPoint, x, y } end
    end)
    local pos = ns.db and ns.db.blackjackPos
    if pos then
        f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
    end
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.02, 0.12, 0.05, 0.93)
    end

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -3)
    close:SetScript("OnClick", function()
        local t = BJ.table
        Table.dismissedId = t and t.id
        f:Hide()
    end)
    f.closeButton = close

    f.title = text(f, "GameFontNormal", "LEFT")
    f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    f.stake = text(f, "GameFontHighlightSmall", "LEFT")
    f.stake:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -3)
    f.disclaimer = text(f, "GameFontDisableSmall", "LEFT")
    f.disclaimer:SetPoint("TOPLEFT", f.stake, "BOTTOMLEFT", 0, -2)
    f.disclaimer:SetWidth(self.WIDTH - 24)
    f.disclaimer:SetText(DISCLAIMER)

    f.dealerLabel = text(f, "GameFontNormal")
    f.dealerLabel:SetPoint("TOP", f, "TOP", 0, -62)
    f.dealerLabel:SetText("Dealer")
    f.dealerCards = text(f, "GameFontHighlightLarge")
    f.dealerCards:SetPoint("TOP", f.dealerLabel, "BOTTOM", 0, -4)
    f.dealerTotal = text(f, "GameFontHighlight")
    f.dealerTotal:SetPoint("TOP", f.dealerCards, "BOTTOM", 0, -3)

    f.seats = {}
    for i = 1, BJ.MAX_SEATS do f.seats[i] = seatColumn(f, i) end

    f.status = text(f, "GameFontHighlightSmall", "LEFT")
    f.status:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -254)
    f.status:SetWidth(self.WIDTH - 24)
    f.deck = text(f, "GameFontDisableSmall", "LEFT")
    f.deck:SetPoint("TOPLEFT", f.status, "BOTTOMLEFT", 0, -2)
    f.deck:SetWidth(self.WIDTH - 24)

    local function button(label, w, onClick)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(w, 22)
        b:SetText(label)
        b:SetScript("OnClick", function()
            local ok, err = onClick()
            if not ok and err then ns.Print(err) end
            Table:Update()
        end)
        return b
    end
    f.joinButton = button("Join", 70, function()
        if BJ:MySeat() then return BJ:Leave() end
        return BJ:Join()
    end)
    f.joinButton:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    f.readyButton = button("Ready", 90, function()
        local t, seat = BJ.table, BJ:MySeat()
        return BJ:Ready(not (t and seat and t.seats[seat].ready))
    end)
    f.readyButton:SetPoint("LEFT", f.joinButton, "RIGHT", 6, 0)
    f.hitButton = button("Hit", 80, function() return BJ:Hit() end)
    f.hitButton:SetPoint("LEFT", f.readyButton, "RIGHT", 18, 0)
    f.standButton = button("Stand", 80, function() return BJ:Stand() end)
    f.standButton:SetPoint("LEFT", f.hitButton, "RIGHT", 6, 0)
    f.startButton = button("Start Round", 110, function() return BJ:StartRound() end)
    f.startButton:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)

    f.elapsed = 0
    f:SetScript("OnUpdate", function(frame, elapsed)
        frame.elapsed = frame.elapsed + (elapsed or 0)
        Table:AnimateFlips(elapsed or 0)
        if frame.elapsed >= 0.25 then
            frame.elapsed = 0
            Table:UpdateTimers()
        end
    end)
    f:Hide()
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, f:GetName()) end
    self.frame = f
    return f
end

-- Card flip: newly dealt cards fade in over a short moment (only with effects enabled).
function Table:Flip(fs)
    if not fs or not Settings.PresentationAllowed("effects") then return end
    self.flips[fs] = 0
    call(fs, "SetAlpha", 0.15)
end

function Table:AnimateFlips(elapsed)
    for fs, t in pairs(self.flips) do
        t = t + elapsed
        if t >= 0.35 then
            self.flips[fs] = nil
            call(fs, "SetAlpha", 1)
        else
            self.flips[fs] = t
            call(fs, "SetAlpha", 0.15 + 0.85 * t / 0.35)
        end
    end
end

local function secondsLeft(deadline)
    if not deadline then return nil end
    return math.max(0, math.ceil(deadline - ns.Now()))
end

function Table:UpdateTimers()
    local f, t = self.frame, BJ.table
    if not f or not t then return end
    local r = t.round
    for i, col in ipairs(f.seats) do
        local seat, hand = t.seats[i], r and r.hands[i]
        if hand and hand.status == "play" then
            col.info:SetText(string.format("%ds to act", secondsLeft(hand.deadline) or 0))
        elseif seat and not r then
            col.info:SetText(seat.ready and "|cff40ff40Ready|r" or "Not ready")
        elseif seat and r and not hand then
            col.info:SetText("Sitting out")
        else
            col.info:SetText("")
        end
    end
    if t.phase == "ready" and t.readyDeadline then
        f.status:SetText(string.format("Ready check: %ds left. Unready players sit this round out.", secondsLeft(t.readyDeadline)))
    end
end

local RESULT_COLOR = { win = { 0.25, 1, 0.3 }, lose = { 1, 0.3, 0.25 }, push = { 0.9, 0.9, 0.9 } }

local function updateSeat(col, t, i, round, player)
    local seat = t.seats[i]
    local hand = round and round.hands[i]
    local mine = seat and Util.SameName(seat.name, player)
    col.name:SetText(seat and Util.ShortName(seat.name) or "|cff888888Empty|r")
    call(col.bg, "SetColorTexture", mine and 0.2 or 0.1, mine and 0.35 or 0.25, mine and 0.15 or 0.12, 0.6)
    if hand then
        col.cards:SetText(Table.CardsMarkup(hand.cards))
        local label = BJ.HandLabel(hand.cards)
        if hand.status == "bust" then
            label = Style.Colorize(label, 1, 0.3, 0.25)
        elseif hand.reason == "t" then
            label = label .. " (timed out)"
        elseif hand.reason == "l" then
            label = label .. " (left)"
        elseif hand.status == "stand" then
            label = label .. " - stands"
        end
        col.label:SetText(label)
        local c = RESULT_COLOR[hand.result]
        col.result:SetText(c and Style.Colorize(BJ.ResultText(hand.result), c[1], c[2], c[3]) or "")
    else
        col.cards:SetText("")
        col.label:SetText("")
        col.result:SetText("")
    end
end

-- Popup visibility: your table (seated or hosting) always shows; others' only with the spectate setting.
function Table:ShouldShow(t)
    if not t or t.id == self.dismissedId then return false end
    if Settings.Get("hideInCombat") and ns.InCombat() then return false end
    return t.isHost or BJ:MySeat() ~= nil or Settings.Get("spectate")
end

function Table:ShowPopup()
    self.dismissedId = nil
    self:Update()
    return self.frame ~= nil and self.frame:IsShown() and true or false
end

function Table:Update()
    local t = BJ.table
    if not self:ShouldShow(t) then
        if self.frame then self.frame:Hide() end
        return
    end
    if not self.frame then self:Build() end
    local f, player = self.frame, ns.PlayerName()
    local r = t.round or t.last
    local live = t.round ~= nil

    f.title:SetText(string.format("Blackjack |cffaaaaaa- Host-dealt by %s|r", Util.ShortName(t.host)))
    local stake = live and t.round.stake or t.stake
    if stake > 0 then
        local players = r and #r.order or BJ:SeatedCount(t)
        f.stake:SetText(string.format("Stake: %s each (fixed). Losers pay their stake, split among the winners. %d player(s).",
            Util.Gold(stake), players))
    else
        f.stake:SetText("Free play: no gold at stake.")
    end
    f.disclaimer:SetShown(stake > 0)

    local dealer = r and r.dealer
    f.dealerCards:SetText(dealer and Table.CardsMarkup(dealer) or "")
    if dealer and #dealer > 0 then
        local total = BJ.HandLabel(dealer)
        f.dealerTotal:SetText(#dealer == 1 and ("Shows " .. total) or total)
    else
        f.dealerTotal:SetText("")
    end

    for i, col in ipairs(f.seats) do updateSeat(col, t, i, r, player) end

    local lines = {}
    if t.round then
        local hand = t.round.mine and t.round.hands[t.round.mine]
        if hand and hand.status == "play" then
            lines[1] = "Your move: Hit or Stand."
        elseif hand then
            lines[1] = "Waiting for the other players..."
        else
            lines[1] = string.format("Round %d in play.", t.round.id)
        end
    elseif t.phase == "ready" then
        lines[1] = "Ready check running."
    elseif t.last and t.last.void then
        lines[1] = string.format("Round %d was void (%s). Nobody owes anything.", t.last.id, BJ.VoidText(t.last.void))
    else
        lines[1] = t.isHost and "Between rounds. Seated players Ready up, then press Start Round." or "Between rounds. Join, then Ready to be dealt in."
    end
    if r and r.mine and r.ended and r.stake > 0 then
        lines[#lines + 1] = BJ.GoldBlocked(r) and ("No gold recorded: " .. BJ.GoldBlocked(r)) or Table.MyTransfers(r)
    elseif r and r.disputed then
        lines[#lines + 1] = "|cffff9933Disputed: " .. BJ.FlagText(r.disputed) .. ". No gold will be recorded.|r"
    end
    f.status:SetText(table.concat(lines, "  "))

    if r and r.fingerprint then
        local check
        if r.void then
            check = "void"
        elseif not r.ended then
            check = "revealed at the end of the round"
        elseif r.verified then
            check = "|cff40ff40verified|r"
        else
            check = "|cffff4040FAILED (" .. tostring(r.mismatch) .. ")|r"
        end
        f.deck:SetText(string.format("Deck fingerprint %s... Deck check: %s. Proves no card was swapped mid-round, not that the shuffle was fair.",
            r.fingerprint:sub(1, 10), check))
    else
        f.deck:SetText("Host-dealt: the host's addon shuffles and deals. The deck is checked against a fingerprint after each round.")
    end

    local seat = BJ:MySeat()
    local myHand = t.round and t.round.mine and t.round.hands[t.round.mine]
    f.joinButton:SetText(seat and "Leave" or "Join")
    f.joinButton:SetEnabled(seat ~= nil or (not t.round and BJ:SeatedCount(t) < BJ.MAX_SEATS))
    f.readyButton:SetShown(seat ~= nil)
    f.readyButton:SetText(seat and t.seats[seat].ready and "Unready" or "Ready")
    f.readyButton:SetEnabled(seat ~= nil and not t.round)
    local canAct = myHand ~= nil and myHand.status == "play"
    f.hitButton:SetShown(myHand ~= nil)
    f.standButton:SetShown(myHand ~= nil)
    f.hitButton:SetEnabled(canAct)
    f.standButton:SetEnabled(canAct)
    f.startButton:SetShown(t.isHost)
    f.startButton:SetEnabled(t.isHost and not t.round and t.phase == "open" and BJ:SeatedCount(t) > 0)
    self:UpdateTimers()
    f:Show()
end

-- "You owe Bob 5g, Cara 5g." / "Bob owes you 5g." / "No gold changes hands."
function Table.MyTransfers(r)
    local hand = r.hands[r.mine]
    local owe, owed = {}, {}
    for _, tr in ipairs(r.transfers or {}) do
        if Util.SameName(tr.from, hand.name) then owe[#owe + 1] = Util.ShortName(tr.to) .. " " .. Util.Gold(tr.amount) end
        if Util.SameName(tr.to, hand.name) then owed[#owed + 1] = Util.ShortName(tr.from) .. " " .. Util.Gold(tr.amount) end
    end
    if #owe > 0 then return "You owe " .. table.concat(owe, ", ") .. " (see Wagers)." end
    if #owed > 0 then return "Owed to you: " .. table.concat(owed, ", ") .. " (see Wagers)." end
    return "No gold changes hands for you."
end

-- Effects and sounds (shared settings) ----------------------------------------------------------------

local function onEvent(kind, t, extra)
    local player = ns.PlayerName()
    if not t then return Table:Update() end
    local seated = BJ:MySeat() ~= nil or t.isHost
    if kind == "deal" and t.round and t.round.mine then Table.dismissedId = nil end
    Table:Update()
    local f = Table.frame
    local watching = seated or Settings.Get("spectate")
    if not watching then return end
    local Effects = ns.Effects
    if kind == "deal" then
        Effects:Sound("card")
        if f and f:IsShown() then
            for _, col in ipairs(f.seats) do Table:Flip(col.cards) end
            Table:Flip(f.dealerCards)
        end
    elseif kind == "card" then
        Effects:Sound("card")
        if f and f.seats[extra] then Table:Flip(f.seats[extra].cards) end
    elseif kind == "bust" then
        local r = t.round
        local mine = r and r.mine == extra
        Effects:Sound("bust")
        if mine then
            Effects:Flash(1, 0.1, 0.1)
            Effects:Banner("BUST!", "Your hand went over 21", 1, 0.25, 0.2)
        end
    elseif kind == "natural" then
        local r = t.round
        local hand = r and r.hands[extra]
        Effects:Sound("natural")
        if hand and Util.SameName(hand.name, player) then
            Effects:Flash(1, 0.82, 0)
            Effects:Banner("BLACKJACK!", "A natural 21", 1, 0.82, 0)
        end
    elseif kind == "end" then
        local r = t.last
        Effects:Sound("reveal")
        if f and f:IsShown() then Table:Flip(f.dealerCards) end
        local hand = r and r.mine and r.hands[r.mine]
        if hand then
            local sub = string.format("Dealer: %s", BJ.HandLabel(r.dealer))
            if hand.result == "win" then
                Effects:Banner("YOU WIN!", sub, 1, 0.82, 0)
            elseif hand.result == "lose" then
                Effects:Banner("Dealer wins", sub, 1, 0.3, 0.25)
            else
                Effects:Banner("Push", sub, 0.9, 0.9, 0.9)
            end
        end
    elseif kind == "void" then
        local r = t.last
        if r and r.mine then Effects:Banner("Round void", BJ.VoidText(r.void), 1, 0.6, 0.2) end
    end
end

ns.On("BLACKJACK", onEvent)
ns.On("COMBAT", function() Table:Update() end)
ns.On("SETTINGS_CHANGED", function() Table:Update() end)
