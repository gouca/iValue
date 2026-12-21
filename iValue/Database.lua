local _, ns = ...

local Database = {}
ns.Database = Database

local SCHEMA_VERSION = 11
local FALLBACK_REALM = "Forever"
local SEEN_INVOICE_TTL_SECONDS = 35 * 86400
local RETENTION_DAYS = 30

local DEFAULT_UI_LAYOUT = {
    point = "CENTER",
    relativePoint = "CENTER",
    x = 0,
    y = 0,
    width = 720,
    height = 380,
    bgAlpha = 0.25,
    minimapShown = true,
    minimapAngle = 225,
}

local DEFAULT_SETTINGS = {
    staleDays = 7,
    exportUnit = "gold",
    exportDecimalSep = ".",
    lastExportedTimestamp = 0,
    lastExportedAt = nil,
    lastExportedTxTimestamp = 0,
    lastExportedTxAt = nil,
    lastExportedTxID = 0,
    lastExportedItemDate = "",
    lastExportedItemAt = nil,
    exportsSincePrune = 0,
    totalExportCount = 0,
    lastPrunedAt = nil,
    lastAuctionatorUpdateAt = 0,
    nextTxID = 1,
    installId = nil,
}

local function copyTable(src)
    local dst = {}
    for k, v in pairs(src) do
        dst[k] = v
    end
    return dst
end

local function clamp(value, minVal, maxVal)
    if value < minVal then
        return minVal
    elseif value > maxVal then
        return maxVal
    end
    return value
end

function Database:Init()
    if type(iValueDB) ~= "table" then
        iValueDB = {}
    end

    iValueDB.schemaVersion = SCHEMA_VERSION

    if type(iValueDB.ui) ~= "table" then
        iValueDB.ui = copyTable(DEFAULT_UI_LAYOUT)
    else
        for k, v in pairs(DEFAULT_UI_LAYOUT) do
            if iValueDB.ui[k] == nil then
                iValueDB.ui[k] = v
            end
        end
    end

    if type(iValueDB.settings) ~= "table" then
        iValueDB.settings = copyTable(DEFAULT_SETTINGS)
    else
        for k, v in pairs(DEFAULT_SETTINGS) do
            if iValueDB.settings[k] == nil then
                iValueDB.settings[k] = v
            end
        end
    end

    if type(iValueDB.characters) ~= "table" then
        iValueDB.characters = {}
    end

    if type(iValueDB.transactions) ~= "table" then
        iValueDB.transactions = {}
    end

    if type(iValueDB.seenInvoices) ~= "table" then
        iValueDB.seenInvoices = {}
    end

    if type(iValueDB.itemCatalog) ~= "table" then
        iValueDB.itemCatalog = {}
    end
    if type(iValueDB.itemHistory) ~= "table" then
        iValueDB.itemHistory = {}
    end

    self.db = iValueDB
    self.sessionLoginRecorded = {}

    self:BackfillInitialSnapshots()
    self:PruneSeenInvoices()
    self:EnsureInstallID()
    self:DeduplicateAHPlaceholderInvoices()
end

function Database:BackfillInitialSnapshots()
    if not self.db or type(self.db.characters) ~= "table" then
        return 0
    end

    local seeded = 0
    for _, record in pairs(self.db.characters) do
        if type(record.snapshots) ~= "table" then
            record.snapshots = {}
        end

        local hasValuation = (record.inventory and record.inventory.valuation)
            or (record.bank and record.bank.valuation)
            or (record.mail and record.mail.valuation)

        if #record.snapshots == 0 and hasValuation then
            local w = self:GetCharacterWealth(record)
            local ts = math.max(
                record.lastInventoryScan or 0,
                record.lastBankScan or 0,
                record.lastMailScan or 0,
                record.goldUpdatedAt or 0,
                record.lastLogin or 0
            )
            if ts <= 0 then
                ts = time()
            end

            table.insert(record.snapshots, {
                timestamp = ts,
                reason = "migrated",
                character = record.name,
                realm = record.realm or FALLBACK_REALM,
                gold = w.gold,
                equipment = w.equipment,
                materials = w.materials,
                consumables = w.consumables,
                other = w.other,
                inventoryValue = w.inventoryValue,
                bankValue = w.hasBankData and w.bankValue or nil,
                hasBankData = w.hasBankData,
                mailValue = w.hasMailData and w.mailValue or nil,
                mailGold = w.hasMailData and w.mailGold or nil,
                mailItemsValue = w.hasMailData and w.mailItemsValue or nil,
                hasMailData = w.hasMailData,
                totalWealth = w.totalWealth,
                missingPriceUnique = w.missingPriceUnique,
                stalePriceUnique = w.stalePriceUnique,
            })
            seeded = seeded + 1
        end
    end

    return seeded
end

function Database:PruneSeenInvoices()
    if not self.db or type(self.db.seenInvoices) ~= "table" then
        return
    end
    local cutoff = time() - SEEN_INVOICE_TTL_SECONDS
    local kept = {}
    for _, entry in ipairs(self.db.seenInvoices) do
        if type(entry) == "table" and (entry.loggedAt or 0) >= cutoff then
            table.insert(kept, entry)
        end
    end
    self.db.seenInvoices = kept
end

function Database:DeduplicateAHPlaceholderInvoices()
    if not self.db or type(self.db.transactions) ~= "table" then
        return 0
    end

    local txs = self.db.transactions
    local toRemove = {}
    local usedNamed = {}

    for i, txA in ipairs(txs) do
        if txA.txType == "AH_BUY" and txA.partner == "Auction House" then
            local itemA = txA.itemsReceived and txA.itemsReceived[1]
            if itemA then
                for j, txB in ipairs(txs) do
                    if i ~= j and not usedNamed[j]
                        and txB.txType == "AH_BUY"
                        and txB.partner ~= "Auction House"
                        and txA.character == txB.character
                        and txA.goldGiven == txB.goldGiven
                        and math.abs((txA.timestamp or 0) - (txB.timestamp or 0)) <= 120
                    then
                        local itemB = txB.itemsReceived and txB.itemsReceived[1]
                        if itemB
                            and itemA.itemID == itemB.itemID
                            and itemA.name == itemB.name
                            and itemA.quantity == itemB.quantity
                        then
                            toRemove[i] = true
                            usedNamed[j] = true
                            break
                        end
                    end
                end
            end
        end
    end

    local removed = 0
    if next(toRemove) then
        local kept = {}
        for i, tx in ipairs(txs) do
            if toRemove[i] then
                removed = removed + 1
            else
                table.insert(kept, tx)
            end
        end
        self.db.transactions = kept

        local seen = self.db.seenInvoices or {}
        local seenRemove = {}
        local seenNamedUsed = {}
        for i, sA in ipairs(seen) do
            if sA.seller == "Auction House" then
                for j, sB in ipairs(seen) do
                    if i ~= j and not seenNamedUsed[j]
                        and sB.seller ~= "Auction House"
                        and sA.charKey == sB.charKey
                        and sA.itemID == sB.itemID
                        and sA.itemName == sB.itemName
                        and sA.qty == sB.qty
                        and sA.pricePaid == sB.pricePaid
                        and math.abs((sA.expiryTs or 0) - (sB.expiryTs or 0)) <= 120
                    then
                        seenRemove[i] = true
                        seenNamedUsed[j] = true
                        break
                    end
                end
            end
        end
        if next(seenRemove) then
            local keptSeen = {}
            for i, s in ipairs(seen) do
                if not seenRemove[i] then
                    table.insert(keptSeen, s)
                end
            end
            self.db.seenInvoices = keptSeen
        end
    end

    return removed
end

-------------------------------------------------------------------------------
-- Database Maintenance: Auto-Prune Every 2 Exports & Full Reset Data
-------------------------------------------------------------------------------

-- Prunes accumulated historical logs to keep SavedVariables fast and tiny:
--   - Keeps each character's current gold, inventory, bank, mail & latest 1 snapshot
--   - Clears exported transactions (preserves seenInvoices so unlooted AH mail won't duplicate)
--   - Keeps only the latest 1 calendar day in itemHistory as baseline for Mayday movers
--   - Removes orphaned entries from itemCatalog
function Database:GenerateInstallID()
    local chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    local seed = (time() or 0) + math.floor(((type(GetTime) == "function" and GetTime()) or 0) * 1000)
    local out = {}
    for i = 1, 6 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        local idx = (math.floor(seed / 65536) % #chars) + 1
        table.insert(out, chars:sub(idx, idx))
    end
    return "IV-" .. table.concat(out)
end

function Database:EnsureInstallID()
    if not self.db or type(self.db.settings) ~= "table" then
        return "IV-000000"
    end
    if not ns.IsReadableString(self.db.settings.installId) or self.db.settings.installId == "" then
        self.db.settings.installId = self:GenerateInstallID()
    end
    return self.db.settings.installId
end

function Database:GetInstallID()
    return self:EnsureInstallID()
end

function Database:RecordGoldFlow(source, deltaCopper)
    if not self.db or not ns.IsReadableNumber(deltaCopper) or deltaCopper == 0 then
        return false
    end
    local record = self:EnsureCurrentCharacter("money")
    if not record then
        return false
    end
    if type(record.goldFlow) ~= "table" then
        record.goldFlow = {}
    end
    local today = ns.GetTodayDateKey()
    if type(record.goldFlow[today]) ~= "table" then
        record.goldFlow[today] = {}
    end
    local src = ns.IsReadableString(source) and source or "Other"
    local bucket = record.goldFlow[today][src]
    if type(bucket) ~= "table" then
        bucket = { income = 0, expense = 0, count = 0 }
        record.goldFlow[today][src] = bucket
    end
    if deltaCopper > 0 then
        bucket.income = (bucket.income or 0) + deltaCopper
    else
        bucket.expense = (bucket.expense or 0) + math.abs(deltaCopper)
    end
    bucket.count = (bucket.count or 0) + 1
    return true
end

-- Safe 30-day rolling retention: prunes only records older than RETENTION_DAYS
-- while ALWAYS preserving at least the latest snapshot per character and latest daily item ledger.
function Database:PruneOldHistory()
    if not self.db then
        return { snapshots = 0, transactions = 0, itemDays = 0, goldFlowDays = 0, catalog = 0 }
    end

    local now = time()
    local cutoffTs = now - (RETENTION_DAYS * 86400)
    local cutoffDate = date("%Y-%m-%d", cutoffTs)

    local prunedSnapshots = 0
    local prunedGoldFlowDays = 0

    for _, record in pairs(self.db.characters or {}) do
        if type(record.snapshots) == "table" and #record.snapshots > 1 then
            local kept = {}
            for i = 1, #record.snapshots do
                local snap = record.snapshots[i]
                local ts = tonumber(snap and snap.timestamp) or 0
                if ts >= cutoffTs or i == #record.snapshots then
                    table.insert(kept, snap)
                else
                    prunedSnapshots = prunedSnapshots + 1
                end
            end
            record.snapshots = kept
        end

        if type(record.goldFlow) == "table" then
            for dateKey in pairs(record.goldFlow) do
                if type(dateKey) == "string" and dateKey < cutoffDate then
                    record.goldFlow[dateKey] = nil
                    prunedGoldFlowDays = prunedGoldFlowDays + 1
                end
            end
        end
    end

    local prunedTx = 0
    if type(self.db.transactions) == "table" and #self.db.transactions > 0 then
        local keptTx = {}
        for _, tx in ipairs(self.db.transactions) do
            local ts = tonumber(tx and tx.timestamp) or 0
            if ts >= cutoffTs then
                table.insert(keptTx, tx)
            else
                prunedTx = prunedTx + 1
            end
        end
        self.db.transactions = keptTx
    end

    local dates = self:GetSortedItemHistoryDates()
    local prunedItemDays = 0
    if #dates > 1 then
        local latestDate = dates[#dates]
        for i = 1, #dates - 1 do
            if dates[i] < cutoffDate then
                self.db.itemHistory[dates[i]] = nil
                prunedItemDays = prunedItemDays + 1
            end
        end
        self.db.itemHistory[latestDate] = self.db.itemHistory[latestDate] or {}
    end

    local referenced = {}
    local function markContainer(container)
        if container and type(container.items) == "table" then
            for _, item in ipairs(container.items) do
                if ns.IsReadableNumber(item.itemID) then
                    referenced[item.itemID] = true
                end
            end
        end
    end
    for _, record in pairs(self.db.characters or {}) do
        markContainer(record.inventory)
        markContainer(record.bank)
        markContainer(record.mail)
        markContainer(record.auctions)
        markContainer(record.transit)
    end
    for _, dayMap in pairs(self.db.itemHistory or {}) do
        if type(dayMap) == "table" then
            for itemID in pairs(dayMap) do
                referenced[itemID] = true
            end
        end
    end

    local prunedCatalog = 0
    for itemID in pairs(self.db.itemCatalog or {}) do
        if not referenced[itemID] then
            self.db.itemCatalog[itemID] = nil
            prunedCatalog = prunedCatalog + 1
        end
    end

    self.db.settings.lastPrunedAt = now

    return {
        snapshots = prunedSnapshots,
        transactions = prunedTx,
        itemDays = prunedItemDays,
        goldFlowDays = prunedGoldFlowDays,
        catalog = prunedCatalog,
    }
end

function Database:PruneHistoricalData()
    return self:PruneOldHistory()
end

function Database:RecordCompletedExport()
    if not self.db then
        return false, nil
    end

    local s = self.db.settings
    local now = time()
    s.totalExportCount = (tonumber(s.totalExportCount) or 0) + 1
    s.lastExportedAt = now
    s.lastExportedTimestamp = now

    local stats = self:PruneOldHistory()
    local didPrune = (stats.snapshots + stats.transactions + stats.itemDays + stats.goldFlowDays) > 0
    return didPrune, stats
end

-- Completely clears all tracked character data, snapshots, trades, and item history
-- while preserving UI window position, opacity, and minimap button settings.
function Database:ResetAllData()
    if not self.db then
        return
    end

    self.db.characters = {}
    self.db.transactions = {}
    self.db.seenInvoices = {}
    self.db.itemCatalog = {}
    self.db.itemHistory = {}

    local s = self.db.settings
    s.lastExportedTimestamp = 0
    s.lastExportedAt = nil
    s.lastExportedTxTimestamp = 0
    s.lastExportedTxAt = nil
    s.lastExportedTxID = 0
    s.lastExportedItemDate = ""
    s.lastExportedItemAt = nil
    s.exportsSincePrune = 0
    s.totalExportCount = 0
    s.lastPrunedAt = nil
    s.nextTxID = 1

    self.sessionLoginRecorded = {}
    self:EnsureCurrentCharacter("login")
    self:UpdateCurrentGold(ns.goldState.settled)
end

-------------------------------------------------------------------------------
-- Daily Per-Item History Ledger (Compact, Suffix-Agnostic, Account-Wide)
-------------------------------------------------------------------------------

function Database:GetSortedItemHistoryDates()
    local dates = {}
    if not self.db or type(self.db.itemHistory) ~= "table" then
        return dates
    end
    for dateKey, entries in pairs(self.db.itemHistory) do
        if type(dateKey) == "string" and type(entries) == "table" and next(entries) ~= nil then
            table.insert(dates, dateKey)
        end
    end
    table.sort(dates)
    return dates
end

function Database:GetItemCatalog()
    return (self.db and self.db.itemCatalog) or {}
end

function Database:GetItemHistory()
    return (self.db and self.db.itemHistory) or {}
end

function Database:GetItemHistoryStats()
    local dates = self:GetSortedItemHistoryDates()
    local catalogCount = 0
    for _ in pairs(self:GetItemCatalog()) do
        catalogCount = catalogCount + 1
    end

    local totalEntries = 0
    local hist = self:GetItemHistory()
    for _, d in ipairs(dates) do
        for _ in pairs(hist[d]) do
            totalEntries = totalEntries + 1
        end
    end

    return {
        dayCount = #dates,
        catalogCount = catalogCount,
        totalEntries = totalEntries,
        latestDate = (#dates > 0) and dates[#dates] or nil,
    }
end

function Database:RecordDailyItemLedger()
    if not self.db or type(self.db.characters) ~= "table" then
        return 0
    end

    local today = ns.GetTodayDateKey()
    local catalog = self.db.itemCatalog
    local history = self.db.itemHistory

    local aggregated = {}
    local itemCount = 0

    local function collectContainer(container)
        if not container or type(container.items) ~= "table" then
            return
        end
        for _, item in ipairs(container.items) do
            local itemID = item.itemID
            local qty = ns.IsReadableNumber(item.quantity) and item.quantity or 0
            if ns.IsReadableNumber(itemID) and qty > 0 then
                local existing = aggregated[itemID]
                if not existing then
                    existing = { qty = 0, unitPrice = nil }
                    aggregated[itemID] = existing
                    itemCount = itemCount + 1
                end
                existing.qty = existing.qty + qty

                if ns.IsReadableNumber(item.unitPrice) and item.unitPrice > 0 then
                    if not existing.unitPrice or item.priceStatus == "valid" then
                        existing.unitPrice = item.unitPrice
                    end
                end

                local catEntry = catalog[itemID]
                local cleanCat = (item.category == "enhancements") and "consumables" or (item.category or "other")
                if not catEntry then
                    catalog[itemID] = {
                        name = ns.IsReadableString(item.name) and item.name or ("Item #" .. itemID),
                        category = cleanCat,
                    }
                else
                    if ns.IsReadableString(item.name) and catEntry.name == ("Item #" .. itemID) then
                        catEntry.name = item.name
                    end
                    if cleanCat and catEntry.category ~= cleanCat then
                        catEntry.category = cleanCat
                    end
                end
            end
        end
    end

    for _, record in pairs(self.db.characters) do
        collectContainer(record.inventory)
        collectContainer(record.bank)
        collectContainer(record.mail)
        collectContainer(record.auctions)
        collectContainer(record.transit)
    end

    if itemCount == 0 and history[today] == nil then
        return 0
    end

    local prevDate = nil
    for dateKey, entries in pairs(history) do
        if type(dateKey) == "string" and dateKey < today and type(entries) == "table" and next(entries) ~= nil then
            if not prevDate or dateKey > prevDate then
                prevDate = dateKey
            end
        end
    end

    local todayTable = {}
    for itemID, data in pairs(aggregated) do
        todayTable[itemID] = {
            qty = data.qty,
            unitPrice = data.unitPrice,
        }
    end

    if prevDate and history[prevDate] then
        for itemID, prevEntry in pairs(history[prevDate]) do
            if (prevEntry.qty or 0) > 0 and not todayTable[itemID] then
                local currentPrice = nil
                if ns.Pricing and ns.Pricing:IsAvailable() then
                    local p = ns.Pricing:LookupItem(itemID, nil)
                    if ns.IsReadableNumber(p) and p > 0 then
                        currentPrice = p
                    end
                end
                todayTable[itemID] = {
                    qty = 0,
                    unitPrice = currentPrice or prevEntry.unitPrice,
                }
                itemCount = itemCount + 1
            end
        end
    end

    history[today] = todayTable
    return itemCount
end

-------------------------------------------------------------------------------
-- Character Identity & Gold / Container Persistence
-------------------------------------------------------------------------------

function Database:GetCurrentCharacterKey()
    if type(UnitName) ~= "function" then
        return nil, nil, nil
    end

    local firstName, secondName = UnitName("player")
    if not ns.IsReadableString(firstName) then
        return nil, nil, nil
    end

    local fullName = firstName
    if ns.IsReadableString(secondName) and not string.find(firstName, secondName, 1, true) then
        fullName = firstName .. " " .. secondName
    end

    local realm = nil
    if type(GetRealmName) == "function" then
        local r = GetRealmName()
        if ns.IsReadableString(r) then
            realm = r
        end
    end
    if not realm and type(GetNormalizedRealmName) == "function" then
        local nr = GetNormalizedRealmName()
        if ns.IsReadableString(nr) then
            realm = nr
        end
    end
    if not realm then
        realm = FALLBACK_REALM
    end

    return realm .. "-" .. fullName, fullName, realm
end

function Database:EnsureCurrentCharacter(reason)
    if not self.db then
        return nil
    end

    local key, name, realm = self:GetCurrentCharacterKey()
    if not key then
        return nil
    end

    local now = time()
    local className, classFile = UnitClass("player")
    local faction = UnitFactionGroup and select(1, UnitFactionGroup("player")) or nil

    if not ns.IsReadableString(className) then className = nil end
    if not ns.IsReadableString(classFile) then classFile = nil end
    if not ns.IsReadableString(faction) then faction = nil end

    local record = self.db.characters[key]
    if not record then
        record = {
            key = key,
            name = name,
            realm = realm,
            className = className or "Unknown",
            classFile = classFile or "PRIEST",
            faction = faction or "Unknown",
            firstLogin = now,
            lastLogin = now,
            lastLogout = nil,

            gold = 0,
            goldUpdatedAt = nil,

            lastInventoryScan = nil,
            lastBankScan = nil,
            lastMailScan = nil,

            inventory = nil,
            bank = nil,
            mail = nil,

            snapshots = {},
        }
        self.db.characters[key] = record
        self.sessionLoginRecorded[key] = true
    else
        record.name = name
        record.realm = realm
        record.className = className or record.className
        record.classFile = classFile or record.classFile
        if faction then
            record.faction = faction
        end
        if reason == "login" and not self.sessionLoginRecorded[key] then
            record.lastLogin = now
            self.sessionLoginRecorded[key] = true
        end
        if type(record.snapshots) ~= "table" then
            record.snapshots = {}
        end
    end

    self:UpdateCurrentGold(false)
    return record
end

Database.RegisterCurrentCharacter = Database.EnsureCurrentCharacter

function Database:GetCurrentCharacterRecord()
    if not self.db then
        return nil
    end
    local key = self:GetCurrentCharacterKey()
    if not key then
        return nil
    end
    return self.db.characters[key]
end

function Database:GetAllCharacters()
    return (self.db and self.db.characters) or {}
end

function Database:UpdateCurrentGold(allowZero)
    if not self.db then
        return
    end

    local record = self:GetCurrentCharacterRecord()
    if not record then
        return
    end

    local currentGold = type(GetMoney) == "function" and GetMoney() or nil
    if not ns.IsReadableNumber(currentGold) then
        return
    end

    local canWriteZero = allowZero
        or ns.goldState.settled
        or ns.goldState.seenMoneyEvent
        or record.gold == nil
        or record.gold == 0

    local prevGold = ns.IsReadableNumber(record.gold) and record.gold or nil
    if currentGold > 0 or canWriteZero then
        record.gold = currentGold
        record.goldUpdatedAt = time()
        if prevGold ~= nil then
            return currentGold - prevGold
        end
    end
    return 0
end

function Database:SaveInventoryScan(scanResult)
    if not self.db or type(scanResult) ~= "table" then
        return false
    end

    local record = self:EnsureCurrentCharacter("scan")
    if not record then
        return false
    end

    record.inventory = {
        scannedAt = scanResult.scannedAt,
        reason = scanResult.reason,
        items = scanResult.items,
        stats = scanResult.stats,
        valuation = scanResult.valuation,
        unresolvedItems = scanResult.unresolvedItems,
    }
    record.lastInventoryScan = scanResult.scannedAt
    return true
end

function Database:SaveBankScan(scanResult)
    if not self.db or type(scanResult) ~= "table" then
        return false
    end

    local record = self:EnsureCurrentCharacter("bank_scan")
    if not record then
        return false
    end

    record.bank = {
        scannedAt = scanResult.scannedAt,
        reason = scanResult.reason,
        items = scanResult.items,
        stats = scanResult.stats,
        valuation = scanResult.valuation,
        unresolvedItems = scanResult.unresolvedItems,
    }
    record.lastBankScan = scanResult.scannedAt
    return true
end

function Database:SaveMailScan(scanResult)
    if not self.db or type(scanResult) ~= "table" then
        return false
    end

    local record = self:EnsureCurrentCharacter("mail_scan")
    if not record then
        return false
    end

    local meta = scanResult.mailMeta or {}
    record.mail = {
        scannedAt = scanResult.scannedAt,
        reason = scanResult.reason,
        mailGold = meta.mailGold or 0,
        numMails = meta.numMails or 0,
        totalMails = meta.totalMails or 0,
        isPartial = (meta.isPartial == true),
        excludedCODCount = meta.excludedCODCount or 0,
        items = scanResult.items,
        stats = scanResult.stats,
        valuation = scanResult.valuation,
        unresolvedItems = scanResult.unresolvedItems,
    }
    record.lastMailScan = scanResult.scannedAt
    record.transit = nil
    return true
end

function Database:SaveAuctionScan(scanResult)
    if not self.db or type(scanResult) ~= "table" then
        return false
    end

    local record = self:EnsureCurrentCharacter("ah_scan")
    if not record then
        return false
    end

    local meta = scanResult.auctionMeta or {}
    record.auctions = {
        scannedAt = scanResult.scannedAt,
        reason = scanResult.reason,
        activeListings = meta.activeListings or 0,
        soldSkipped = meta.soldSkipped or 0,
        items = scanResult.items,
        stats = scanResult.stats,
        valuation = scanResult.valuation,
        unresolvedItems = scanResult.unresolvedItems,
    }
    record.lastAuctionScan = scanResult.scannedAt
    return true
end

function Database:FindTrackedCharacterByName(targetName, senderRealm)
    if not self.db or type(self.db.characters) ~= "table" or not ns.IsReadableString(targetName) then
        return nil
    end
    local raw = targetName:gsub("^%s+", ""):gsub("%s+$", "")
    if raw == "" then
        return nil
    end
    local namePart, realmPart = raw:match("^([^%-]+)%-(.+)$")
    local wantName = (namePart or raw):lower()
    local wantRealm = (realmPart or senderRealm or ""):lower():gsub("[%s%-']", "")

    local fallbackMatch = nil
    for _, record in pairs(self.db.characters) do
        local rName = ns.IsReadableString(record.name) and record.name:lower() or ""
        if rName == wantName then
            local rRealm = (ns.IsReadableString(record.realm) and record.realm or ""):lower():gsub("[%s%-']", "")
            if wantRealm == "" or rRealm == wantRealm then
                return record
            end
            fallbackMatch = record
        end
    end
    return fallbackMatch
end

function Database:RecordOutgoingTransit(pending)
    if not self.db or type(pending) ~= "table" then
        return false
    end

    local curKey, _, curRealm = self:GetCurrentCharacterKey()
    local target = self:FindTrackedCharacterByName(pending.recipient, curRealm)
    if not target or target.key == curKey then
        return false
    end

    local sentGold = ns.IsReadableNumber(pending.gold) and pending.gold or 0
    local sentItems = type(pending.items) == "table" and pending.items or {}
    if sentGold <= 0 and #sentItems == 0 then
        return false
    end

    local now = time()
    local transit = target.transit
    if type(transit) ~= "table" then
        transit = {
            scannedAt = now,
            mailGold = 0,
            items = {},
        }
        target.transit = transit
    end
    transit.scannedAt = now
    transit.mailGold = (transit.mailGold or 0) + sentGold

    local byID = {}
    for _, existing in ipairs(transit.items) do
        if ns.IsReadableNumber(existing.itemID) then
            byID[existing.itemID] = existing
        end
    end

    for _, it in ipairs(sentItems) do
        if ns.IsReadableNumber(it.itemID) and ns.IsReadableNumber(it.quantity) and it.quantity > 0 then
            local ex = byID[it.itemID]
            if ex then
                ex.quantity = (ex.quantity or 0) + it.quantity
            else
                local entry = {
                    itemID = it.itemID,
                    name = it.name or ("Item #" .. it.itemID),
                    link = it.link,
                    category = it.category or "other",
                    quantity = it.quantity,
                }
                table.insert(transit.items, entry)
                byID[it.itemID] = entry
            end
        end
    end

    if ns.Pricing and type(ns.Pricing.ValueItemList) == "function" then
        transit.valuation = ns.Pricing:ValueItemList(transit.items)
    end

    return true
end

function Database:GetLatestSnapshot(record)
    if not record or type(record.snapshots) ~= "table" or #record.snapshots == 0 then
        return nil
    end
    return record.snapshots[#record.snapshots]
end

function Database:AppendSnapshot(record, snapshot)
    if not record or type(snapshot) ~= "table" then
        return false
    end
    if type(record.snapshots) ~= "table" then
        record.snapshots = {}
    end
    table.insert(record.snapshots, snapshot)
    return true
end

-------------------------------------------------------------------------------
-- Transactions Ledger
-------------------------------------------------------------------------------

function Database:AddTransaction(tx)
    if not self.db or type(tx) ~= "table" then
        return nil
    end
    if type(self.db.transactions) ~= "table" then
        self.db.transactions = {}
    end

    local nextID = tonumber(self.db.settings.nextTxID) or (#self.db.transactions + 1)
    tx.id = nextID
    self.db.settings.nextTxID = nextID + 1

    table.insert(self.db.transactions, tx)
    return tx
end

function Database:GetTransactions()
    return (self.db and self.db.transactions) or {}
end

function Database:FindTransactionByID(txID)
    if not ns.IsReadableNumber(txID) then
        return nil
    end
    for _, tx in ipairs(self:GetTransactions()) do
        if tx.id == txID then
            return tx
        end
    end
    return nil
end

function Database:GetSeenInvoices()
    if not self.db then
        return {}
    end
    if type(self.db.seenInvoices) ~= "table" then
        self.db.seenInvoices = {}
    end
    return self.db.seenInvoices
end

function Database:AddSeenInvoice(entry)
    if not self.db or type(entry) ~= "table" then
        return
    end
    table.insert(self:GetSeenInvoices(), entry)
end

function Database:RecordLogout()
    if not self.db then
        return
    end

    local record = self:GetCurrentCharacterRecord()
    if not record then
        return
    end

    record.lastLogout = time()
end

-------------------------------------------------------------------------------
-- Wealth & Category Aggregation (Carried + Last-Known Bank + Last-Known Mail)
-------------------------------------------------------------------------------

function Database:GetCharacterWealth(record)
    local gold = (record and record.gold) or 0

    local invValObj = record and record.inventory and record.inventory.valuation or nil
    local bankValObj = record and record.bank and record.bank.valuation or nil
    local mailObj = record and record.mail or nil
    local mailValObj = mailObj and mailObj.valuation or nil
    local ahObj = record and record.auctions or nil
    local ahValObj = ahObj and ahObj.valuation or nil
    local trObj = record and record.transit or nil
    local trValObj = trObj and trObj.valuation or nil

    local invByCat = (invValObj and invValObj.byCategoryValue) or {}
    local bankByCat = (bankValObj and bankValObj.byCategoryValue) or {}
    local mailByCat = (mailValObj and mailValObj.byCategoryValue) or {}
    local ahByCat = (ahValObj and ahValObj.byCategoryValue) or {}
    local trByCat = (trValObj and trValObj.byCategoryValue) or {}

    local inventoryValue = (invValObj and invValObj.totalValue) or 0

    local hasBankData = (record ~= nil and record.lastBankScan ~= nil and bankValObj ~= nil)
    local bankValue = hasBankData and (bankValObj.totalValue or 0) or 0

    local hasMailData = (record ~= nil and record.lastMailScan ~= nil and mailObj ~= nil)
    local mailGold = hasMailData and (mailObj.mailGold or 0) or 0
    local mailItemsValue = (hasMailData and mailValObj and mailValObj.totalValue) or 0
    local mailValue = mailGold + mailItemsValue

    local hasAuctionData = (record ~= nil and record.lastAuctionScan ~= nil and ahValObj ~= nil)
    local auctionsValue = hasAuctionData and (ahValObj.totalValue or 0) or 0

    local transitGold = (trObj and trObj.mailGold) or 0
    local transitItemsValue = (trValObj and trValObj.totalValue) or 0
    local transitValue = transitGold + transitItemsValue
    local hasTransitData = (transitValue > 0 or (trObj and type(trObj.items) == "table" and #trObj.items > 0))

    local equipment = (invByCat.equipment or 0) + (bankByCat.equipment or 0) + (mailByCat.equipment or 0) + (ahByCat.equipment or 0) + (trByCat.equipment or 0)
    local materials = (invByCat.materials or 0) + (bankByCat.materials or 0) + (mailByCat.materials or 0) + (ahByCat.materials or 0) + (trByCat.materials or 0)
    local consumables = (invByCat.consumables or 0) + (bankByCat.consumables or 0) + (mailByCat.consumables or 0) + (ahByCat.consumables or 0) + (trByCat.consumables or 0)
    local other = (invByCat.other or 0) + (bankByCat.other or 0) + (mailByCat.other or 0) + (ahByCat.other or 0) + (trByCat.other or 0)

    local missingPriceUnique = ((invValObj and invValObj.missingPriceUnique) or 0)
        + ((bankValObj and bankValObj.missingPriceUnique) or 0)
        + ((mailValObj and mailValObj.missingPriceUnique) or 0)
        + ((ahValObj and ahValObj.missingPriceUnique) or 0)
        + ((trValObj and trValObj.missingPriceUnique) or 0)
    local stalePriceUnique = ((invValObj and invValObj.stalePriceUnique) or 0)
        + ((bankValObj and bankValObj.stalePriceUnique) or 0)
        + ((mailValObj and mailValObj.stalePriceUnique) or 0)
        + ((ahValObj and ahValObj.stalePriceUnique) or 0)
        + ((trValObj and trValObj.stalePriceUnique) or 0)
    local pricedUnique = ((invValObj and invValObj.pricedUnique) or 0)
        + ((bankValObj and bankValObj.pricedUnique) or 0)
        + ((mailValObj and mailValObj.pricedUnique) or 0)
        + ((ahValObj and ahValObj.pricedUnique) or 0)
        + ((trValObj and trValObj.pricedUnique) or 0)

    return {
        gold = gold,
        equipment = equipment,
        materials = materials,
        consumables = consumables,
        other = other,
        inventoryValue = inventoryValue,
        bankValue = bankValue,
        hasBankData = hasBankData,
        mailGold = mailGold,
        mailItemsValue = mailItemsValue,
        mailValue = mailValue,
        hasMailData = hasMailData,
        mailIsPartial = (hasMailData and mailObj.isPartial == true),
        auctionsValue = auctionsValue,
        hasAuctionData = hasAuctionData,
        transitGold = transitGold,
        transitItemsValue = transitItemsValue,
        transitValue = transitValue,
        hasTransitData = hasTransitData,
        totalWealth = gold + inventoryValue + bankValue + mailValue + auctionsValue + transitValue,
        pricedUnique = pricedUnique,
        missingPriceUnique = missingPriceUnique,
        stalePriceUnique = stalePriceUnique,
    }
end

function Database:GetSortedCharacters()
    local list = {}
    if not self.db or not self.db.characters then
        return list
    end

    for _, record in pairs(self.db.characters) do
        table.insert(list, record)
    end

    table.sort(list, function(a, b)
        local wealthA = self:GetCharacterWealth(a).totalWealth
        local wealthB = self:GetCharacterWealth(b).totalWealth
        if wealthA ~= wealthB then
            return wealthA > wealthB
        end
        return (a.name or "") < (b.name or "")
    end)

    return list
end

function Database:GetAccountSummary()
    local totalGold = 0
    local totalInventoryValue = 0
    local totalBankValue = 0
    local totalMailValue = 0
    local totalAuctionsValue = 0
    local totalTransitValue = 0
    local missingPriceUnique = 0
    local stalePriceUnique = 0
    local unscannedBankCount = 0
    local unscannedMailCount = 0
    local totalSnapshots = 0
    local count = 0
    local latestUpdate = 0

    if self.db and self.db.characters then
        for _, record in pairs(self.db.characters) do
            count = count + 1
            local w = self:GetCharacterWealth(record)
            totalGold = totalGold + w.gold
            totalInventoryValue = totalInventoryValue + w.inventoryValue
            totalBankValue = totalBankValue + w.bankValue
            totalMailValue = totalMailValue + w.mailValue
            totalAuctionsValue = totalAuctionsValue + (w.auctionsValue or 0)
            totalTransitValue = totalTransitValue + (w.transitValue or 0)
            missingPriceUnique = missingPriceUnique + w.missingPriceUnique
            stalePriceUnique = stalePriceUnique + w.stalePriceUnique
            if not w.hasBankData then unscannedBankCount = unscannedBankCount + 1 end
            if not w.hasMailData then unscannedMailCount = unscannedMailCount + 1 end

            if type(record.snapshots) == "table" then
                totalSnapshots = totalSnapshots + #record.snapshots
            end

            local candidate = math.max(
                record.lastLogin or 0,
                record.lastLogout or 0,
                record.goldUpdatedAt or 0,
                record.lastInventoryScan or 0,
                record.lastBankScan or 0,
                record.lastMailScan or 0,
                record.lastAuctionScan or 0
            )
            if candidate > latestUpdate then
                latestUpdate = candidate
            end
        end
    end

    return {
        totalGold = totalGold,
        totalInventoryValue = totalInventoryValue,
        totalBankValue = totalBankValue,
        totalMailValue = totalMailValue,
        totalAuctionsValue = totalAuctionsValue,
        totalTransitValue = totalTransitValue,
        totalWealth = totalGold + totalInventoryValue + totalBankValue + totalMailValue + totalAuctionsValue + totalTransitValue,
        missingPriceUnique = missingPriceUnique,
        stalePriceUnique = stalePriceUnique,
        unscannedBankCount = unscannedBankCount,
        unscannedMailCount = unscannedMailCount,
        totalSnapshots = totalSnapshots,
        totalTransactions = #self:GetTransactions(),
        characterCount = count,
        latestUpdate = latestUpdate > 0 and latestUpdate or nil,
    }
end

-------------------------------------------------------------------------------
-- Settings, Freshness, Export Metadata & UI Layout Persistence
-------------------------------------------------------------------------------

function Database:GetStalePriceDays()
    if self.db and self.db.settings and ns.IsReadableNumber(self.db.settings.staleDays) then
        return clamp(math.floor(self.db.settings.staleDays), 1, 365)
    end
    return DEFAULT_SETTINGS.staleDays
end

function Database:SetStalePriceDays(days)
    if not self.db then
        return
    end
    self.db.settings.staleDays = clamp(math.floor(tonumber(days) or DEFAULT_SETTINGS.staleDays), 1, 365)
end

function Database:GetLastAuctionatorUpdate()
    if self.db and self.db.settings and ns.IsReadableNumber(self.db.settings.lastAuctionatorUpdateAt) then
        return self.db.settings.lastAuctionatorUpdateAt
    end
    return 0
end

function Database:SetLastAuctionatorUpdate(ts)
    if not self.db or not ns.IsReadableNumber(ts) then
        return
    end
    self.db.settings.lastAuctionatorUpdateAt = ts
end

function Database:GetExportSettings()
    local s = self.db and self.db.settings or DEFAULT_SETTINGS
    return {
        unit = "gold",
        decimalSep = (s.exportDecimalSep == ",") and "," or ".",
        lastExportedTimestamp = tonumber(s.lastExportedTimestamp) or 0,
        lastExportedAt = s.lastExportedAt,
        retentionDays = RETENTION_DAYS,
        installId = self:EnsureInstallID(),
        totalExportCount = tonumber(s.totalExportCount) or 0,
        lastPrunedAt = s.lastPrunedAt,
    }
end

function Database:SetExportUnit(unit)
    if not self.db then
        return
    end
    self.db.settings.exportUnit = (unit == "copper") and "copper" or "gold"
end

function Database:SetExportDecimalSeparator(sep)
    if not self.db then
        return
    end
    self.db.settings.exportDecimalSep = (sep == ",") and "," or "."
end

function Database:GetUILayout()
    return self.db and self.db.ui or DEFAULT_UI_LAYOUT
end

function Database:GetBackgroundAlpha()
    local layout = self:GetUILayout()
    return clamp(tonumber(layout.bgAlpha) or DEFAULT_UI_LAYOUT.bgAlpha, 0, 1)
end

function Database:SetBackgroundAlpha(alpha)
    if not self.db then
        return
    end
    self.db.ui.bgAlpha = clamp(tonumber(alpha) or DEFAULT_UI_LAYOUT.bgAlpha, 0, 1)
end

function Database:IsMinimapButtonShown()
    local layout = self:GetUILayout()
    return layout.minimapShown ~= false
end

function Database:SetMinimapButtonShown(shown)
    if not self.db then
        return
    end
    self.db.ui.minimapShown = (shown == true)
end

function Database:GetMinimapAngle()
    local layout = self:GetUILayout()
    return tonumber(layout.minimapAngle) or DEFAULT_UI_LAYOUT.minimapAngle
end

function Database:SetMinimapAngle(angle)
    if not self.db or not ns.IsReadableNumber(angle) then
        return
    end
    self.db.ui.minimapAngle = angle % 360
end

function Database:SaveWindowLayout(frame)
    if not self.db or not frame then
        return
    end

    local point, _, relativePoint, x, y = frame:GetPoint(1)
    if point then
        self.db.ui.point = point
        self.db.ui.relativePoint = relativePoint or point
        self.db.ui.x = math.floor((x or 0) + 0.5)
        self.db.ui.y = math.floor((y or 0) + 0.5)
    end

    local width, height = frame:GetSize()
    if width and height then
        self.db.ui.width = math.floor(width + 0.5)
        self.db.ui.height = math.floor(height + 0.5)
    end
end

function Database:ResetWindowPosition()
    if not self.db then
        return
    end
    self.db.ui = copyTable(DEFAULT_UI_LAYOUT)
end

Database.ResetWindowLayout = Database.ResetWindowPosition