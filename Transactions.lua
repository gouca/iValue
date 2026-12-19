local _, ns = ...

local Transactions = {}
ns.Transactions = Transactions

-- Slots 1..6 are tradable; slot 7 (TRADE_ENCHANT_SLOT) is "Will Not Be Traded".
local MAX_TRADABLE_SLOTS = 6
local PENDING_TRADE_TIMEOUT = 4.0
local INVOICE_EXPIRY_TOLERANCE_SECONDS = 120

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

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

local function getTradePartnerName()
    if type(UnitName) ~= "function" then
        return nil
    end
    local ok, first, second = pcall(UnitName, "npc")
    if not ok or not ns.IsReadableString(first) then
        return nil
    end
    if ns.IsReadableString(second) and not string.find(first, second, 1, true) then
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

-- Captures tradable slots 1..6 for one side of the trade, excluding conjured items.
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
        local okInfo, itemName, _, quantity = pcall(infoFn, slot)
        if okInfo and ns.IsReadableString(itemName) then
            local qty = (ns.IsReadableNumber(quantity) and quantity > 0) and quantity or 1
            local link = nil
            if type(linkFn) == "function" then
                local okL, l = pcall(linkFn, slot)
                if okL and ns.IsReadableString(l) then
                    link = l
                end
            end

            local itemID = parseItemIDFromLink(link)

            if ns.IsConjuredItem({
                itemID = itemID,
                link = link,
                name = itemName,
                tradeSide = sideName,
                slot = slot,
            }) then
                skippedConjuredQty = skippedConjuredQty + qty
            else
                local key = itemID and ("id:" .. itemID) or ("name:" .. itemName)
                local existing = byKey[key]
                if existing then
                    existing.quantity = existing.quantity + qty
                else
                    local marketUnit = nil
                    if ns.Pricing and itemID then
                        local p = ns.Pricing:LookupItem(itemID, link)
                        if ns.IsReadableNumber(p) and p > 0 then
                            marketUnit = p
                        end
                    end

                    local entry = {
                        itemID = itemID,
                        name = itemName,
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

-------------------------------------------------------------------------------
-- Lifecycle & Direct Trade Two-Phase Capture
-- Verified WoW Forever sequence:
--   Completed: TRADE_SHOW -> ... -> TRADE_ACCEPT_UPDATE -> TRADE_CLOSED (x2) -> UI_INFO_MESSAGE("Trade complete.")
--   IMPORTANT: Trade slot/money APIs already read empty/0 on TRADE_CLOSED,
--   so OnTradeClosed MUST NOT re-read them; it promotes the last open snapshot.
-------------------------------------------------------------------------------

function Transactions:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self.activeTrade = nil
    self.pendingTrade = nil
    self.pendingToken = 0

    local frame = CreateFrame("Frame")
    registerEventIfValid(frame, "TRADE_SHOW")
    registerEventIfValid(frame, "TRADE_CLOSED")
    registerEventIfValid(frame, "TRADE_PLAYER_ITEM_CHANGED")
    registerEventIfValid(frame, "TRADE_TARGET_ITEM_CHANGED")
    registerEventIfValid(frame, "TRADE_MONEY_CHANGED")
    registerEventIfValid(frame, "PLAYER_TRADE_MONEY")
    registerEventIfValid(frame, "TRADE_ACCEPT_UPDATE")
    registerEventIfValid(frame, "TRADE_REQUEST_CANCEL")
    registerEventIfValid(frame, "UI_INFO_MESSAGE")

    frame:SetScript("OnEvent", function(_, event, arg1, arg2)
        if event == "TRADE_SHOW" then
            self:OnTradeOpened()

        elseif event == "TRADE_PLAYER_ITEM_CHANGED"
            or event == "TRADE_TARGET_ITEM_CHANGED"
            or event == "TRADE_MONEY_CHANGED"
            or event == "PLAYER_TRADE_MONEY"
            or event == "TRADE_ACCEPT_UPDATE"
        then
            self:RefreshActiveTrade()

        elseif event == "TRADE_CLOSED" then
            self:OnTradeClosed()

        elseif event == "TRADE_REQUEST_CANCEL" then
            self:CancelPendingTrade()

        elseif event == "UI_INFO_MESSAGE" then
            self:OnUIInfoMessage(arg1, arg2)
        end
    end)

    self.eventFrame = frame
end

function Transactions:OnTradeOpened()
    self.pendingTrade = nil
    self.activeTrade = {
        partner = getTradePartnerName() or "Unknown",
        goldGiven = 0,
        goldReceived = 0,
        itemsGiven = {},
        itemsReceived = {},
        skippedConjuredQty = 0,
    }
    self:RefreshActiveTrade()
end

function Transactions:RefreshActiveTrade()
    if not self.activeTrade then
        return
    end

    local partner = getTradePartnerName()
    if partner then
        self.activeTrade.partner = partner
    end

    if type(GetPlayerTradeMoney) == "function" then
        local ok, m = pcall(GetPlayerTradeMoney)
        if ok and ns.IsReadableNumber(m) and m >= 0 then
            self.activeTrade.goldGiven = m
        end
    end
    if type(GetTargetTradeMoney) == "function" then
        local ok, m = pcall(GetTargetTradeMoney)
        if ok and ns.IsReadableNumber(m) and m >= 0 then
            self.activeTrade.goldReceived = m
        end
    end

    local given, skipG = snapshotTradeSide(true)
    local received, skipR = snapshotTradeSide(false)
    self.activeTrade.itemsGiven = given
    self.activeTrade.itemsReceived = received
    self.activeTrade.skippedConjuredQty = (skipG or 0) + (skipR or 0)
end

function Transactions:OnTradeClosed()
    -- Do NOT call RefreshActiveTrade() here: trade APIs are already cleared on TRADE_CLOSED.
    -- Only promote activeTrade on the first TRADE_CLOSED so the second does not wipe pendingTrade.
    if not self.activeTrade then
        return
    end

    self.pendingTrade = self.activeTrade
    self.activeTrade = nil

    self.pendingToken = (self.pendingToken or 0) + 1
    local myToken = self.pendingToken
    if C_Timer and C_Timer.After then
        C_Timer.After(PENDING_TRADE_TIMEOUT, function()
            if myToken == self.pendingToken then
                self.pendingTrade = nil
            end
        end)
    end
end

function Transactions:CancelPendingTrade()
    self.activeTrade = nil
    self.pendingTrade = nil
    self.pendingToken = (self.pendingToken or 0) + 1
end

function Transactions:OnUIInfoMessage(_, msg)
    if not ns.IsReadableString(msg) then
        return
    end

    local isComplete = (ns.IsReadableString(ERR_TRADE_COMPLETE) and msg == ERR_TRADE_COMPLETE)
        or msg == "Trade complete."

    if isComplete then
        local trade = self.pendingTrade or self.activeTrade
        self:CancelPendingTrade()
        if trade then
            self:CommitDirectTrade(trade)
        end
    elseif msg == "Trade canceled." then
        self:CancelPendingTrade()
    end
end

function Transactions:CommitDirectTrade(trade)
    local hasGold = (trade.goldGiven or 0) > 0 or (trade.goldReceived or 0) > 0
    local hasItems = (#trade.itemsGiven > 0) or (#trade.itemsReceived > 0)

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
        itemsGiven = trade.itemsGiven,
        itemsReceived = trade.itemsReceived,
        conjuredExcluded = (trade.skippedConjuredQty or 0) > 0,
    })

    if tx then
        ns.UI:RefreshIfShown()
    end
    return tx
end

-------------------------------------------------------------------------------
-- Auction House Purchase Capture (Verified WoW Forever "buyer" Inbox Invoices)
-- Two-pass dedup handles asynchronous seller-name loading without duplicating:
--   Pass 1: Exact seller match
--   Pass 2: Placeholder "Auction House" match -> upgrades partner name in-place
-------------------------------------------------------------------------------

local function invoiceMatchesBase(seen, charKey, itemID, itemName, qty, pricePaid, expiryTs)
    return seen.charKey == charKey
        and seen.itemID == itemID
        and seen.itemName == itemName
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
        local okInv, invType, invItemName, sellerName, bid, buyout, _, _, _, _, _, invCount = pcall(GetInboxInvoiceInfo, mailIndex)
        if okInv and invType == "buyer" then
            local okHdr, _, _, _, _, _, _, daysLeft, itemCount, _, _, _, _, _, _, headerLink = pcall(GetInboxHeaderInfo, mailIndex)
            if okHdr then
                local pricePaid = (ns.IsReadableNumber(bid) and bid > 0) and bid
                    or ((ns.IsReadableNumber(buyout) and buyout > 0) and buyout or 0)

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
                local seller = ns.IsReadableString(sellerName) and sellerName or "Auction House"

                local dLeft = ns.IsReadableNumber(daysLeft) and daysLeft or 30.0
                local expiryTs = math.floor(now + (dLeft * 86400))
                local purchaseTs = math.floor(now - math.max(0, (30.0 - dLeft) * 86400))

                -- Pass 1: exact seller match
                local matchedIdx = nil
                for idx, seen in ipairs(seenList) do
                    if not matchedSeenIndices[idx]
                        and seen.seller == seller
                        and invoiceMatchesBase(seen, charKey, itemID, itemName, qty, pricePaid, expiryTs)
                    then
                        matchedIdx = idx
                        break
                    end
                end

                -- Pass 2: match against an unresolved "Auction House" placeholder and enrich in-place
                if not matchedIdx then
                    for idx, seen in ipairs(seenList) do
                        if not matchedSeenIndices[idx]
                            and (seen.seller == "Auction House" or seller == "Auction House")
                            and invoiceMatchesBase(seen, charKey, itemID, itemName, qty, pricePaid, expiryTs)
                        then
                            matchedIdx = idx
                            if seen.seller == "Auction House" and seller ~= "Auction House" then
                                upgradePlaceholderPartner(seen, seller)
                            end
                            break
                        end
                    end
                end

                if matchedIdx then
                    matchedSeenIndices[matchedIdx] = true
                elseif pricePaid > 0 and not ns.IsConjuredItem({ itemID = itemID, link = itemLink, name = itemName }) then
                    local unitPaid = math.floor((pricePaid / math.max(1, qty)) + 0.5)
                    local tx = ns.Database:AddTransaction({
                        timestamp = purchaseTs,
                        txType = "AH_BUY",
                        realm = realm or "Forever",
                        character = charName or "?",
                        partner = seller,
                        goldGiven = pricePaid,
                        goldReceived = 0,
                        itemsGiven = {},
                        itemsReceived = {
                            {
                                itemID = itemID,
                                name = itemName,
                                quantity = qty,
                                unitPrice = unitPaid,
                                totalPaid = pricePaid,
                            },
                        },
                    })

                    ns.Database:AddSeenInvoice({
                        txID = tx and tx.id or nil,
                        charKey = charKey,
                        seller = seller,
                        itemID = itemID,
                        itemName = itemName,
                        qty = qty,
                        pricePaid = pricePaid,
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

    local tradeCount, ahCount = 0, 0
    for _, tx in ipairs(list) do
        if tx.txType == "AH_BUY" then
            ahCount = ahCount + 1
        else
            tradeCount = tradeCount + 1
        end
    end

    table.insert(lines, string.format(
        "Total Recorded: %d (%d direct trade(s), %d AH purchase(s)) | Conjured items excluded",
        #list, tradeCount, ahCount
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
        local kind = (tx.txType == "AH_BUY") and "AH_BUY" or "TRADE "

        if tx.txType == "AH_BUY" then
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