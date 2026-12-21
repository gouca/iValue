local _, ns = ...

local Inventory = {}
ns.Inventory = Inventory

Inventory.CARRIED_BAG_IDS = { 0, 1, 2, 3, 4, 5 }
Inventory.CHARACTER_BANK_BAG_IDS = { 6, 7, 8, 9, 10, 11, 12, 13, 14 }

Inventory.CATEGORY_ORDER = {
    "equipment",
    "materials",
    "consumables",
    "other",
}

Inventory.CATEGORY_LABELS = {
    equipment   = "Equipment",
    materials   = "Materials",
    consumables = "Consumables",
    other       = "Other Tradables",
}

local ASYNC_TIMEOUT_SECONDS = 2.5
local MAX_ASYNC_RETRIES = 1

local ITEM_CLASS = {
    Consumable      = (Enum and Enum.ItemClass and Enum.ItemClass.Consumable) or 0,
    Weapon          = (Enum and Enum.ItemClass and Enum.ItemClass.Weapon) or 2,
    Gem             = (Enum and Enum.ItemClass and Enum.ItemClass.Gem) or 3,
    Armor           = (Enum and Enum.ItemClass and Enum.ItemClass.Armor) or 4,
    Reagent         = (Enum and Enum.ItemClass and Enum.ItemClass.Reagent) or 5,
    Tradegoods      = (Enum and Enum.ItemClass and Enum.ItemClass.Tradegoods) or 7,
    ItemEnhancement = (Enum and Enum.ItemClass and Enum.ItemClass.ItemEnhancement) or 8,
    Miscellaneous   = (Enum and Enum.ItemClass and Enum.ItemClass.Miscellaneous) or 15,
}

local NON_TRADABLE_BIND_TYPES = {
    [(Enum and Enum.ItemBind and Enum.ItemBind.OnAcquire) or 1]                  = true,
    [(Enum and Enum.ItemBind and Enum.ItemBind.Quest) or 4]                      = true,
    [(Enum and Enum.ItemBind and Enum.ItemBind.ToWoWAccount) or 7]               = true,
    [(Enum and Enum.ItemBind and Enum.ItemBind.ToBnetAccount) or 8]              = true,
    [(Enum and Enum.ItemBind and Enum.ItemBind.ToBnetAccountUntilEquipped) or 9] = true,
}

function Inventory:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self.scanTokens = {}
    self.activeScans = {}

    local frame = CreateFrame("Frame")
    frame:RegisterEvent("ITEM_DATA_LOAD_RESULT")
    frame:SetScript("OnEvent", function(_, event, itemID, success)
        if event == "ITEM_DATA_LOAD_RESULT" then
            self:OnItemDataLoadResult(itemID, success)
        end
    end)
    self.eventFrame = frame
end

function Inventory:IsScanning(scope)
    if scope then
        return self.activeScans[scope] ~= nil
    end
    return next(self.activeScans) ~= nil
end

local function checkSlotBound(bagID, slot, slotInfo)
    if slotInfo and slotInfo.isBound == true then
        return true
    end

    if ItemLocation and ItemLocation.CreateFromBagAndSlot and C_Item then
        local okLoc, itemLoc = pcall(ItemLocation.CreateFromBagAndSlot, ItemLocation, bagID, slot)
        if okLoc and itemLoc then
            if C_Item.IsBound then
                local okBound, bound = pcall(C_Item.IsBound, itemLoc)
                if okBound and bound == true then
                    return true
                end
            end
            if C_Item.IsBoundToAccountUntilEquip then
                local okAcc, accBound = pcall(C_Item.IsBoundToAccountUntilEquip, itemLoc)
                if okAcc and accBound == true then
                    return true
                end
            end
        end
    end

    return false
end

local function isLockboxName(name)
    if not ns.IsReadableString(name) then
        return false
    end
    local lower = string.lower(name)
    return string.find(lower, "lockbox", 1, true) ~= nil
        or string.find(lower, "junkbox", 1, true) ~= nil
        or string.find(lower, "strongbox", 1, true) ~= nil
end

local function checkUnauctionableContainer(bagID, slot, itemID, slotInfo)
    if not C_Item or type(C_Item.GetItemInfoInstant) ~= "function" then
        return false
    end

    local okInst, _, _, _, _, _, classID, subclassID = pcall(C_Item.GetItemInfoInstant, itemID)
    if not okInst or classID ~= ITEM_CLASS.Miscellaneous or subclassID ~= 0 then
        return false
    end

    if slotInfo and slotInfo.hasLoot == true then
        return true
    end

    if C_TooltipInfo and type(C_TooltipInfo.GetBagItem) == "function" then
        local okTip, tipData = pcall(C_TooltipInfo.GetBagItem, bagID, slot)
        if okTip and type(tipData) == "table" and type(tipData.lines) == "table" then
            local lockedGlobal = ns.IsReadableString(LOCKED) and LOCKED or "Locked"
            for _, line in ipairs(tipData.lines) do
                local leftText = line and line.leftText
                if ns.IsReadableString(leftText) then
                    if leftText == lockedGlobal or string.find(leftText, lockedGlobal, 1, true) then
                        return true
                    end
                end
            end
        end
    end

    return isLockboxName(slotInfo and slotInfo.itemName)
end

local function checkUnauctionableMailItem(mailIndex, attachSlot, itemID, itemName)
    if not C_Item or type(C_Item.GetItemInfoInstant) ~= "function" then
        return false
    end

    local okInst, _, _, _, _, _, classID, subclassID = pcall(C_Item.GetItemInfoInstant, itemID)
    if not okInst or classID ~= ITEM_CLASS.Miscellaneous or subclassID ~= 0 then
        return false
    end

    if C_TooltipInfo and type(C_TooltipInfo.GetInboxItem) == "function" then
        local okTip, tipData = pcall(C_TooltipInfo.GetInboxItem, mailIndex, attachSlot)
        if okTip and type(tipData) == "table" and type(tipData.lines) == "table" then
            local lockedGlobal = ns.IsReadableString(LOCKED) and LOCKED or "Locked"
            for _, line in ipairs(tipData.lines) do
                local leftText = line and line.leftText
                if ns.IsReadableString(leftText) then
                    if leftText == lockedGlobal or string.find(leftText, lockedGlobal, 1, true) then
                        return true
                    end
                end
            end
        end
    end

    return isLockboxName(itemName)
end

function Inventory:ClassifyItem(classID, isCraftingReagent)
    if classID == ITEM_CLASS.Weapon or classID == ITEM_CLASS.Armor then
        return "equipment"
    end

    if classID == ITEM_CLASS.Tradegoods
        or classID == ITEM_CLASS.Gem
        or classID == ITEM_CLASS.Reagent
        or isCraftingReagent == true
    then
        return "materials"
    end

    if classID == ITEM_CLASS.Consumable or classID == ITEM_CLASS.ItemEnhancement then
        return "consumables"
    end

    return "other"
end

local function getCachedItemMetadata(itemRef)
    if not C_Item or type(C_Item.GetItemInfo) ~= "function" then
        return nil
    end

    local ok, itemName, itemLink, itemQuality, itemLevel, itemMinLevel,
        itemType, itemSubType, itemStackCount, itemEquipLoc, itemTexture,
        sellPrice, classID, subclassID, bindType, expacID, setID, isCraftingReagent
        = pcall(C_Item.GetItemInfo, itemRef)

    if not ok or not ns.IsReadableString(itemName) then
        return nil
    end

    return {
        name = itemName,
        link = ns.IsReadableString(itemLink) and itemLink or nil,
        quality = ns.IsReadableNumber(itemQuality) and itemQuality or nil,
        itemLevel = ns.IsReadableNumber(itemLevel) and itemLevel or nil,
        itemType = ns.IsReadableString(itemType) and itemType or "",
        itemSubType = ns.IsReadableString(itemSubType) and itemSubType or "",
        equipLoc = ns.IsReadableString(itemEquipLoc) and itemEquipLoc or "",
        sellPrice = ns.IsReadableNumber(sellPrice) and sellPrice or 0,
        classID = ns.IsReadableNumber(classID) and classID or nil,
        subclassID = ns.IsReadableNumber(subclassID) and subclassID or nil,
        bindType = ns.IsReadableNumber(bindType) and bindType or nil,
        isCraftingReagent = (isCraftingReagent == true),
    }
end

function Inventory:ScanBags(bagIDs, scope, reason, onComplete)
    if not C_Container or type(C_Container.GetContainerNumSlots) ~= "function"
        or type(C_Container.GetContainerItemInfo) ~= "function"
    then
        ns.Print("Inventory scan skipped: C_Container API unavailable.")
        return false
    end

    scope = scope or "carried"
    self.scanTokens[scope] = (self.scanTokens[scope] or 0) + 1
    local token = self.scanTokens[scope]

    local rawEntries = {}
    local pendingIDs = {}
    local pendingCount = 0
    local totalSlotsChecked = 0

    for _, bagID in ipairs(bagIDs) do
        local okSlots, numSlots = pcall(C_Container.GetContainerNumSlots, bagID)
        if okSlots and ns.IsReadableNumber(numSlots) and numSlots > 0 then
            totalSlotsChecked = totalSlotsChecked + numSlots
            for slot = 1, numSlots do
                local okInfo, info = pcall(C_Container.GetContainerItemInfo, bagID, slot)
                if okInfo and type(info) == "table" and ns.IsReadableNumber(info.itemID) then
                    local qty = ns.IsReadableNumber(info.stackCount) and info.stackCount or 1
                    local isSlotBound = checkSlotBound(bagID, slot, info)
                    local link = ns.IsReadableString(info.hyperlink) and info.hyperlink or nil
                    local fallbackName = ns.IsReadableString(info.itemName) and info.itemName or ("Item #" .. info.itemID)
                    local isConjured = (not isSlotBound) and ns.IsConjuredItem({
                        itemID = info.itemID,
                        link = link,
                        name = fallbackName,
                        bagID = bagID,
                        slot = slot,
                    }) or false
                    local isContainerExcluded = (not isSlotBound and not isConjured)
                        and checkUnauctionableContainer(bagID, slot, info.itemID, info) or false

                    local entry = {
                        bagID = bagID,
                        slot = slot,
                        itemID = info.itemID,
                        link = link,
                        fallbackName = fallbackName,
                        quantity = qty,
                        quality = ns.IsReadableNumber(info.quality) and info.quality or nil,
                        isSlotBound = isSlotBound,
                        isConjured = isConjured,
                        isContainerExcluded = isContainerExcluded,
                    }
                    table.insert(rawEntries, entry)

                    if not isSlotBound and not isConjured and not isContainerExcluded then
                        local meta = getCachedItemMetadata(link or info.itemID)
                        if not meta and not pendingIDs[info.itemID] then
                            pendingIDs[info.itemID] = true
                            pendingCount = pendingCount + 1
                            if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
                                pcall(C_Item.RequestLoadItemDataByID, info.itemID)
                            end
                        end
                    end
                end
            end
        end
    end

    local scanState = {
        token = token,
        scope = scope,
        reason = reason,
        totalSlotsChecked = totalSlotsChecked,
        entries = rawEntries,
        pendingIDs = pendingIDs,
        pendingCount = pendingCount,
        failedIDs = {},
        retryCount = 0,
        onComplete = onComplete,
    }
    self.activeScans[scope] = scanState

    if pendingCount == 0 then
        self:FinalizeScan(scanState)
    else
        self:ScheduleAsyncCheck(scope, token)
    end

    return true
end

function Inventory:ScanInbox(reason, onComplete)
    if type(GetInboxNumItems) ~= "function"
        or type(GetInboxHeaderInfo) ~= "function"
        or type(GetInboxItem) ~= "function"
    then
        return false
    end

    local okNum, numItems, totalItems = pcall(GetInboxNumItems)
    if not okNum or not ns.IsReadableNumber(numItems) then
        return false
    end
    totalItems = ns.IsReadableNumber(totalItems) and totalItems or numItems

    local scope = "mail"
    self.scanTokens[scope] = (self.scanTokens[scope] or 0) + 1
    local token = self.scanTokens[scope]

    local maxAttach = ns.IsReadableNumber(ATTACHMENTS_MAX_RECEIVE) and ATTACHMENTS_MAX_RECEIVE or 16
    local rawEntries = {}
    local pendingIDs = {}
    local pendingCount = 0
    local mailGold = 0
    local excludedCODCount = 0

    for mailIndex = 1, numItems do
        local okHdr, _, _, _, _, money, CODAmount, _, itemCount = pcall(GetInboxHeaderInfo, mailIndex)
        if okHdr then
            local isCOD = ns.IsReadableNumber(CODAmount) and CODAmount > 0
            if isCOD then
                excludedCODCount = excludedCODCount + 1
            else
                if ns.IsReadableNumber(money) and money > 0 then
                    mailGold = mailGold + money
                end

                if ns.IsReadableNumber(itemCount) and itemCount > 0 then
                    for slot = 1, maxAttach do
                        local okIt, itemName, itemID, _, count, quality = pcall(GetInboxItem, mailIndex, slot)
                        if okIt and ns.IsReadableNumber(itemID) then
                            local qty = (ns.IsReadableNumber(count) and count > 0) and count or 1
                            local link = nil
                            if type(GetInboxItemLink) == "function" then
                                local okL, l = pcall(GetInboxItemLink, mailIndex, slot)
                                if okL and ns.IsReadableString(l) then
                                    link = l
                                end
                            end

                            local fallbackName = ns.IsReadableString(itemName) and itemName or ("Item #" .. itemID)
                            local isConjured = ns.IsConjuredItem({
                                itemID = itemID,
                                link = link,
                                name = fallbackName,
                            })
                            local isContainerExcluded = (not isConjured)
                                and checkUnauctionableMailItem(mailIndex, slot, itemID, itemName) or false

                            local entry = {
                                bagID = -100 - mailIndex,
                                slot = slot,
                                itemID = itemID,
                                link = link,
                                fallbackName = fallbackName,
                                quantity = qty,
                                quality = ns.IsReadableNumber(quality) and quality or nil,
                                isSlotBound = false,
                                isConjured = isConjured,
                                isContainerExcluded = isContainerExcluded,
                            }
                            table.insert(rawEntries, entry)

                            if not isConjured and not isContainerExcluded then
                                local meta = getCachedItemMetadata(link or itemID)
                                if not meta and not pendingIDs[itemID] then
                                    pendingIDs[itemID] = true
                                    pendingCount = pendingCount + 1
                                    if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
                                        pcall(C_Item.RequestLoadItemDataByID, itemID)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local scanState = {
        token = token,
        scope = scope,
        reason = reason or "mail_open",
        totalSlotsChecked = numItems,
        entries = rawEntries,
        pendingIDs = pendingIDs,
        pendingCount = pendingCount,
        failedIDs = {},
        retryCount = 0,
        mailMeta = {
            mailGold = mailGold,
            numMails = numItems,
            totalMails = totalItems,
            isPartial = (totalItems > numItems),
            excludedCODCount = excludedCODCount,
        },
        onComplete = onComplete,
    }
    self.activeScans[scope] = scanState

    if pendingCount == 0 then
        self:FinalizeScan(scanState)
    else
        self:ScheduleAsyncCheck(scope, token)
    end

    return true
end

function Inventory:ScanOwnedAuctions(reason, onComplete)
    local useModern = (type(C_AuctionHouse) == "table"
        and type(C_AuctionHouse.GetNumOwnedAuctions) == "function"
        and type(C_AuctionHouse.GetOwnedAuctionInfo) == "function")
    local useClassic = (not useModern
        and type(GetNumAuctionItems) == "function"
        and type(GetAuctionItemInfo) == "function")

    if not useModern and not useClassic then
        return false
    end

    local scope = "auctions"
    self.scanTokens[scope] = (self.scanTokens[scope] or 0) + 1
    local token = self.scanTokens[scope]

    local rawEntries = {}
    local pendingIDs = {}
    local pendingCount = 0
    local numOwned = 0
    local activeCount = 0
    local soldSkipped = 0

    if useModern then
        local okNum, n = pcall(C_AuctionHouse.GetNumOwnedAuctions)
        if not okNum or not ns.IsReadableNumber(n) then
            return false
        end
        numOwned = n

        for i = 1, numOwned do
            local okInfo, info = pcall(C_AuctionHouse.GetOwnedAuctionInfo, i)
            if okInfo and type(info) == "table" then
                if info.status == 1 then
                    soldSkipped = soldSkipped + 1
                else
                    local itemID = (type(info.itemKey) == "table" and ns.IsReadableNumber(info.itemKey.itemID))
                        and info.itemKey.itemID or nil
                    local link = ns.IsReadableString(info.itemLink) and info.itemLink or nil
                    if not itemID and link then
                        itemID = tonumber(link:match("item:(%d+)"))
                    end
                    local qty = (ns.IsReadableNumber(info.quantity) and info.quantity > 0) and info.quantity or 1
                    if ns.IsReadableNumber(itemID) then
                        activeCount = activeCount + 1
                        local fallbackName = (link and link:match("|h%[(.-)%]|h")) or ("Item #" .. itemID)
                        local entry = {
                            itemID = itemID,
                            link = link,
                            quantity = qty,
                            isBound = false,
                            isConjured = false,
                            isContainerExcluded = false,
                            fallbackName = fallbackName,
                            fallbackQuality = nil,
                        }
                        table.insert(rawEntries, entry)
                        local meta = getCachedItemMetadata(link or itemID)
                        if not meta and not pendingIDs[itemID] then
                            pendingIDs[itemID] = true
                            pendingCount = pendingCount + 1
                            if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
                                pcall(C_Item.RequestLoadItemDataByID, itemID)
                            end
                        end
                    end
                end
            end
        end
    else
        local okNum, batchCount = pcall(GetNumAuctionItems, "owner")
        if not okNum or not ns.IsReadableNumber(batchCount) then
            return false
        end
        numOwned = batchCount

        for i = 1, numOwned do
            local okInfo, name, _, count, quality, _, _, _, _, _, _, _, _, _, _, _, saleStatus, itemID =
                pcall(GetAuctionItemInfo, "owner", i)
            if okInfo then
                if saleStatus == 1 then
                    soldSkipped = soldSkipped + 1
                else
                    local link = nil
                    if type(GetAuctionItemLink) == "function" then
                        local okL, l = pcall(GetAuctionItemLink, "owner", i)
                        if okL and ns.IsReadableString(l) then
                            link = l
                        end
                    end
                    if not ns.IsReadableNumber(itemID) and link then
                        itemID = tonumber(link:match("item:(%d+)"))
                    end
                    local qty = (ns.IsReadableNumber(count) and count > 0) and count or 1
                    if ns.IsReadableNumber(itemID) then
                        activeCount = activeCount + 1
                        local fallbackName = ns.IsReadableString(name) and name or ("Item #" .. itemID)
                        local entry = {
                            itemID = itemID,
                            link = link,
                            quantity = qty,
                            isBound = false,
                            isConjured = false,
                            isContainerExcluded = false,
                            fallbackName = fallbackName,
                            fallbackQuality = quality,
                        }
                        table.insert(rawEntries, entry)
                        local meta = getCachedItemMetadata(link or itemID)
                        if not meta and not pendingIDs[itemID] then
                            pendingIDs[itemID] = true
                            pendingCount = pendingCount + 1
                            if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
                                pcall(C_Item.RequestLoadItemDataByID, itemID)
                            end
                        end
                    end
                end
            end
        end
    end

    local scanState = {
        token = token,
        scope = scope,
        reason = reason or "ah_update",
        totalSlotsChecked = numOwned,
        entries = rawEntries,
        pendingIDs = pendingIDs,
        pendingCount = pendingCount,
        failedIDs = {},
        retryCount = 0,
        auctionMeta = {
            activeListings = activeCount,
            soldSkipped = soldSkipped,
            totalOwned = numOwned,
        },
        onComplete = onComplete,
    }
    self.activeScans[scope] = scanState

    if pendingCount == 0 then
        self:FinalizeScan(scanState)
    else
        self:ScheduleAsyncCheck(scope, token)
    end

    return true
end

function Inventory:OnItemDataLoadResult(itemID, success)
    if not ns.IsReadableNumber(itemID) then
        return
    end

    local readyToFinalize = {}
    for _, scan in pairs(self.activeScans) do
        if scan.pendingIDs[itemID] then
            scan.pendingIDs[itemID] = nil
            scan.pendingCount = math.max(0, scan.pendingCount - 1)
            if not success then
                scan.failedIDs[itemID] = true
            end
            if scan.pendingCount == 0 then
                table.insert(readyToFinalize, scan)
            end
        end
    end

    for _, scan in ipairs(readyToFinalize) do
        self:FinalizeScan(scan)
    end
end

function Inventory:ScheduleAsyncCheck(scope, token)
    if not C_Timer or type(C_Timer.After) ~= "function" then
        local scan = self.activeScans[scope]
        if scan and scan.token == token then
            self:FinalizeScan(scan)
        end
        return
    end

    C_Timer.After(ASYNC_TIMEOUT_SECONDS, function()
        local scan = self.activeScans[scope]
        if not scan or scan.token ~= token then
            return
        end

        local stillMissing = {}
        local missingCount = 0
        for itemID in pairs(scan.pendingIDs) do
            if not getCachedItemMetadata(itemID) then
                stillMissing[itemID] = true
                missingCount = missingCount + 1
            end
        end

        scan.pendingIDs = stillMissing
        scan.pendingCount = missingCount

        if missingCount == 0 then
            self:FinalizeScan(scan)
            return
        end

        if scan.retryCount < MAX_ASYNC_RETRIES then
            scan.retryCount = scan.retryCount + 1
            for itemID in pairs(stillMissing) do
                if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
                    pcall(C_Item.RequestLoadItemDataByID, itemID)
                end
            end
            self:ScheduleAsyncCheck(scope, token)
        else
            self:FinalizeScan(scan)
        end
    end)
end

function Inventory:FinalizeScan(scanState)
    local active = self.activeScans[scanState.scope]
    if not active or active.token ~= scanState.token then
        return
    end
    self.activeScans[scanState.scope] = nil

    local aggregated = {}
    local unresolved = {}

    local stats = {
        totalSlotsChecked = scanState.totalSlotsChecked or 0,
        totalTradableQty = 0,
        uniqueTradableItems = 0,
        excludedBoundQty = 0,
        excludedPoorQty = 0,
        excludedConjuredQty = 0,
        excludedContainerQty = 0,
        unresolvedCount = 0,
        byCategoryQty = { equipment = 0, materials = 0, consumables = 0, other = 0 },
        byCategoryUnique = { equipment = 0, materials = 0, consumables = 0, other = 0 },
    }

    for _, entry in ipairs(scanState.entries) do
        if entry.isSlotBound then
            stats.excludedBoundQty = stats.excludedBoundQty + entry.quantity
        elseif entry.isConjured then
            stats.excludedConjuredQty = stats.excludedConjuredQty + entry.quantity
        elseif entry.isContainerExcluded then
            stats.excludedContainerQty = stats.excludedContainerQty + entry.quantity
        else
            local meta = getCachedItemMetadata(entry.link or entry.itemID)
            if not meta then
                stats.unresolvedCount = stats.unresolvedCount + 1
                table.insert(unresolved, {
                    itemID = entry.itemID,
                    name = entry.fallbackName,
                    quantity = entry.quantity,
                    bagID = entry.bagID,
                    slot = entry.slot,
                })
            else
                local bindType = meta.bindType
                local classID = meta.classID
                local quality = meta.quality ~= nil and meta.quality or entry.quality

                if bindType and NON_TRADABLE_BIND_TYPES[bindType] then
                    stats.excludedBoundQty = stats.excludedBoundQty + entry.quantity
                elseif ns.IsConjuredItem({ itemID = entry.itemID, link = meta.link or entry.link, name = meta.name }) then
                    stats.excludedConjuredQty = stats.excludedConjuredQty + entry.quantity
                elseif quality == 0 then
                    stats.excludedPoorQty = stats.excludedPoorQty + entry.quantity
                else
                    local category = self:ClassifyItem(classID, meta.isCraftingReagent)
                    local itemKey = meta.link or entry.link or tostring(entry.itemID)

                    local existing = aggregated[itemKey]
                    if existing then
                        existing.quantity = existing.quantity + entry.quantity
                    else
                        aggregated[itemKey] = {
                            itemID = entry.itemID,
                            name = meta.name,
                            link = meta.link or entry.link,
                            quantity = entry.quantity,
                            category = category,
                            classID = classID,
                            subclassID = meta.subclassID,
                            itemType = meta.itemType,
                            itemSubType = meta.itemSubType,
                            bindType = bindType,
                            quality = quality,
                            tradable = true,
                        }
                        stats.uniqueTradableItems = stats.uniqueTradableItems + 1
                        stats.byCategoryUnique[category] = stats.byCategoryUnique[category] + 1
                    end

                    stats.totalTradableQty = stats.totalTradableQty + entry.quantity
                    stats.byCategoryQty[category] = stats.byCategoryQty[category] + entry.quantity
                end
            end
        end
    end

    local itemList = {}
    for _, item in pairs(aggregated) do
        table.insert(itemList, item)
    end
    table.sort(itemList, function(a, b)
        if a.category ~= b.category then
            return a.category < b.category
        end
        if a.name ~= b.name then
            return a.name < b.name
        end
        return (a.itemID or 0) < (b.itemID or 0)
    end)

    local result = {
        scope = scanState.scope,
        reason = scanState.reason,
        scannedAt = time(),
        items = itemList,
        stats = stats,
        unresolvedItems = unresolved,
        mailMeta = scanState.mailMeta,
        auctionMeta = scanState.auctionMeta,
    }

    if type(scanState.onComplete) == "function" then
        scanState.onComplete(result)
    end
end