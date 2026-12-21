local ADDON_NAME, ns = ...

ns.NAME = "iValue"
ns.VERSION = "1.2.0"

ns.goldState = {
    settled = false,
    seenMoneyEvent = false,
    settleScheduled = false,
}

-------------------------------------------------------------------------------
-- Safe Value & Formatting Helpers
-------------------------------------------------------------------------------

function ns.IsSecret(val)
    return type(issecretvalue) == "function" and issecretvalue(val) == true
end

function ns.IsReadableString(val)
    return not ns.IsSecret(val) and type(val) == "string" and val ~= ""
end

function ns.IsReadableNumber(val)
    return not ns.IsSecret(val) and type(val) == "number"
end

function ns.SafeToString(val)
    if ns.IsSecret(val) then
        return "<SECRET>"
    end
    return tostring(val)
end

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s*(.-)%s*$", "%1"))
end

function ns.Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff66ccff[iValue]|r " .. ns.SafeToString(msg))
    end
end

local function formatWithCommas(value)
    local str = tostring(math.floor(value))
    local count
    while true do
        str, count = string.gsub(str, "^(-?%d+)(%d%d%d)", "%1,%2")
        if count == 0 then
            break
        end
    end
    return str
end

function ns.FormatGold(copper)
    if not ns.IsReadableNumber(copper) then
        return "|cff888888--|r"
    end

    local negative = copper < 0
    local absCopper = math.floor(math.abs(copper))
    local gold = math.floor(absCopper / 10000)
    local silver = math.floor((absCopper % 10000) / 100)
    local bronze = absCopper % 100

    local parts = {}
    if gold > 0 then
        table.insert(parts, formatWithCommas(gold) .. "|cffffd700g|r")
    end
    if silver > 0 or gold > 0 then
        table.insert(parts, string.format("%02d|cffc7c7cfs|r", silver))
    end
    table.insert(parts, string.format("%02d|cffeda55fc|r", bronze))

    return (negative and "-" or "") .. table.concat(parts, " ")
end

function ns.FormatGoldCompact(copper, muteZero)
    if not ns.IsReadableNumber(copper) then
        return "|cff777777--|r"
    end
    if muteZero and copper == 0 then
        return "|cff666c78--|r"
    end

    local negative = copper < 0
    local absCopper = math.floor(math.abs(copper))
    local gold = math.floor(absCopper / 10000)
    local silver = math.floor((absCopper % 10000) / 100)
    local bronze = absCopper % 100
    local prefix = negative and "-" or ""

    if gold >= 100 then
        return prefix .. formatWithCommas(gold) .. "|cffffd700g|r"
    elseif gold > 0 then
        return string.format("%s%d|cffffd700g|r %02d|cffc7c7cfs|r", prefix, gold, silver)
    elseif silver > 0 then
        return string.format("%s%d|cffc7c7cfs|r", prefix, silver)
    else
        return string.format("%s%d|cffeda55fc|r", prefix, bronze)
    end
end

function ns.FormatGoldPlain(copper)
    if not ns.IsReadableNumber(copper) then
        return "--"
    end
    local negative = copper < 0
    local absCopper = math.floor(math.abs(copper))
    local gold = math.floor(absCopper / 10000)
    local silver = math.floor((absCopper % 10000) / 100)
    local bronze = absCopper % 100
    local prefix = negative and "-" or ""

    if gold > 0 then
        return string.format("%s%sg %02ds %02dc", prefix, formatWithCommas(gold), silver, bronze)
    elseif silver > 0 then
        return string.format("%s%ds %02dc", prefix, silver, bronze)
    else
        return string.format("%s%dc", prefix, bronze)
    end
end

function ns.FormatTimestamp(ts)
    if not ns.IsReadableNumber(ts) or ts <= 0 then
        return "Never"
    end
    return date("%Y-%m-%d %H:%M", ts)
end

function ns.FormatTimestampISO(ts)
    if not ns.IsReadableNumber(ts) or ts <= 0 then
        return ""
    end
    return date("%Y-%m-%d %H:%M:%S", ts)
end

function ns.GetTodayDateKey()
    return date("%Y-%m-%d")
end

function ns.GetClassColorHex(classFile)
    if ns.IsReadableString(classFile) then
        if C_ClassColor and C_ClassColor.GetClassColor then
            local color = C_ClassColor.GetClassColor(classFile)
            if color and color.GenerateHexColor then
                return color:GenerateHexColor()
            end
        end
        if RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
            local c = RAID_CLASS_COLORS[classFile]
            return string.format("ff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
        end
    end
    return "ffffffff"
end

-------------------------------------------------------------------------------
-- Conjured Item Detection (Shared by Inventory.lua & Transactions.lua)
-------------------------------------------------------------------------------

local conjuredCache = {}

local function tooltipHasConjuredLine(tipData)
    if type(tipData) ~= "table" or type(tipData.lines) ~= "table" or #tipData.lines == 0 then
        return nil
    end

    local conjuredLabel = ns.IsReadableString(ITEM_CONJURED) and ITEM_CONJURED or "Conjured Item"
    for _, line in ipairs(tipData.lines) do
        local leftText = line and line.leftText
        if ns.IsReadableString(leftText) then
            if leftText == conjuredLabel or string.find(leftText, conjuredLabel, 1, true) then
                return true
            end
        end
    end
    return false
end

local function fetchTooltipLines(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, tipData = pcall(fn, ...)
    if ok and type(tipData) == "table" and type(tipData.lines) == "table" and #tipData.lines > 0 then
        return tipData
    end
    return nil
end

function ns.IsConjuredItem(opts)
    if type(opts) ~= "table" then
        return false
    end

    local itemID = opts.itemID
    if ns.IsReadableNumber(itemID) and conjuredCache[itemID] ~= nil then
        return conjuredCache[itemID]
    end

    local tipData = nil
    if type(C_TooltipInfo) == "table" then
        if ns.IsReadableNumber(opts.bagID) and ns.IsReadableNumber(opts.slot) then
            tipData = fetchTooltipLines(C_TooltipInfo.GetBagItem, opts.bagID, opts.slot)
        elseif opts.tradeSide == "player" and ns.IsReadableNumber(opts.slot) then
            tipData = fetchTooltipLines(C_TooltipInfo.GetTradePlayerItem, opts.slot)
        elseif opts.tradeSide == "target" and ns.IsReadableNumber(opts.slot) then
            tipData = fetchTooltipLines(C_TooltipInfo.GetTradeTargetItem, opts.slot)
        end

        if not tipData and ns.IsReadableString(opts.link) then
            tipData = fetchTooltipLines(C_TooltipInfo.GetHyperlink, opts.link)
        end
        if not tipData and ns.IsReadableNumber(itemID) then
            tipData = fetchTooltipLines(C_TooltipInfo.GetItemByID, itemID)
        end
    end

    local detected = tooltipHasConjuredLine(tipData)
    if detected ~= nil then
        if ns.IsReadableNumber(itemID) then
            conjuredCache[itemID] = detected
        end
        return detected
    end

    if ns.IsReadableString(opts.name) then
        if string.sub(string.lower(opts.name), 1, 9) == "conjured " then
            return true
        end
    end

    return false
end

-------------------------------------------------------------------------------
-- Diagnostics (/iv diag)
-------------------------------------------------------------------------------

function ns.BuildDiagnosticReport()
    local lines = {}
    local function add(line)
        table.insert(lines, line)
    end

    add("=== iValue Environment Diagnostics (v" .. ns.VERSION .. ") ===")

    local okBuild, version, build, buildDate, tocVersion = pcall(GetBuildInfo)
    if okBuild then
        add(string.format(
            "Client: %s | Build: %s (%s) | TOC Interface: %s | WOW_PROJECT_ID: %s | Lua: %s",
            ns.SafeToString(version), ns.SafeToString(build), ns.SafeToString(buildDate),
            ns.SafeToString(tocVersion), ns.SafeToString(WOW_PROJECT_ID), ns.SafeToString(_VERSION)
        ))
    end

    local resolvedKey = ns.Database:GetCurrentCharacterKey()
    local okMoney, rawMoney = pcall(GetMoney)
    local record = ns.Database:GetCurrentCharacterRecord()
    local snapCount = (record and type(record.snapshots) == "table") and #record.snapshots or 0
    local txCount = #ns.Database:GetTransactions()
    local ledgerStats = ns.Database:GetItemHistoryStats()
    local exportMeta = ns.Database:GetExportSettings()
    local freshness = ns.Pricing:GetScanFreshness()

    add(string.format(
        "Identity: %s | Gold: %s (settled=%s) | Auctionator: %s | StaleDays: %d",
        ns.SafeToString(resolvedKey),
        okMoney and ns.SafeToString(rawMoney) or "ERR",
        tostring(ns.goldState.settled),
        tostring(ns.Pricing:IsAvailable()),
        ns.Database:GetStalePriceDays()
    ))
    add(string.format(
        "Auctionator Freshness: over24h=%s | reason=%s | lastDBUpdate=%s | minItemAgeDays=%s",
        tostring(freshness.isStale24h),
        tostring(freshness.reason),
        ns.FormatTimestamp(freshness.lastUpdateAt),
        tostring(freshness.minAgeDays)
    ))
    add(string.format(
        "Bank Open: %s (Last: %s) | Mail Open: %s (Last: %s) | AH Open: %s (Last: %s)",
        tostring(ns.Scanner:IsBankAccessible()),
        ns.FormatTimestamp(record and record.lastBankScan or nil),
        tostring(ns.Scanner:IsMailAccessible()),
        ns.FormatTimestamp(record and record.lastMailScan or nil),
        tostring(ns.Scanner:IsAuctionHouseAccessible()),
        ns.FormatTimestamp(record and record.lastAuctionScan or nil)
    ))
    add(string.format(
        "Pricing: Auctionator=%s | TSM=%s | Snapshots: %d | Transactions: %d",
        tostring(ns.Pricing:HasAuctionator()),
        tostring(ns.Pricing:HasTSM()),
        snapCount,
        txCount
    ))
    add(string.format(
        "Item Ledger: %d day(s) | %d catalog item(s) | %d daily entries | Latest: %s",
        ledgerStats.dayCount,
        ledgerStats.catalogCount,
        ledgerStats.totalEntries,
        ledgerStats.latestDate or "None"
    ))
    add(string.format(
        "Exports: total=%d | sincePrune=%d/%d | unit=%s | decimal=%q | Minimap=%s",
        exportMeta.totalExportCount or 0,
        exportMeta.exportsSincePrune or 0,
        exportMeta.pruneEveryExports or 2,
        tostring(exportMeta.unit),
        tostring(exportMeta.decimalSep),
        tostring(ns.Database:IsMinimapButtonShown())
    ))

    return table.concat(lines, "\n")
end

function ns.RunDiagnostics()
    local report = ns.BuildDiagnosticReport()
    ns.Print("Diagnostics complete. Copy the report from the popup window (Ctrl+C).")
    ns.UI:ShowCopyDialog("iValue Diagnostics (v" .. ns.VERSION .. ")", report)
end

-------------------------------------------------------------------------------
-- Core Lifecycle Event Handling
-------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("PLAYER_MONEY")
eventFrame:RegisterEvent("PLAYER_LOGOUT")

eventFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then
            return
        end
        ns.Database:Init()
        ns.Pricing:Init()
        ns.Inventory:Init()
        ns.GoldFlow:Init()
        ns.Transactions:Init()
        ns.Scanner:Init()
        ns.UI:Init()
        ns.Print("Loaded v" .. ns.VERSION .. ". Type /iv or /ivalue to open.")

    elseif event == "PLAYER_LOGIN" then
        ns.Database:EnsureCurrentCharacter("login")
        ns.Database:PruneOldHistory()
        ns.Pricing:EnsureRegistered()
        ns.Database:RecordDailyItemLedger()
        ns.UI:RefreshIfShown()

    elseif event == "PLAYER_ENTERING_WORLD" then
        ns.Database:EnsureCurrentCharacter("login")
        ns.Database:UpdateCurrentGold(false)
        ns.Pricing:EnsureRegistered()
        ns.UI:RefreshIfShown()

        if not ns.goldState.settleScheduled then
            ns.goldState.settleScheduled = true
            if C_Timer and C_Timer.After then
                C_Timer.After(1.5, function()
                    ns.Database:EnsureCurrentCharacter("login")
                    ns.Database:UpdateCurrentGold(false)
                    ns.UI:RefreshIfShown()
                end)
                C_Timer.After(5.0, function()
                    ns.goldState.settled = true
                    ns.Database:EnsureCurrentCharacter("login")
                    ns.Database:UpdateCurrentGold(true)
                    ns.Scanner:RecordSnapshotIfChanged("gold_settled", false)
                    ns.UI:RefreshIfShown()
                end)
            else
                ns.goldState.settled = true
                ns.Database:EnsureCurrentCharacter("login")
                ns.Database:UpdateCurrentGold(true)
                ns.UI:RefreshIfShown()
            end
        end

        ns.Scanner:ScheduleCarriedScan(2.0, "login")

    elseif event == "PLAYER_MONEY" then
        local wasSettled = ns.goldState.settled or ns.goldState.seenMoneyEvent
        ns.goldState.seenMoneyEvent = true
        ns.goldState.settled = true
        ns.Database:EnsureCurrentCharacter("login")
        local delta = ns.Database:UpdateCurrentGold(true)
        if wasSettled and ns.IsReadableNumber(delta) and delta ~= 0 and ns.GoldFlow then
            ns.GoldFlow:OnMoneyDelta(delta)
        end
        ns.Scanner:RecordSnapshotIfChanged("money", false)
        ns.UI:RefreshIfShown()

    elseif event == "PLAYER_LOGOUT" then
        ns.Scanner:OnPlayerLogout()
    end
end)

-------------------------------------------------------------------------------
-- Slash Commands (/ivalue and /iv)
-------------------------------------------------------------------------------

SLASH_IVALUE1 = "/ivalue"
SLASH_IVALUE2 = "/iv"
SlashCmdList["IVALUE"] = function(msg)
    local cleaned = trim(msg)
    local cmd, arg = cleaned:match("^(%S+)%s*(.*)$")
    cmd = string.lower(cmd or "")

    if cmd == "" then
        ns.UI:Toggle()

    elseif cmd == "scan" then
        local extras = {}
        if ns.Scanner:IsBankAccessible() then table.insert(extras, "open bank") end
        if ns.Scanner:IsMailAccessible() then table.insert(extras, "open mailbox") end
        local suffix = (#extras > 0) and (" and " .. table.concat(extras, " + ") .. "...") or "..."
        ns.Print("Scanning inventory" .. suffix)
        ns.Scanner:ManualRescan(function(summary)
            ns.Print(summary)
        end)

    elseif cmd == "export" then
        ns.UI:ShowExportDialog()

    elseif cmd == "log" or cmd == "trades" then
        local report = ns.Transactions:BuildTransactionReport()
        ns.UI:ShowCopyDialog("iValue Trade Log (v" .. ns.VERSION .. ")", report)

    elseif cmd == "quickgains" or cmd == "qg" or cmd == "mayday" or cmd == "movers" or cmd == "ledger" then
        local report = ns.Export:BuildQuickGainsReport()
        ns.UI:ShowCopyDialog("iValue Quick Gains — Sell for Quick Gold", report)

    elseif cmd == "history" then
        local report = ns.Scanner:BuildHistoryReport()
        ns.UI:ShowCopyDialog("iValue Wealth History (v" .. ns.VERSION .. ")", report)

    elseif cmd == "items" then
        ns.UI:InspectCharacter(nil)

    elseif cmd == "minimap" then
        local nextState = not ns.Database:IsMinimapButtonShown()
        ns.Database:SetMinimapButtonShown(nextState)
        ns.UI:ApplyMinimapVisibility()
        ns.Print("Minimap button " .. (nextState and "shown." or "hidden."))

    elseif cmd == "decimal" then
        local sep = trim(arg)
        if sep ~= "." and sep ~= "," then
            local cur = ns.Database:GetExportSettings().decimalSep
            ns.Print(string.format("Usage: /iv decimal .  OR  /iv decimal ,  (current: %q)", cur))
            return
        end
        ns.Database:SetExportDecimalSeparator(sep)
        ns.Print(string.format("TSV export decimal separator set to %q.", sep))
        if ns.UI.exportDialog and ns.UI.exportDialog:IsShown() then
            ns.UI:RefreshExportDialog()
        end

    elseif cmd == "reprice" then
        local count = ns.Pricing:RevalueAllCharacters("manual")
        ns.Database:RecordDailyItemLedger()
        ns.Scanner:RecordSnapshotIfChanged("reprice", true)
        ns.UI:RefreshIfShown()
        ns.Print(string.format("Re-valued stored inventories/banks/mail for %d character(s).", count))

    elseif cmd == "staledays" then
        local days = tonumber(arg)
        if not days or days < 1 or days > 365 then
            ns.Print(string.format(
                "Usage: /iv staledays <1 - 365> (current: %d days)",
                ns.Database:GetStalePriceDays()
            ))
            return
        end
        ns.Database:SetStalePriceDays(days)
        ns.Pricing:RevalueAllCharacters("staledays_changed")
        ns.UI:RefreshIfShown()
        ns.Print(string.format("Stale price threshold set to %d day(s) and re-evaluated.", ns.Database:GetStalePriceDays()))

    elseif cmd == "alpha" then
        local num = tonumber(arg)
        if not num or num < 0 or num > 1 then
            ns.Print(string.format(
                "Usage: /iv alpha <0.00 - 1.00> (current: %.2f)",
                ns.Database:GetBackgroundAlpha()
            ))
            return
        end
        ns.Database:SetBackgroundAlpha(num)
        ns.UI:ApplyAppearance()
        ns.Print(string.format("Background opacity set to %.2f.", ns.Database:GetBackgroundAlpha()))

    elseif cmd == "resetdata" then
        ns.UI:ShowResetConfirmDialog()

    elseif cmd == "reset" then
        ns.Database:ResetWindowLayout()
        ns.UI:ApplySavedLayout()
        ns.UI:ApplyAppearance()
        ns.UI:ApplyMinimapVisibility()
        ns.UI:UpdateMinimapButtonPosition()
        ns.Print("Window layout, opacity, and minimap button reset to defaults.")

    elseif cmd == "tradedebug" or cmd == "td" then
        local report = ns.Transactions:BuildLastTradeDebugReport()
        ns.UI:ShowCopyDialog("iValue Trade Trace (v" .. ns.VERSION .. ")", report)

    elseif cmd == "diag" then
        ns.RunDiagnostics()

    else
        ns.Print("Commands: /iv | /iv scan | /iv quickgains | /iv log | /iv export | /iv history | /iv minimap | /iv decimal <.|,> | /iv alpha <0.0-1.0> | /iv resetdata | /iv reset")
    end
end