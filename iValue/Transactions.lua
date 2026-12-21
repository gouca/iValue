local _, ns = ...

local Transactions = {}
ns.Transactions = Transactions

-- Slots 1..6 are tradable; slot 7 (TRADE_ENCHANT_SLOT) is "Will Not Be Traded".
local MAX_TRADABLE_SLOTS = 6
local PENDING_TRADE_TIMEOUT = 4.0
local TEARDOWN_RECOVERY_WINDOW = 1.25
local INVOICE_EXPIRY_TOLERANCE_SECONDS = 120
local MAX_TRACE_LINES = 60

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

local function nowClock()
    return (type(GetTime) == "function" and GetTime()) or 0
end

local function parseItemIDFromLink(link)
    if not ns.IsReadableString(link) then
        return nil
    end
    local id = tonumber(link:match("item:(%d+)"))
    if id then
        return id
    end
    if C_Item and type(C_Item.GetItemInfoInstant) == "function" then
        local ok, instantID = pcall(C_Item.GetItemInfoInstant, link)
        if ok and ns.IsReadableNumber(instantID) then
            return instantID
        end
    end
    return nil
end

local function parseItemNameFromLink(link)
    if not ns.IsReadableString(link) then
        return nil
    end
    local bracketName = link:match("|h%[(.-)%]|h")
    if ns.IsReadableString(bracketName) then
        return bracketName
    end
    return nil
end

local function getTradePartnerName()
    if type(UnitName) ~= "function" then
        return nil
    end
    local ok, first, second = pcall(UnitName, "npc")
    if not ok or not ns.IsReadableString(first) then
        return nil
    end
    if first == UNKNOWNOBJECT or first == UNKNOWN then
        return nil
    end
    if ns.IsReadableString(second)
        and not string.find(first, " ", 1, true)
        and not string.find(first, second, 1, true)
    then
        return first .. " " .. second
    end
    return first
end

local function registerEventIfValid(frame, eventName)
    if C_EventUtils and type(C_EventUtils.IsEventValid) == "function" then
        local ok, valid = pcall(C_EventUtils.IsEventValid, eventName)
        if not ok or not valid then
            return false
        end
    end
    frame:RegisterEvent(eventName)
    return true
end

local function readTradeMoney(isPlayer)
    local fn
    if isPlayer then
        fn = (type(GetPlayerTradeMoney) == "function" and GetPlayerTradeMoney)
            or (C_TradeInfo and type(C_TradeInfo.GetPlayerTradeMoney) == "function" and C_TradeInfo.GetPlayerTradeMoney)
    else
        fn = (type(GetTargetTradeMoney) == "function" and GetTargetTradeMoney)
            or (C_TradeInfo and type(C_TradeInfo.GetTargetTradeMoney) == "function" and C_TradeInfo.GetTargetTradeMoney)
    end
    if type(fn) ~= "function" then
        return 0
    end
    local ok, m = pcall(fn)
    if ok and ns.IsReadableNumber(m) and m >= 0 then
        return m
    end
    return 0
end

local function cloneItemList(items)
    local out = {}
    if type(items) ~= "table" then
        return out
    end
    for i, it in ipairs(items) do
        out[i] = {
            itemID = it.itemID,
            name = it.name,
            link = it.link,
            quantity = it.quantity,
            unitPrice = it.unitPrice,
        }
    end
    return out
end

local function cloneTradeSnapshot(t)
    if type(t) ~= "table" then
        return nil
    end
    return {
        partner = t.partner,
        goldGiven = t.goldGiven or 0,
        goldReceived = t.goldReceived or 0,
        itemsGiven = cloneItemList(t.itemsGiven),
        itemsReceived = cloneItemList(t.itemsReceived),
        skippedConjuredQty = t.skippedConjuredQty or 0,
    }
end

local function tradeHasContents(t)
    if type(t) ~= "table" then
        return false
    end
    if (t.goldGiven or 0) > 0 or (t.goldReceived or 0) > 0 then
        return true
    end
    if type(t.itemsGiven) == "table" and #t.itemsGiven > 0 then
        return true
    end
    if type(t.itemsReceived) == "table" and #t.itemsReceived > 0 then
        return true
    end
    return false
end

local function sideSignature(money, items)
    local parts = { tostring(money or 0) }
    if type(items) == "table" then
        for _, it in ipairs(items) do
            local ident = it.link or (it.itemID and ("id:" .. tostring(it.itemID))) or (it.name or "?")
            parts[#parts + 1] = tostring(it.quantity or 1) .. "x" .. ident
        end
    end
    return table.concat(parts, ";")
end

local function tradeSignature(t)
    if type(t) ~= "table" then
        return "0/0"
    end
    return sideSignature(t.goldGiven, t.itemsGiven) .. "/" .. sideSignature(t.goldReceived, t.itemsReceived)
end

-- Returns true if `after` only removed money/items relative to `before`
-- (the exact pattern WoW Forever emits during trade teardown after both players accept).
local function sideOnlyRemoved(beforeMoney, beforeItems, afterMoney, afterItems)
    if (afterMoney or 0) ~= 0 and (afterMoney or 0) ~= (beforeMoney or 0) then
        return false
    end
    local counts = {}
    for _, it in ipairs(beforeItems or {}) do
        local key = it.link or (it.itemID and ("id:" .. tostring(it.itemID))) or (it.name or "?")
        counts[key] = (counts[key] or 0) + (it.quantity or 1)
    end
    for _, it in ipairs(afterItems or {}) do
        local key = it.link or (it.itemID and ("id:" .. tostring(it.itemID))) or (it.name or "?")
        counts[key] = (counts[key] or 0) - (it.quantity or 1)
        if counts[key] < 0 then
            return false
        end
    end
    return true
end

local function tradeOnlyRemoved(beforeT, afterT)
    if not beforeT or not afterT then
        return false
    end
    return sideOnlyRemoved(beforeT.goldGiven, beforeT.itemsGiven, afterT.goldGiven, afterT.itemsGiven)
        and sideOnlyRemoved(beforeT.goldReceived, beforeT.itemsReceived, afterT.goldReceived, afterT.itemsReceived)
end

-- Captures tradable slots 1..6 for one side of the trade, excluding conjured items.
-- Handles random-suffix items whose name may initially be blank while link/itemID is populated.
local function snapshotTradeSide(isPlayer)
    local infoFn = isPlayer and GetTradePlayerItemInfo or GetTradeTargetItemInfo
    local linkFn = isPlayer and GetTradePlayerItemLink or GetTradeTargetItemLink
    if type(infoFn) ~= "function" then
        return {}, 0
    end

    local sideName = isPlayer and "player" or "target"
    local byKey = {}
    local order = {}
    local skippedConjuredQty = 0

    for slot = 1, MAX_TRADABLE_SLOTS do
        local okInfo, itemName, _, quantity, _, _, _, _, directItemID = pcall(infoFn, slot)
        local link = nil
        if type(linkFn) == "function" then
            local okL, l = pcall(linkFn, slot)
            if okL and ns.IsReadableString(l) then
                link = l
            end
        end

        local hasName = okInfo and ns.IsReadableString(itemName)
        local hasQty = okInfo and ns.IsReadableNumber(quantity) and quantity > 0
        local hasDirectID = okInfo and ns.IsReadableNumber(directItemID) and directItemID > 0

        if hasName or link or hasQty or hasDirectID then
            local itemID = parseItemIDFromLink(link)
            if not itemID and hasDirectID then
                itemID = directItemID
            end

            local resolvedName = hasName and itemName
                or parseItemNameFromLink(link)
                or (itemID and ("Item #" .. tostring(itemID)) or "Unknown Item")
            local qty = hasQty and quantity or 1

            if ns.IsConjuredItem({
                itemID = itemID,
                link = link,
                name = resolvedName,
                tradeSide = sideName,
                slot = slot,
            }) then
                skippedConjuredQty = skippedConjuredQty + qty
            else
                -- Group identical items while keeping distinct random-suffix items separate by link/name.
                local key = link or (itemID and ("id:" .. tostring(itemID) .. ":" .. resolvedName)) or ("name:" .. resolvedName)
                local existing = byKey[key]
                if existing then
                    existing.quantity = existing.quantity + qty
                else
                    local marketUnit = nil
                    if ns.Pricing and (itemID or link) then
                        local p = ns.Pricing:LookupItem(itemID, link)
                        if ns.IsReadableNumber(p) and p > 0 then
                            marketUnit = p
                        end
                    end

                    local entry = {
                        itemID = itemID,
                        name = resolvedName,
                        link = link,
                        quantity = qty,
                        unitPrice = marketUnit,
                    }
                    byKey[key] = entry
                    table.insert(order, entry)
                end
            end
        end
    end

    return order, skippedConjuredQty
end

local function matchesGameMessage(arg1, msg, labelGlobal, codeConst)
    if ns.IsReadableString(labelGlobal) and ns.IsReadableString(msg) and msg == labelGlobal then
        return true
    end
    if ns.IsReadableNumber(labelGlobal) and ns.IsReadableNumber(arg1) and arg1 == labelGlobal then
        return true
    end
    if ns.IsReadableNumber(codeConst) and ns.IsReadableNumber(arg1) and arg1 == codeConst then
        return true
    end
    return false
end

-------------------------------------------------------------------------------
-- Lifecycle & Direct Trade Capture (Hardened for WoW Forever 1.60.1)
--
-- Verified WoW Forever teardown behavior:
--   When both players accept, WoW may emit TRADE_ACCEPT_UPDATE(0, 0) and/or
--   item/money-clearing events BEFORE TRADE_CLOSED, followed by
--   UI_INFO_MESSAGE / CHAT_MSG_SYSTEM ("Trade complete.").
--
-- Protections:
--   1. Ignore TRADE_ACCEPT_UPDATE checkbox resets (player=0, partner=0).
--   2. Snapshot `acceptedOffer` whenever either side accepts a non-empty offer.
--   3. Ignore empty TRADE_UPDATE refreshes after acceptance and detect teardown
--      slot clearing (`tradeOnlyRemoved`) so the accepted offer is preserved.
--   4. Listen for completion/cancel across UI_INFO_MESSAGE, UI_ERROR_MESSAGE,
--      and CHAT_MSG_SYSTEM (matching both message text and game error IDs).
-------------------------------------------------------------------------------

function Transactions:Trace(session, line)
    if not session or type(session.trace) ~= "table" then
        return
    end
    if #session.trace >= MAX_TRACE_LINES then
        table.remove(session.trace, 2)
    end
    local dt = nowClock() - (session.started or nowClock())
    session.trace[#session.trace + 1] = string.format("+%.3fs %s", dt, tostring(line))
end

function Transactions:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self.session = nil
    self.sessionToken = 0
    self.lastTraceReport = nil

    local frame = CreateFrame("Frame")
    registerEventIfValid(frame, "TRADE_SHOW")
    registerEventIfValid(frame, "TRADE_UPDATE")
    registerEventIfValid(frame, "TRADE_CLOSED")
    registerEventIfValid(frame, "TRADE_PLAYER_ITEM_CHANGED")
    registerEventIfValid(frame, "TRADE_TARGET_ITEM_CHANGED")
    registerEventIfValid(frame, "TRADE_MONEY_CHANGED")
    registerEventIfValid(frame, "PLAYER_TRADE_MONEY")
    registerEventIfValid(frame, "TRADE_ACCEPT_UPDATE")
    registerEventIfValid(frame, "TRADE_REQUEST_CANCEL")
    registerEventIfValid(frame, "UI_INFO_MESSAGE")
    registerEventIfValid(frame, "UI_ERROR_MESSAGE")
    registerEventIfValid(frame, "CHAT_MSG_SYSTEM")

    frame:SetScript("OnEvent", function(_, event, arg1, arg2)
        if event == "TRADE_SHOW" then
            self:OnTradeOpened()

        elseif event == "TRADE_UPDATE"
            or event == "TRADE_PLAYER_ITEM_CHANGED"
            or event == "TRADE_TARGET_ITEM_CHANGED"
            or event == "TRADE_MONEY_CHANGED"
            or event == "PLAYER_TRADE_MONEY"
            or event == "TRADE_ACCEPT_UPDATE"
        then
            self:OnTradeUpdated(event, arg1, arg2)

        elseif event == "TRADE_CLOSED" then
            self:OnTradeClosed()

        elseif event == "TRADE_REQUEST_CANCEL" then
            self:FinishSession(false, "TRADE_REQUEST_CANCEL")

        elseif event == "UI_INFO_MESSAGE"
            or event == "UI_ERROR_MESSAGE"
            or event == "CHAT_MSG_SYSTEM"
        then
            self:OnTradeStatusMessage(event, arg1, arg2)
        end
    end)

    self.eventFrame = frame
end

function Transactions:OnTradeOpened()
    if self.session then
        self:FinishSession(false, "Superseded by new TRADE_SHOW")
    end

    self.sessionToken = (self.sessionToken or 0) + 1
    local s = {
        token = self.sessionToken,
        started = nowClock(),
        closed = false,
        closedAt = nil,
        accepted = false,
        acceptedOffer = nil,
        lastNonEmptyTrade = nil,
        lastNonEmptyAt = nil,
        key = "0/0",
        trade = {
            partner = getTradePartnerName() or "Unknown",
            goldGiven = 0,
            goldReceived = 0,
            itemsGiven = {},
            itemsReceived = {},
            skippedConjuredQty = 0,
        },
        trace = {},
    }
    self.session = s
    self:Trace(s, "TRADE_SHOW partner=" .. tostring(s.trade.partner))
    self:OnTradeUpdated("TRADE_SHOW", nil, nil)
end

function Transactions:OnTradeUpdated(event, arg1, arg2)
    local s = self.session
    if not s or s.closed then
        return
    end

    local isAccept = (event == "TRADE_ACCEPT_UPDATE")
    if isAccept then
        local checked = (arg1 == true or arg1 == 1 or arg2 == true or arg2 == 1)
        self:Trace(s, "TRADE_ACCEPT_UPDATE p=" .. ns.SafeToString(arg1) .. " t=" .. ns.SafeToString(arg2))
        -- Checkbox reset (0, 0) often fires during teardown when slots are already cleared.
        if not checked then
            self:Trace(s, "Checkboxes cleared; keeping prior offer")
            return
        end
    elseif event ~= "TRADE_SHOW" then
        self:Trace(s, event)
    end

    local partner = getTradePartnerName()
    if partner then
        s.trade.partner = partner
    end

    local goldGiven = readTradeMoney(true)
    local goldReceived = readTradeMoney(false)
    local itemsGiven, skipG = snapshotTradeSide(true)
    local itemsReceived, skipR = snapshotTradeSide(false)

    local snapshot = {
        partner = s.trade.partner or "Unknown",
        goldGiven = goldGiven,
        goldReceived = goldReceived,
        itemsGiven = itemsGiven,
        itemsReceived = itemsReceived,
        skippedConjuredQty = (skipG or 0) + (skipR or 0),
    }

    local newKey = tradeSignature(snapshot)
    local hasOffer = tradeHasContents(snapshot)

    -- Ignore empty refreshes emitted during post-accept teardown.
    if (event == "TRADE_UPDATE" or isAccept) and not hasOffer and s.accepted then
        self:Trace(s, "Ignored empty refresh after acceptance")
        return
    end

    if s.key ~= newKey then
        if s.acceptedOffer then
            if tradeOnlyRemoved(s.acceptedOffer.trade, snapshot) then
                -- Teardown removes items/money slot-by-slot right after accept; preserve acceptedOffer.
                s.acceptedOffer.changedAt = s.acceptedOffer.changedAt or nowClock()
                self:Trace(s, "Offer shrank after accept (possible teardown)")
            else
                -- Genuine offer edit (added/swapped item or changed gold amount).
                s.acceptedOffer = nil
                self:Trace(s, "Offer modified; cleared prior acceptedOffer")
            end
        end
        s.accepted = false
        self:Trace(s, string.format(
            "Offer: gave=%dc/%d item(s) | got=%dc/%d item(s) | partner=%s",
            goldGiven, #itemsGiven, goldReceived, #itemsReceived, tostring(snapshot.partner)
        ))
    end

    s.trade = snapshot
    s.key = newKey

    if hasOffer then
        s.lastNonEmptyTrade = cloneTradeSnapshot(snapshot)
        s.lastNonEmptyAt = nowClock()
    end

    if isAccept then
        s.accepted = hasOffer
        if hasOffer and (not s.acceptedOffer or s.acceptedOffer.key ~= newKey) then
            s.acceptedOffer = {
                trade = cloneTradeSnapshot(snapshot),
                key = newKey,
                changedAt = nil,
            }
            self:Trace(s, "Saved acceptedOffer")
        end
    end
end

function Transactions:OnTradeClosed()
    local s = self.session
    if not s or s.closed then
        return
    end

    s.closed = true
    s.closedAt = nowClock()
    self:Trace(s, "TRADE_CLOSED (waiting for completion signal)")

    local myToken = s.token
    if C_Timer and C_Timer.After then
        C_Timer.After(PENDING_TRADE_TIMEOUT, function()
            if self.session and self.session.token == myToken then
                self:FinishSession(false, "Timed out waiting for completion message")
            end
        end)
    end
end

function Transactions:OnTradeStatusMessage(event, arg1, arg2)
    local s = self.session
    if not s then
        return
    end
    if ns.IsSecret(arg1) or ns.IsSecret(arg2) then
        return
    end

    local msg = (event == "CHAT_MSG_SYSTEM") and arg1 or arg2
    local msgKey = nil
    if type(GetGameMessageInfo) == "function" and type(arg1) == "number" then
        local okK, k = pcall(GetGameMessageInfo, arg1)
        if okK and ns.IsReadableString(k) then
            msgKey = k
        end
    end

    local gameErr = (type(Enum) == "table" and type(Enum.GameError) == "table") and Enum.GameError or {}
    local isComplete = (msgKey == "ERR_TRADE_COMPLETE")
        or matchesGameMessage(arg1, msg, ERR_TRADE_COMPLETE, LE_GAME_ERR_TRADE_COMPLETE or gameErr.TradeComplete)
        or (ns.IsReadableString(msg) and msg == "Trade complete.")

    if isComplete then
        self:Trace(s, event .. " matched TRADE_COMPLETE")
        self:FinishSession(true, event)
        return
    end

    local isCancelled = (msgKey == "ERR_TRADE_CANCELLED")
        or matchesGameMessage(arg1, msg, ERR_TRADE_CANCELLED, LE_GAME_ERR_TRADE_CANCELLED or gameErr.TradeCancelled)
        or (ns.IsReadableString(msg) and msg == "Trade canceled.")

    if isCancelled then
        self:Trace(s, event .. " matched TRADE_CANCELLED")
        self:FinishSession(false, event .. " cancelled")
    end
end

function Transactions:FinishSession(completed, reason)
    local s = self.session
    if not s then
        return nil
    end
    self.session = nil
    self.sessionToken = (self.sessionToken or 0) + 1

    local committedTx = nil

    if completed then
        local chosen = nil
        local closedAt = s.closedAt or nowClock()

        -- Prefer acceptedOffer if teardown shrank/cleared slots right before TRADE_CLOSED.
        if s.acceptedOffer
            and s.acceptedOffer.changedAt
            and (closedAt - s.acceptedOffer.changedAt) <= TEARDOWN_RECOVERY_WINDOW
        then
            chosen = s.acceptedOffer.trade
            self:Trace(s, "Recovered acceptedOffer after teardown slot clear")
        elseif tradeHasContents(s.trade) then
            chosen = s.trade
        elseif s.acceptedOffer and tradeHasContents(s.acceptedOffer.trade) then
            chosen = s.acceptedOffer.trade
            self:Trace(s, "Used acceptedOffer snapshot")
        elseif s.lastNonEmptyTrade and s.lastNonEmptyAt and (closedAt - s.lastNonEmptyAt) <= TEARDOWN_RECOVERY_WINDOW then
            chosen = s.lastNonEmptyTrade
            self:Trace(s, "Recovered lastNonEmptyTrade within teardown window")
        else
            chosen = s.trade
        end

        if chosen and (not chosen.partner or chosen.partner == "Unknown") and s.trade and s.trade.partner then
            chosen.partner = s.trade.partner
        end

        if chosen then
            committedTx = self:CommitDirectTrade(chosen)
            self:Trace(s, committedTx and ("COMMITTED Tx#" .. tostring(committedTx.id)) or "Skipped commit (empty/conjured-only)")
        else
            self:Trace(s, "Skipped commit (no trade snapshot)")
        end
    else
        self:Trace(s, "DISCARDED: " .. tostring(reason or "cancelled"))
    end

    self.lastTraceReport = {
        timestamp = time(),
        completed = completed and true or false,
        reason = tostring(reason or ""),
        committedTxID = committedTx and committedTx.id or nil,
        lines = s.trace,
    }
    return committedTx
end

function Transactions:CommitDirectTrade(trade)
    local hasGold = (trade.goldGiven or 0) > 0 or (trade.goldReceived or 0) > 0
    local hasItems = (#(trade.itemsGiven or {}) > 0) or (#(trade.itemsReceived or {}) > 0)

    if not hasGold and not hasItems then
        return nil
    end

    local _, charName, realm = ns.Database:GetCurrentCharacterKey()
    local tx = ns.Database:AddTransaction({
        timestamp = time(),
        txType = "TRADE",
        realm = realm or "Forever",
        character = charName or "?",
        partner = trade.partner or "Unknown",
        goldGiven = trade.goldGiven or 0,
        goldReceived = trade.goldReceived or 0,
        itemsGiven = trade.itemsGiven or {},
        itemsReceived = trade.itemsReceived or {},
        conjuredExcluded = (trade.skippedConjuredQty or 0) > 0,
    })

    if tx then
        ns.UI:RefreshIfShown()
    end
    return tx
end

function Transactions:BuildLastTradeDebugReport()
    local lines = { "=== iValue Last Trade Event Trace (v" .. tostring(ns.VERSION) .. ") ===" }
    local r = self.lastTraceReport
    if not r then
        table.insert(lines, "No direct trade session observed since last login/reload.")
        return table.concat(lines, "\n")
    end
    table.insert(lines, string.format(
        "Time: %s | Completed: %s | TxID: %s | Reason: %s",
        ns.FormatTimestamp(r.timestamp),
        tostring(r.completed),
        tostring(r.committedTxID or "none"),
        tostring(r.reason or "")
    ))
    for _, line in ipairs(r.lines or {}) do
        table.insert(lines, "  " .. line)
    end
    return table.concat(lines, "\n")
end

-------------------------------------------------------------------------------
-- Auction House Purchase Capture (Verified WoW Forever "buyer" Inbox Invoices)
-- Two-pass dedup handles asynchronous seller-name loading without duplicating:
--   Pass 1: Exact seller match
--   Pass 2: Placeholder "Auction House" match -> upgrades partner name in-place
-------------------------------------------------------------------------------

local function invoiceMatchesBase(seen, invKind, charKey, itemID, itemName, qty, pricePaid, expiryTs)
    local seenKind = seen.invKind or "buyer"
    return seenKind == invKind
        and seen.charKey == charKey
        and ((seen.itemID and itemID and seen.itemID == itemID) or seen.itemName == itemName)
        and seen.qty == qty
        and seen.pricePaid == pricePaid
        and math.abs((seen.expiryTs or 0) - expiryTs) <= INVOICE_EXPIRY_TOLERANCE_SECONDS
end

local function upgradePlaceholderPartner(seen, newSeller)
    seen.seller = newSeller
    local tx = seen.txID and ns.Database:FindTransactionByID(seen.txID) or nil
    if tx and tx.partner == "Auction House" then
        tx.partner = newSeller
        return
    end
    -- Fallback lookup for 0.8.0 seenInvoices saved before txID linkage was added.
    for _, candidate in ipairs(ns.Database:GetTransactions()) do
        if candidate.txType == "AH_BUY"
            and candidate.partner == "Auction House"
            and candidate.goldGiven == seen.pricePaid
        then
            local it = candidate.itemsReceived and candidate.itemsReceived[1]
            if it and it.itemID == seen.itemID and it.name == seen.itemName and it.quantity == seen.qty then
                candidate.partner = newSeller
                seen.txID = candidate.id
                return
            end
        end
    end
end

function Transactions:ScanInboxForPurchases()
    if type(GetInboxNumItems) ~= "function"
        or type(GetInboxHeaderInfo) ~= "function"
        or type(GetInboxInvoiceInfo) ~= "function"
    then
        return 0
    end

    local okNum, numItems = pcall(GetInboxNumItems)
    if not okNum or not ns.IsReadableNumber(numItems) or numItems <= 0 then
        return 0
    end

    local charKey, charName, realm = ns.Database:GetCurrentCharacterKey()
    if not charKey then
        return 0
    end

    local maxAttach = ns.IsReadableNumber(ATTACHMENTS_MAX_RECEIVE) and ATTACHMENTS_MAX_RECEIVE or 16
    local seenList = ns.Database:GetSeenInvoices()
    local matchedSeenIndices = {}
    local now = time()
    local newlyLogged = 0

    for mailIndex = 1, numItems do
        local okInv, invType, invItemName, counterpartyName, bid, buyout, deposit, consignment, _, _, _, invCount =
            pcall(GetInboxInvoiceInfo, mailIndex)
        if okInv and (invType == "buyer" or invType == "seller") then
            local okHdr, _, _, _, _, money, _, daysLeft, itemCount, _, _, _, _, _, _, headerLink =
                pcall(GetInboxHeaderInfo, mailIndex)
            if okHdr then
                local grossPrice = (ns.IsReadableNumber(bid) and bid > 0) and bid
                    or ((ns.IsReadableNumber(buyout) and buyout > 0) and buyout or 0)
                local depositVal = ns.IsReadableNumber(deposit) and deposit or 0
                local ahCutVal = ns.IsReadableNumber(consignment) and consignment or 0
                local mailMoney = ns.IsReadableNumber(money) and money or 0

                local itemID, itemLink, itemName, attachQty = nil, nil, nil, 0
                if ns.IsReadableNumber(itemCount) and itemCount > 0 and type(GetInboxItem) == "function" then
                    for slot = 1, maxAttach do
                        local okIt, aName, aID, _, aCount = pcall(GetInboxItem, mailIndex, slot)
                        if okIt and ns.IsReadableNumber(aID) then
                            if not itemID then
                                itemID = aID
                                itemName = ns.IsReadableString(aName) and aName or nil
                                if type(GetInboxItemLink) == "function" then
                                    local okL, l = pcall(GetInboxItemLink, mailIndex, slot)
                                    if okL and ns.IsReadableString(l) then
                                        itemLink = l
                                    end
                                end
                            end
                            attachQty = attachQty + ((ns.IsReadableNumber(aCount) and aCount > 0) and aCount or 1)
                        end
                    end
                end

                if not itemLink and ns.IsReadableString(headerLink) then
                    itemLink = headerLink
                end
                if not itemID and itemLink then
                    itemID = parseItemIDFromLink(itemLink)
                end
                itemName = itemName or (ns.IsReadableString(invItemName) and invItemName or ("Item #" .. tostring(itemID or "?")))

                local qty = (ns.IsReadableNumber(invCount) and invCount > 0) and invCount
                    or (attachQty > 0 and attachQty or 1)
                local partner = ns.IsReadableString(counterpartyName) and counterpartyName or "Auction House"

                local dLeft = ns.IsReadableNumber(daysLeft) and daysLeft or 30.0
                local expiryTs = math.floor(now + (dLeft * 86400))
                local txTs = math.floor(now - math.max(0, (30.0 - dLeft) * 86400))

                local dedupeAmount = grossPrice
                if invType == "seller" and dedupeAmount <= 0 then
                    dedupeAmount = mailMoney
                end

                local matchedIdx = nil
                for idx, seen in ipairs(seenList) do
                    if not matchedSeenIndices[idx]
                        and seen.seller == partner
                        and invoiceMatchesBase(seen, invType, charKey, itemID, itemName, qty, dedupeAmount, expiryTs)
                    then
                        matchedIdx = idx
                        break
                    end
                end

                if not matchedIdx then
                    for idx, seen in ipairs(seenList) do
                        if not matchedSeenIndices[idx]
                            and (seen.seller == "Auction House" or partner == "Auction House")
                            and invoiceMatchesBase(seen, invType, charKey, itemID, itemName, qty, dedupeAmount, expiryTs)
                        then
                            matchedIdx = idx
                            if seen.seller == "Auction House" and partner ~= "Auction House" then
                                upgradePlaceholderPartner(seen, partner)
                            end
                            break
                        end
                    end
                end

                if matchedIdx then
                    matchedSeenIndices[matchedIdx] = true
                elseif dedupeAmount > 0 and not ns.IsConjuredItem({ itemID = itemID, link = itemLink, name = itemName }) then
                    local txObj
                    if invType == "buyer" then
                        local unitPaid = math.floor((grossPrice / math.max(1, qty)) + 0.5)
                        txObj = ns.Database:AddTransaction({
                            timestamp = txTs,
                            txType = "AH_BUY",
                            realm = realm or "Forever",
                            character = charName or "?",
                            partner = partner,
                            goldGiven = grossPrice,
                            goldReceived = 0,
                            itemsGiven = {},
                            itemsReceived = {
                                {
                                    itemID = itemID,
                                    name = itemName,
                                    quantity = qty,
                                    unitPrice = unitPaid,
                                    totalPaid = grossPrice,
                                },
                            },
                        })
                    else
                        local netReceived = (mailMoney > 0) and mailMoney
                            or math.max(0, grossPrice + depositVal - ahCutVal)
                        local unitSold = math.floor((grossPrice / math.max(1, qty)) + 0.5)
                        txObj = ns.Database:AddTransaction({
                            timestamp = txTs,
                            txType = "AH_SALE",
                            realm = realm or "Forever",
                            character = charName or "?",
                            partner = partner,
                            goldGiven = 0,
                            goldReceived = netReceived,
                            ahCut = ahCutVal,
                            itemsGiven = {
                                {
                                    itemID = itemID,
                                    name = itemName,
                                    quantity = qty,
                                    unitPrice = unitSold,
                                    totalPaid = grossPrice,
                                },
                            },
                            itemsReceived = {},
                        })
                    end

                    ns.Database:AddSeenInvoice({
                        txID = txObj and txObj.id or nil,
                        invKind = invType,
                        charKey = charKey,
                        seller = partner,
                        itemID = itemID,
                        itemName = itemName,
                        qty = qty,
                        pricePaid = dedupeAmount,
                        expiryTs = expiryTs,
                        loggedAt = now,
                    })
                    matchedSeenIndices[#seenList] = true
                    newlyLogged = newlyLogged + 1
                end
            end
        end
    end

    return newlyLogged
end

function Transactions:ScanInboxForAuctions()
    return self:ScanInboxForPurchases()
end

-------------------------------------------------------------------------------
-- In-Game Log Report (/iv log)
-------------------------------------------------------------------------------

local function formatItemListSummary(items)
    if type(items) ~= "table" or #items == 0 then
        return ""
    end
    local parts = {}
    for _, it in ipairs(items) do
        table.insert(parts, string.format("%dx %s", it.quantity or 1, it.name or "?"))
    end
    return table.concat(parts, ", ")
end

function Transactions:BuildTransactionReport()
    local list = ns.Database:GetTransactions()
    local lines = {}
    table.insert(lines, "=== iValue Trade & AH Purchase Log (Account-Wide) ===")

    local tradeCount, ahBuyCount, ahSaleCount = 0, 0, 0
    for _, tx in ipairs(list) do
        if tx.txType == "AH_BUY" then
            ahBuyCount = ahBuyCount + 1
        elseif tx.txType == "AH_SALE" then
            ahSaleCount = ahSaleCount + 1
        else
            tradeCount = tradeCount + 1
        end
    end

    table.insert(lines, string.format(
        "Total Recorded: %d (%d trade(s), %d AH buy(s), %d AH sale(s)) | Conjured items excluded",
        #list, tradeCount, ahBuyCount, ahSaleCount
    ))

    if #list == 0 then
        table.insert(lines, "")
        table.insert(lines, "No transactions recorded yet.")
        table.insert(lines, "Complete a direct trade or open your mailbox after an AH purchase.")
        return table.concat(lines, "\n")
    end

    table.insert(lines, "")
    for i = #list, 1, -1 do
        local tx = list[i]
        local ts = ns.FormatTimestamp(tx.timestamp)
        local kind = (tx.txType == "AH_BUY") and "AH_BUY " or ((tx.txType == "AH_SALE") and "AH_SALE" or "TRADE  ")

        if tx.txType == "AH_SALE" then
            local it = tx.itemsGiven and tx.itemsGiven[1]
            local qty = it and it.quantity or 1
            local name = it and it.name or "?"
            table.insert(lines, string.format(
                "#%-4d %s [%s] %s -> %s | Sold %dx %s (Net +%s)",
                tx.id or i,
                ts,
                kind,
                tx.character or "?",
                tx.partner or "Auction House",
                qty,
                name,
                ns.FormatGoldPlain(tx.goldReceived or 0)
            ))
        elseif tx.txType == "AH_BUY" then
            local it = tx.itemsReceived and tx.itemsReceived[1]
            local qty = it and it.quantity or 1
            local name = it and it.name or "?"
            local unit = it and it.unitPrice or tx.goldGiven
            table.insert(lines, string.format(
                "#%-4d %s [%s] %s <- %s | Bought %dx %s for %s (%s ea)",
                tx.id or i,
                ts,
                kind,
                tx.character or "?",
                tx.partner or "Auction House",
                qty,
                name,
                ns.FormatGoldPlain(tx.goldGiven or 0),
                ns.FormatGoldPlain(unit or 0)
            ))
        else
            local gaveParts = {}
            if (tx.goldGiven or 0) > 0 then
                table.insert(gaveParts, ns.FormatGoldPlain(tx.goldGiven))
            end
            local gItems = formatItemListSummary(tx.itemsGiven)
            if gItems ~= "" then
                table.insert(gaveParts, gItems)
            end

            local gotParts = {}
            if (tx.goldReceived or 0) > 0 then
                table.insert(gotParts, ns.FormatGoldPlain(tx.goldReceived))
            end
            local rItems = formatItemListSummary(tx.itemsReceived)
            if rItems ~= "" then
                table.insert(gotParts, rItems)
            end

            local note = tx.conjuredExcluded and " [conjured ignored]" or ""
            table.insert(lines, string.format(
                "#%-4d %s [%s] %s <-> %s | Gave: %s | Got: %s%s",
                tx.id or i,
                ts,
                kind,
                tx.character or "?",
                tx.partner or "?",
                #gaveParts > 0 and table.concat(gaveParts, " + ") or "nothing",
                #gotParts > 0 and table.concat(gotParts, " + ") or "nothing",
                note
            ))
        end
    end

    return table.concat(lines, "\n")
end
