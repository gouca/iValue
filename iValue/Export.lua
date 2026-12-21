local _, ns = ...

local Export = {}
ns.Export = Export

-- Clean 19-column unified TSV schema for iValue Auron (Gold-only, zero regex notes).
Export.UNIFIED_HEADERS = {
    "Timestamp",
    "RecordType",
    "Character",
    "Location",
    "Category",
    "ItemID",
    "Item / Partner",
    "Qty",
    "Unit Price",
    "Gold",
    "Inventory",
    "Bank",
    "Mail",
    "Auctions",
    "Transit",
    "Total Value",
    "Missing",
    "Stale",
    "Notes",
}

-------------------------------------------------------------------------------
-- Field Formatting & Spreadsheet Safety
-------------------------------------------------------------------------------

local function sanitizeText(value)
    if not ns.IsReadableString(value) then
        return ""
    end
    local clean = value:gsub("[\t\r\n]+", " ")
    clean = clean:gsub("^%s+", ""):gsub("%s+$", "")
    local first = clean:sub(1, 1)
    if first == "=" or first == "+" or first == "-" or first == "@" then
        clean = "'" .. clean
    end
    return clean
end

local function formatCurrency(copper, decimalSep)
    if not ns.IsReadableNumber(copper) then
        return ""
    end

    local str = string.format("%.4f", copper / 10000)
    if decimalSep == "," then
        str = str:gsub("%.", ",")
    end
    return str
end

local function formatInteger(value)
    if not ns.IsReadableNumber(value) then
        return ""
    end
    return tostring(math.floor(value))
end

local function formatSignedGoldPlain(copper)
    if not ns.IsReadableNumber(copper) then
        return "--"
    end
    if copper > 0 then
        return "+" .. ns.FormatGoldPlain(copper)
    end
    return ns.FormatGoldPlain(copper)
end

local function categoryLabel(catKey)
    if ns.Inventory and ns.Inventory.CATEGORY_LABELS and ns.Inventory.CATEGORY_LABELS[catKey] then
        return ns.Inventory.CATEGORY_LABELS[catKey]
    end
    return catKey or "Other"
end

-------------------------------------------------------------------------------
-- Unified One-Click Account Export (TSV)
-------------------------------------------------------------------------------

function Export:GenerateUnifiedTSV()
    ns.Database:PruneOldHistory()
    ns.Database:RecordDailyItemLedger()

    local settings = ns.Database:GetExportSettings()
    local decimalSep = settings.decimalSep
    local installId = settings.installId
    local now = time()

    local lines = { table.concat(self.UNIFIED_HEADERS, "\t") }
    local counts = {
        summary = 0,
        items = 0,
        history = 0,
        itemDaily = 0,
        txRows = 0,
        txCount = 0,
        goldFlow = 0,
    }

    local function pushRow(ts, recType, charName, loc, cat, itemID, label, qty, unitPrice, gold, inv, bank, mail, auctions, transit, totalVal, missingCnt, staleCnt, notes)
        table.insert(lines, table.concat({
            sanitizeText(ts),
            recType,
            sanitizeText(charName),
            sanitizeText(loc),
            sanitizeText(cat),
            formatInteger(itemID),
            sanitizeText(label),
            formatInteger(qty),
            formatCurrency(unitPrice, decimalSep),
            formatCurrency(gold, decimalSep),
            formatCurrency(inv, decimalSep),
            formatCurrency(bank, decimalSep),
            formatCurrency(mail, decimalSep),
            formatCurrency(auctions, decimalSep),
            formatCurrency(transit, decimalSep),
            formatCurrency(totalVal, decimalSep),
            formatInteger(missingCnt),
            formatInteger(staleCnt),
            sanitizeText(notes),
        }, "\t"))
    end

    -- 0. META row (explicit addon version, gold unit, decimal separator, and persistent installId)
    pushRow(
        ns.FormatTimestampISO(now),
        "META",
        "Account",
        "gold",
        decimalSep,
        nil,
        installId,
        nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil,
        "v" .. tostring(ns.VERSION)
    )

    local chars = ns.Database:GetSortedCharacters()

    -- 1. SUMMARY rows (dedicated real columns for Auctions, Transit, Missing & Stale)
    for _, char in ipairs(chars) do
        local w = ns.Database:GetCharacterWealth(char)
        local noteStr = w.mailIsPartial and "MailCap50+" or "OK"

        pushRow(
            ns.FormatTimestampISO(now),
            "SUMMARY",
            char.name or "?",
            "All",
            char.className or "",
            nil,
            char.realm or "Forever",
            nil,
            nil,
            w.gold,
            w.inventoryValue,
            w.hasBankData and w.bankValue or nil,
            w.hasMailData and w.mailValue or nil,
            w.hasAuctionData and w.auctionsValue or nil,
            (w.hasTransitData and (w.transitValue or 0) > 0) and w.transitValue or 0,
            w.totalWealth,
            w.missingPriceUnique or 0,
            w.stalePriceUnique or 0,
            noteStr
        )
        counts.summary = counts.summary + 1
    end

    -- 2. ITEM rows (Inv, Bank, Mail, AH & Transit)
    local function appendContainerItems(char, container, locLabel)
        if not container then
            return
        end
        local tsISO = ns.FormatTimestampISO(container.scannedAt or now)

        if (locLabel == "Mail" or locLabel == "Transit") and ns.IsReadableNumber(container.mailGold) and container.mailGold > 0 then
            pushRow(
                tsISO,
                "MAIL_GOLD",
                char.name or "?",
                locLabel,
                "Gold",
                nil,
                (locLabel == "Transit") and "In-Transit Mail Gold" or "Attached Mailbox Gold",
                1,
                container.mailGold,
                container.mailGold,
                nil,
                nil,
                (locLabel == "Mail") and container.mailGold or nil,
                nil,
                (locLabel == "Transit") and container.mailGold or nil,
                container.mailGold,
                nil,
                nil,
                container.isPartial and "Partial inbox (50+)" or ""
            )
            counts.items = counts.items + 1
        end

        if type(container.items) ~= "table" then
            return
        end

        for _, item in ipairs(container.items) do
            local qty = ns.IsReadableNumber(item.quantity) and item.quantity or 0
            local status = item.priceStatus or "missing"
            local noteStr
            if status == "missing" or status == "unavailable" then
                noteStr = string.upper(status)
            elseif status == "vendor" then
                noteStr = "vendor"
            elseif item.priceSource == "tsm" then
                noteStr = "valid (tsm)"
            else
                local agePart = ns.IsReadableNumber(item.priceAgeDays) and (item.priceAgeDays .. "d") or "?d"
                noteStr = status .. " (" .. agePart .. ")"
            end

            pushRow(
                tsISO,
                "ITEM",
                char.name or "?",
                locLabel,
                categoryLabel(item.category),
                item.itemID,
                item.name or "?",
                qty,
                item.unitPrice,
                nil, nil, nil, nil, nil, nil,
                item.totalValue,
                nil, nil,
                noteStr
            )
            counts.items = counts.items + 1
        end
    end

    for _, char in ipairs(chars) do
        appendContainerItems(char, char.inventory, "Inv")
        appendContainerItems(char, char.bank, "Bank")
        appendContainerItems(char, char.mail, "Mail")
        appendContainerItems(char, char.auctions, "AH")
        appendContainerItems(char, char.transit, "Transit")
    end

    -- 3. HISTORY rows (chronological wealth snapshots)
    local histRows = {}
    for _, char in ipairs(chars) do
        if type(char.snapshots) == "table" then
            for idx, snap in ipairs(char.snapshots) do
                table.insert(histRows, {
                    ts = tonumber(snap.timestamp) or 0,
                    seq = idx,
                    charName = snap.character or char.name or "?",
                    snap = snap,
                })
            end
        end
    end
    table.sort(histRows, function(a, b)
        if a.ts ~= b.ts then return a.ts < b.ts end
        if a.charName ~= b.charName then return a.charName < b.charName end
        return a.seq < b.seq
    end)

    for _, h in ipairs(histRows) do
        local s = h.snap
        pushRow(
            ns.FormatTimestampISO(h.ts),
            "HISTORY",
            h.charName,
            "All",
            s.reason or "scan",
            nil,
            "",
            nil,
            nil,
            s.gold or 0,
            s.inventoryValue or 0,
            s.hasBankData and (s.bankValue or 0) or nil,
            s.hasMailData and (s.mailValue or 0) or nil,
            s.hasAuctionData and (s.auctionsValue or 0) or nil,
            (s.hasTransitData and (s.transitValue or 0) > 0) and s.transitValue or 0,
            s.totalWealth or 0,
            s.missingPriceUnique or 0,
            s.stalePriceUnique or 0,
            ""
        )
        counts.history = counts.history + 1
    end

    -- 4. ITEM_DAILY rows (daily per-item account ledger)
    local dates = ns.Database:GetSortedItemHistoryDates()
    local catalog = ns.Database:GetItemCatalog()
    local itemHistory = ns.Database:GetItemHistory()
    local prevByItem = {}

    for _, dateKey in ipairs(dates) do
        local dayMap = itemHistory[dateKey]
        if type(dayMap) == "table" then
            local dayList = {}
            for itemID, entry in pairs(dayMap) do
                local meta = catalog[itemID]
                local name = (meta and ns.IsReadableString(meta.name)) and meta.name or ("Item #" .. tostring(itemID))
                local cat = categoryLabel(meta and meta.category)
                local qty = ns.IsReadableNumber(entry.qty) and entry.qty or 0
                local unitP = (ns.IsReadableNumber(entry.unitPrice) and entry.unitPrice > 0) and entry.unitPrice or nil
                local totalV = (qty == 0) and 0 or (unitP and (unitP * qty) or nil)

                local prev = prevByItem[itemID]
                local deltaNotes = {}
                if prev then
                    if unitP and prev.unitPrice and unitP ~= prev.unitPrice then
                        table.insert(deltaNotes, "UnitDelta:" .. formatSignedGoldPlain(unitP - prev.unitPrice))
                    end
                    if totalV ~= nil and prev.totalValue ~= nil and totalV ~= prev.totalValue then
                        table.insert(deltaNotes, "ValDelta:" .. formatSignedGoldPlain(totalV - prev.totalValue))
                    end
                end
                if qty == 0 then
                    table.insert(deltaNotes, "SoldOut")
                end

                table.insert(dayList, {
                    itemID = itemID,
                    name = name,
                    category = cat,
                    qty = qty,
                    unitPrice = unitP,
                    totalValue = totalV,
                    notes = table.concat(deltaNotes, " | "),
                })

                prevByItem[itemID] = { unitPrice = unitP, totalValue = totalV }
            end

            table.sort(dayList, function(a, b)
                if a.name ~= b.name then return a.name < b.name end
                return (a.itemID or 0) < (b.itemID or 0)
            end)

            for _, it in ipairs(dayList) do
                pushRow(
                    dateKey,
                    "ITEM_DAILY",
                    "Account",
                    "All",
                    it.category,
                    it.itemID,
                    it.name,
                    it.qty,
                    it.unitPrice,
                    nil, nil, nil, nil, nil, nil,
                    it.totalValue,
                    nil, nil,
                    it.notes
                )
                counts.itemDaily = counts.itemDaily + 1
            end
        end
    end

    -- 5. TRADE, AH_BUY & AH_SALE rows
    local txs = {}
    for _, tx in ipairs(ns.Database:GetTransactions()) do
        table.insert(txs, tx)
    end
    table.sort(txs, function(a, b)
        local ta = tonumber(a.timestamp) or 0
        local tb = tonumber(b.timestamp) or 0
        if ta ~= tb then return ta < tb end
        return (tonumber(a.id) or 0) < (tonumber(b.id) or 0)
    end)

    for _, tx in ipairs(txs) do
        counts.txCount = counts.txCount + 1
        local tsISO = ns.FormatTimestampISO(tx.timestamp)
        local recType = (tx.txType == "AH_BUY") and "AH_BUY" or ((tx.txType == "AH_SALE") and "AH_SALE" or "TRADE")
        local charName = tx.character or "?"
        local partner = tx.partner or "Unknown"
        local netGold = (tx.goldReceived or 0) - (tx.goldGiven or 0)
        local baseNote = string.format("Tx#%d | Partner: %s", tx.id or 0, partner)
        if recType == "AH_SALE" and ns.IsReadableNumber(tx.ahCut) and tx.ahCut > 0 then
            baseNote = baseNote .. " | AH Cut: " .. ns.FormatGoldPlain(tx.ahCut)
        end

        local txItems = {}
        if type(tx.itemsGiven) == "table" then
            for _, it in ipairs(tx.itemsGiven) do
                local qty = ns.IsReadableNumber(it.quantity) and it.quantity or 1
                local unitP = ns.IsReadableNumber(it.unitPrice) and it.unitPrice or nil
                local totalV = (recType == "AH_SALE")
                    and (ns.IsReadableNumber(it.totalPaid) and it.totalPaid or tx.goldReceived)
                    or (unitP and (unitP * qty) or nil)
                table.insert(txItems, {
                    dir = (recType == "AH_SALE") and "SOLD" or "GIVEN",
                    itemID = it.itemID,
                    name = it.name or "?",
                    qty = qty,
                    unitPrice = unitP,
                    totalVal = totalV,
                })
            end
        end
        if type(tx.itemsReceived) == "table" then
            for _, it in ipairs(tx.itemsReceived) do
                local qty = ns.IsReadableNumber(it.quantity) and it.quantity or 1
                local unitP = ns.IsReadableNumber(it.unitPrice) and it.unitPrice or nil
                local totalV = (recType == "AH_BUY")
                    and (ns.IsReadableNumber(it.totalPaid) and it.totalPaid or tx.goldGiven)
                    or (unitP and (unitP * qty) or nil)
                table.insert(txItems, {
                    dir = "RECEIVED",
                    itemID = it.itemID,
                    name = it.name or "?",
                    qty = qty,
                    unitPrice = unitP,
                    totalVal = totalV,
                })
            end
        end

        if #txItems == 0 then
            local note = tx.conjuredExcluded and (baseNote .. " | Conjured ignored") or baseNote
            pushRow(
                tsISO,
                recType,
                charName,
                "GOLD_ONLY",
                "",
                nil,
                partner,
                nil,
                nil,
                netGold,
                nil, nil, nil, nil, nil,
                netGold,
                nil, nil,
                note
            )
            counts.txRows = counts.txRows + 1
        else
            for idx, it in ipairs(txItems) do
                pushRow(
                    tsISO,
                    recType,
                    charName,
                    it.dir,
                    "",
                    it.itemID,
                    it.name,
                    it.qty,
                    it.unitPrice,
                    (idx == 1) and netGold or nil,
                    nil, nil, nil, nil, nil,
                    it.totalVal,
                    nil, nil,
                    baseNote
                )
                counts.txRows = counts.txRows + 1
            end
        end
    end

    -- 6. GOLD_FLOW rows (daily income & spending by source per character)
    for _, char in ipairs(chars) do
        if type(char.goldFlow) == "table" then
            local gfDates = {}
            for dk in pairs(char.goldFlow) do
                table.insert(gfDates, dk)
            end
            table.sort(gfDates)

            for _, dk in ipairs(gfDates) do
                local srcMap = char.goldFlow[dk]
                if type(srcMap) == "table" then
                    local srcs = {}
                    for sName in pairs(srcMap) do
                        table.insert(srcs, sName)
                    end
                    table.sort(srcs)

                    for _, sName in ipairs(srcs) do
                        local b = srcMap[sName]
                        if type(b) == "table" then
                            local cnt = ns.IsReadableNumber(b.count) and b.count or 1
                            if ns.IsReadableNumber(b.income) and b.income > 0 then
                                pushRow(
                                    dk,
                                    "GOLD_FLOW",
                                    char.name or "?",
                                    sName,
                                    "INCOME",
                                    nil,
                                    sName,
                                    cnt,
                                    nil,
                                    b.income,
                                    nil, nil, nil, nil, nil,
                                    b.income,
                                    nil, nil,
                                    ""
                                )
                                counts.goldFlow = counts.goldFlow + 1
                            end
                            if ns.IsReadableNumber(b.expense) and b.expense > 0 then
                                pushRow(
                                    dk,
                                    "GOLD_FLOW",
                                    char.name or "?",
                                    sName,
                                    "EXPENSE",
                                    nil,
                                    sName,
                                    cnt,
                                    nil,
                                    -b.expense,
                                    nil, nil, nil, nil, nil,
                                    b.expense,
                                    nil, nil,
                                    ""
                                )
                                counts.goldFlow = counts.goldFlow + 1
                            end
                        end
                    end
                end
            end
        end
    end

    local totalDataRows = #lines - 1
    return {
        unit = "gold",
        decimalSep = decimalSep,
        installId = installId,
        rowCount = totalDataRows,
        counts = counts,
        characterCount = #chars,
        retentionDays = settings.retentionDays or 30,
        totalExportCount = settings.totalExportCount,
        lastExportedAt = settings.lastExportedAt,
        text = (totalDataRows > 0) and table.concat(lines, "\n") or "",
    }
end

function Export:MarkExported(res)
    if type(res) ~= "table" or (res.rowCount or 0) <= 0 then
        return false, "Nothing to mark as exported."
    end

    local didPrune, stats = ns.Database:RecordCompletedExport()
    if didPrune and stats then
        ns.UI:RefreshIfShown()
        return true, string.format(
            "Export marked! Auto-cleanup ran (every 2 exports): pruned %d old snapshot(s), %d trade log entry(s), %d old item day(s). Current character & inventory data preserved.",
            stats.snapshots or 0,
            stats.transactions or 0,
            stats.itemDays or 0
        )
    end

    local s = ns.Database:GetExportSettings()
    return true, string.format(
        "Export marked (%d/%d until auto-cleanup of old logs).",
        s.exportsSincePrune or 1,
        s.pruneEveryExports or 2
    )
end

-------------------------------------------------------------------------------
-- Quick Gains Report — Sell These Items for Quick Gold!
-------------------------------------------------------------------------------

function Export:BuildQuickGainsReport()
    ns.Database:RecordDailyItemLedger()

    local dates = ns.Database:GetSortedItemHistoryDates()
    local catalog = ns.Database:GetItemCatalog()
    local history = ns.Database:GetItemHistory()

    local lines = {}
    local function add(s)
        table.insert(lines, s)
    end

    local summary = ns.Database:GetAccountSummary()
    local liquidItemsTotal = (summary.totalInventoryValue or 0)
        + (summary.totalBankValue or 0)
        + (summary.totalMailValue or 0)

    add("======================================================================")
    add("  QUICK GAINS! NEED QUICK GOLD? SELL THESE ITEMS RIGHT NOW!")
    add("======================================================================")
    add(string.format(
        "Liquid Tradable Stock: %s across %d character(s)  |  Raw Gold on Hand: %s",
        ns.FormatGoldPlain(liquidItemsTotal),
        summary.characterCount or 0,
        ns.FormatGoldPlain(summary.totalGold or 0)
    ))

    if #dates >= 2 then
        local latestDate = dates[#dates]
        local prevDate = dates[#dates - 1]
        local latestMap = history[latestDate] or {}
        local prevMap = history[prevDate] or {}

        local gainers = {}
        local losers = {}

        for itemID, entry in pairs(latestMap) do
            local qty = entry.qty or 0
            local unitP = (ns.IsReadableNumber(entry.unitPrice) and entry.unitPrice > 0) and entry.unitPrice or nil
            local prev = prevMap[itemID]
            local prevUnit = (prev and ns.IsReadableNumber(prev.unitPrice) and prev.unitPrice > 0) and prev.unitPrice or nil

            if qty > 0 and unitP and prevUnit and unitP ~= prevUnit then
                local meta = catalog[itemID]
                local name = (meta and meta.name) or ("Item #" .. tostring(itemID))
                local unitDelta = unitP - prevUnit
                local pct = (unitDelta / prevUnit) * 100
                local row = {
                    name = name,
                    qty = qty,
                    unitPrice = unitP,
                    totalValue = unitP * qty,
                    unitDelta = unitDelta,
                    impact = unitDelta * qty,
                    pct = pct,
                }
                if unitDelta > 0 then
                    table.insert(gainers, row)
                else
                    table.insert(losers, row)
                end
            end
        end

        add("")
        add(string.format("--- HOT SELLS: Price Spikes (%s -> %s) — Sell Into High Demand! ---", prevDate, latestDate))
        if #gainers == 0 then
            add("  No unit price spikes detected since " .. prevDate .. ".")
        else
            table.sort(gainers, function(a, b) return a.impact > b.impact end)
            for i = 1, math.min(#gainers, 12) do
                local g = gainers[i]
                add(string.format(
                    "  SELL x%-4d %-28s %11s ea (%+.1f%%) = %13s  [%s]",
                    g.qty, g.name, ns.FormatGoldPlain(g.unitPrice), g.pct,
                    ns.FormatGoldPlain(g.totalValue), formatSignedGoldPlain(g.impact)
                ))
            end
        end

        if #losers > 0 then
            add("")
            add(string.format("--- DROPPING PRICES (%s -> %s) — Consider Holding or Cutting Loss ---", prevDate, latestDate))
            table.sort(losers, function(a, b) return a.impact < b.impact end)
            for i = 1, math.min(#losers, 10) do
                local l = losers[i]
                add(string.format(
                    "  DROP x%-4d %-28s %11s ea (%+.1f%%) = %13s  [%s]",
                    l.qty, l.name, ns.FormatGoldPlain(l.unitPrice), l.pct,
                    ns.FormatGoldPlain(l.totalValue), formatSignedGoldPlain(l.impact)
                ))
            end
        end
    else
        add("")
        add("--- Price Spike & Drop Alerts ---")
        add("  Day-over-day price spikes & drops will activate automatically starting tomorrow.")
    end

    local stacks = {}
    local function collectStacks(char, container, loc)
        if not container or type(container.items) ~= "table" then
            return
        end
        for _, item in ipairs(container.items) do
            if ns.IsReadableNumber(item.totalValue) and item.totalValue > 0 then
                table.insert(stacks, {
                    name = item.name or "?",
                    qty = item.quantity or 1,
                    unitPrice = item.unitPrice or 0,
                    totalValue = item.totalValue,
                    charName = char.name or "?",
                    location = loc,
                    category = categoryLabel(item.category),
                })
            end
        end
    end

    for _, char in pairs(ns.Database:GetAllCharacters()) do
        collectStacks(char, char.inventory, "Inv")
        collectStacks(char, char.bank, "Bank")
        collectStacks(char, char.mail, "Mail")
    end

    table.sort(stacks, function(a, b)
        if a.totalValue ~= b.totalValue then
            return a.totalValue > b.totalValue
        end
        return a.name < b.name
    end)

    add("")
    add("--- FASTEST CASH: Top 20 Stacks to Liquidate Now ---")
    if #stacks == 0 then
        add("  No priced items found yet. Run an Auctionator scan and /iv scan.")
    else
        for i = 1, math.min(#stacks, 20) do
            local s = stacks[i]
            add(string.format(
                "  %2d. x%-4d %-26s = %13s  (%s ea)  -> %s [%s]",
                i,
                s.qty,
                s.name,
                ns.FormatGoldPlain(s.totalValue),
                ns.FormatGoldPlain(s.unitPrice),
                s.charName,
                s.location
            ))
        end
    end

    return table.concat(lines, "\n")
end

-- Backwards-compatible alias
Export.BuildMaydayReport = Export.BuildQuickGainsReport