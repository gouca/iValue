local _, ns = ...

local Pricing = {}
ns.Pricing = Pricing

local CALLER_ID = "iValue"
local DB_UPDATE_DEBOUNCE = 1.5
local SCAN_WARNING_SECONDS = 86400 -- 24 hours

-------------------------------------------------------------------------------
-- Auctionator API Access & DB Update Hook
-------------------------------------------------------------------------------

function Pricing:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self.registeredForUpdates = false
    self.repriceToken = 0
    self:EnsureRegistered()
end

function Pricing:GetAPI()
    if type(Auctionator) == "table"
        and type(Auctionator.API) == "table"
        and type(Auctionator.API.v1) == "table"
    then
        return Auctionator.API.v1
    end
    return nil
end

function Pricing:HasAuctionator()
    local api = self:GetAPI()
    return api ~= nil and type(api.GetAuctionPriceByItemID) == "function"
end

function Pricing:HasTSM()
    return type(TSM_API) == "table" and type(TSM_API.GetCustomPriceValue) == "function"
end

function Pricing:IsAvailable()
    return self:HasAuctionator() or self:HasTSM()
end

function Pricing:LookupTSMPrice(itemID, itemLink)
    if not self:HasTSM() then
        return nil
    end
    local itemStr = nil
    if ns.IsReadableString(itemLink) and type(TSM_API.ToItemString) == "function" then
        local okStr, s = pcall(TSM_API.ToItemString, itemLink)
        if okStr and ns.IsReadableString(s) then
            itemStr = s
        end
    end
    if not itemStr and ns.IsReadableNumber(itemID) then
        itemStr = "i:" .. tostring(itemID)
    end
    if not itemStr then
        return nil
    end
    local okMin, minBuy = pcall(TSM_API.GetCustomPriceValue, "DBMinBuyout", itemStr)
    if okMin and ns.IsReadableNumber(minBuy) and minBuy > 0 then
        return math.floor(minBuy + 0.5)
    end
    local okMkt, mktVal = pcall(TSM_API.GetCustomPriceValue, "DBMarket", itemStr)
    if okMkt and ns.IsReadableNumber(mktVal) and mktVal > 0 then
        return math.floor(mktVal + 0.5)
    end
    return nil
end

function Pricing:LookupVendorPrice(itemID, itemLink)
    local ref = ns.IsReadableString(itemLink) and itemLink or itemID
    if not ref then
        return nil
    end
    local sellPrice = nil
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, _, _, _, _, _, _, _, _, _, _, vPrice = pcall(C_Item.GetItemInfo, ref)
        if ok and ns.IsReadableNumber(vPrice) and vPrice > 0 then
            sellPrice = vPrice
        end
    elseif type(GetItemInfo) == "function" then
        local ok, _, _, _, _, _, _, _, _, _, _, vPrice = pcall(GetItemInfo, ref)
        if ok and ns.IsReadableNumber(vPrice) and vPrice > 0 then
            sellPrice = vPrice
        end
    end
    return sellPrice
end

function Pricing:EnsureRegistered()
    if self.registeredForUpdates then
        return
    end
    local api = self:GetAPI()
    if not api or type(api.RegisterForDBUpdate) ~= "function" then
        return
    end

    local ok = pcall(api.RegisterForDBUpdate, CALLER_ID, function()
        self:OnAuctionatorDBUpdate()
    end)
    if ok then
        self.registeredForUpdates = true
    end
end

function Pricing:OnAuctionatorDBUpdate()
    ns.Database:SetLastAuctionatorUpdate(time())

    self.repriceToken = (self.repriceToken or 0) + 1
    local myToken = self.repriceToken

    local function runReprice()
        if myToken ~= self.repriceToken then
            return
        end
        self:RevalueAllCharacters("auctionator_update")
        ns.Database:RecordDailyItemLedger()
        if ns.Scanner then
            ns.Scanner:RecordSnapshotIfChanged("auctionator_update", false)
        end
        ns.UI:RefreshIfShown()
    end

    if C_Timer and C_Timer.After then
        C_Timer.After(DB_UPDATE_DEBOUNCE, runReprice)
    else
        runReprice()
    end
end

-------------------------------------------------------------------------------
-- Auctionator Scan Freshness (>24h Warning Detection)
-------------------------------------------------------------------------------

function Pricing:GetScanFreshness()
    local lastUpdateAt = ns.Database:GetLastAuctionatorUpdate()
    if not self:HasAuctionator() then
        if self:HasTSM() then
            return {
                isStale24h = false,
                reason = "tsm_active",
                lastUpdateAt = lastUpdateAt,
                minAgeDays = 0,
                hoursOld = 0,
                message = nil,
            }
        end
        return {
            isStale24h = true,
            reason = "unavailable",
            lastUpdateAt = lastUpdateAt,
            minAgeDays = nil,
            hoursOld = nil,
            message = "Tip: Install Auctionator (or TSM) and run an AH scan for market prices — using vendor values.",
        }
    end

    local api = self:GetAPI()
    local minAgeDays = nil
    local checkedItems = 0
    local seenIDs = {}

    local function inspectContainer(container)
        if not container or type(container.items) ~= "table" then
            return
        end
        for _, item in ipairs(container.items) do
            if ns.IsReadableNumber(item.itemID) and not seenIDs[item.itemID] then
                seenIDs[item.itemID] = true
                checkedItems = checkedItems + 1
                local age = nil
                if type(api.GetAuctionAgeByItemID) == "function" then
                    local okA, a = pcall(api.GetAuctionAgeByItemID, CALLER_ID, item.itemID)
                    if okA and ns.IsReadableNumber(a) then
                        age = a
                    end
                end
                if age == nil and ns.IsReadableNumber(item.priceAgeDays) then
                    age = item.priceAgeDays
                end
                if ns.IsReadableNumber(age) then
                    if minAgeDays == nil or age < minAgeDays then
                        minAgeDays = age
                    end
                end
            end
        end
    end

    for _, record in pairs(ns.Database:GetAllCharacters()) do
        inspectContainer(record.inventory)
        inspectContainer(record.bank)
        inspectContainer(record.mail)
    end

    local now = time()

    if lastUpdateAt and lastUpdateAt > 0 then
        local elapsed = math.max(0, now - lastUpdateAt)
        local hoursOld = math.floor(elapsed / 3600)
        if elapsed > SCAN_WARNING_SECONDS then
            if minAgeDays == 0 then
                return {
                    isStale24h = false,
                    reason = "fresh_live_age",
                    lastUpdateAt = lastUpdateAt,
                    minAgeDays = 0,
                    hoursOld = 0,
                    message = nil,
                }
            end
            return {
                isStale24h = true,
                reason = "over_24h",
                lastUpdateAt = lastUpdateAt,
                minAgeDays = minAgeDays,
                hoursOld = hoursOld,
                message = string.format(
                    "WARNING: Auctionator scan is %dh old (>24h) — run an AH scan for accurate prices!",
                    hoursOld
                ),
            }
        end

        return {
            isStale24h = false,
            reason = "fresh_timestamp",
            lastUpdateAt = lastUpdateAt,
            minAgeDays = minAgeDays,
            hoursOld = hoursOld,
            message = nil,
        }
    end

    if minAgeDays ~= nil then
        if minAgeDays >= 1 then
            return {
                isStale24h = true,
                reason = "item_age_days",
                lastUpdateAt = 0,
                minAgeDays = minAgeDays,
                hoursOld = minAgeDays * 24,
                message = string.format(
                    "WARNING: Auctionator data is %d+ day(s) old (>24h) — run an AH scan for accurate prices!",
                    minAgeDays
                ),
            }
        end
        return {
            isStale24h = false,
            reason = "fresh_live_age",
            lastUpdateAt = 0,
            minAgeDays = minAgeDays,
            hoursOld = 0,
            message = nil,
        }
    end

    if checkedItems > 0 then
        return {
            isStale24h = true,
            reason = "no_scan_data",
            lastUpdateAt = 0,
            minAgeDays = nil,
            hoursOld = nil,
            message = "WARNING: No Auctionator scan data found — run an AH scan to value your items!",
        }
    end

    return {
        isStale24h = false,
        reason = "no_items",
        lastUpdateAt = 0,
        minAgeDays = nil,
        hoursOld = nil,
        message = nil,
    }
end

-------------------------------------------------------------------------------
-- Single-Item Price Lookup (Link First -> ItemID Fallback)
-------------------------------------------------------------------------------

function Pricing:LookupItem(itemID, itemLink, staleThresholdDays)
    local api = self:GetAPI()
    local price, ageDays, isExact, source = nil, nil, nil, nil

    -- 1. Primary: Auctionator
    if api then
        if ns.IsReadableString(itemLink) and type(api.GetAuctionPriceByItemLink) == "function" then
            local okP, p = pcall(api.GetAuctionPriceByItemLink, CALLER_ID, itemLink)
            if okP and ns.IsReadableNumber(p) and p > 0 then
                price = p
                source = "link"
                if type(api.GetAuctionAgeByItemLink) == "function" then
                    local okA, a = pcall(api.GetAuctionAgeByItemLink, CALLER_ID, itemLink)
                    if okA and ns.IsReadableNumber(a) then
                        ageDays = a
                    end
                end
                if type(api.IsAuctionDataExactByItemLink) == "function" then
                    local okE, e = pcall(api.IsAuctionDataExactByItemLink, CALLER_ID, itemLink)
                    if okE and type(e) == "boolean" then
                        isExact = e
                    end
                end
            end
        end

        if not price and ns.IsReadableNumber(itemID) and type(api.GetAuctionPriceByItemID) == "function" then
            local okP, p = pcall(api.GetAuctionPriceByItemID, CALLER_ID, itemID)
            if okP and ns.IsReadableNumber(p) and p > 0 then
                price = p
                source = "itemID"
            end
        end

        if price and ageDays == nil and ns.IsReadableNumber(itemID) and type(api.GetAuctionAgeByItemID) == "function" then
            local okA, a = pcall(api.GetAuctionAgeByItemID, CALLER_ID, itemID)
            if okA and ns.IsReadableNumber(a) then
                ageDays = a
            end
        end
        if price and isExact == nil and ns.IsReadableNumber(itemID) and type(api.IsAuctionDataExactByItemID) == "function" then
            local okE, e = pcall(api.IsAuctionDataExactByItemID, CALLER_ID, itemID)
            if okE and type(e) == "boolean" then
                isExact = e
            end
        end

        if price then
            local threshold = staleThresholdDays or ns.Database:GetStalePriceDays()
            local status = "valid"
            if ns.IsReadableNumber(ageDays) and ageDays > threshold then
                status = "stale"
            end
            return price, status, ageDays, isExact, source
        end
    end

    -- 2. Fallback: TradeSkillMaster (automatic if installed)
    local tsmPrice = self:LookupTSMPrice(itemID, itemLink)
    if tsmPrice then
        return tsmPrice, "valid", 0, true, "tsm"
    end

    -- 3. Floor Fallback: Vendor sell price
    local vendorPrice = self:LookupVendorPrice(itemID, itemLink)
    if vendorPrice then
        return vendorPrice, "vendor", 0, true, "vendor"
    end

    if not api and not self:HasTSM() then
        return nil, "unavailable", nil, nil, nil
    end

    return nil, "missing", nil, nil, nil
end

-------------------------------------------------------------------------------
-- List Valuation & Re-Valuation (Carried, Bank & Mail)
-------------------------------------------------------------------------------

function Pricing:ValueItemList(itemList)
    local staleDays = ns.Database:GetStalePriceDays()
    local available = self:IsAvailable()

    local valuation = {
        valuedAt = time(),
        auctionatorAvailable = available,
        staleThresholdDays = staleDays,
        totalValue = 0,
        byCategoryValue = {
            equipment = 0,
            materials = 0,
            consumables = 0,
            other = 0,
        },
        pricedUnique = 0,
        pricedQty = 0,
        missingPriceUnique = 0,
        missingPriceQty = 0,
        stalePriceUnique = 0,
        stalePriceQty = 0,
    }

    if type(itemList) ~= "table" then
        return valuation
    end

    for _, item in ipairs(itemList) do
        local qty = ns.IsReadableNumber(item.quantity) and item.quantity or 0
        local cat = item.category
        if cat == "enhancements" then
            cat = "consumables"
            item.category = "consumables"
        end
        if valuation.byCategoryValue[cat] == nil then
            cat = "other"
            item.category = "other"
        end

        local unitPrice, status, ageDays, isExact, source = self:LookupItem(item.itemID, item.link, staleDays)
        item.unitPrice = unitPrice
        item.priceStatus = status
        item.priceAgeDays = ageDays
        item.priceExact = isExact
        item.priceSource = source

        if unitPrice and qty > 0 then
            local total = unitPrice * qty
            item.totalValue = total

            valuation.totalValue = valuation.totalValue + total
            valuation.byCategoryValue[cat] = valuation.byCategoryValue[cat] + total
            valuation.pricedUnique = valuation.pricedUnique + 1
            valuation.pricedQty = valuation.pricedQty + qty

            if status == "stale" then
                valuation.stalePriceUnique = valuation.stalePriceUnique + 1
                valuation.stalePriceQty = valuation.stalePriceQty + qty
            end
        else
            item.totalValue = nil
            valuation.missingPriceUnique = valuation.missingPriceUnique + 1
            valuation.missingPriceQty = valuation.missingPriceQty + qty
        end
    end

    return valuation
end

function Pricing:RevalueAllCharacters(reason)
    local chars = ns.Database:GetAllCharacters()
    local updated = 0

    for _, record in pairs(chars) do
        local touched = false
        if record.inventory and type(record.inventory.items) == "table" then
            record.inventory.valuation = self:ValueItemList(record.inventory.items)
            record.inventory.valuationReason = reason
            touched = true
        end
        if record.bank and type(record.bank.items) == "table" then
            record.bank.valuation = self:ValueItemList(record.bank.items)
            record.bank.valuationReason = reason
            touched = true
        end
        if record.mail and type(record.mail.items) == "table" then
            record.mail.valuation = self:ValueItemList(record.mail.items)
            record.mail.valuationReason = reason
            touched = true
        end
        if record.auctions and type(record.auctions.items) == "table" then
            record.auctions.valuation = self:ValueItemList(record.auctions.items)
            record.auctions.valuationReason = reason
            touched = true
        end
        if record.transit and type(record.transit.items) == "table" then
            record.transit.valuation = self:ValueItemList(record.transit.items)
            record.transit.valuationReason = reason
            touched = true
        end
        if touched then
            updated = updated + 1
        end
    end

    return updated
end