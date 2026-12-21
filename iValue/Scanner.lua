local _, ns = ...

local Scanner = {}
ns.Scanner = Scanner

-- Minimum spacing (seconds) between automatic noisy bag/bank/mail-update snapshots.
local AUTO_SNAPSHOT_COOLDOWN = 60

local CHAR_BANK_MIN_BAG = 6
local CHAR_BANK_MAX_BAG = 14

-------------------------------------------------------------------------------
-- Lifecycle & Bag / Bank / Mail Event Registration
-------------------------------------------------------------------------------

local function safeRegisterEvent(frame, eventName)
    pcall(function()
        frame:RegisterEvent(eventName)
    end)
end

function Scanner:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self.bankOpen = false
    self.mailOpen = false
    self.ahOpen = false
    self.ahQueryPending = false
    self.ahQueryReason = nil
    self.ahQueryToken = 0
    self.ahDataReceivedThisSession = false
    self.pendingOutgoingMail = nil
    self.carriedDebounceToken = 0
    self.bankDebounceToken = 0
    self.mailDebounceToken = 0
    self.ahDebounceToken = 0

    local frame = CreateFrame("Frame")
    safeRegisterEvent(frame, "BAG_UPDATE_DELAYED")
    safeRegisterEvent(frame, "BANKFRAME_OPENED")
    safeRegisterEvent(frame, "BANKFRAME_CLOSED")
    safeRegisterEvent(frame, "PLAYERBANKSLOTS_CHANGED")
    safeRegisterEvent(frame, "MAIL_SHOW")
    safeRegisterEvent(frame, "MAIL_CLOSED")
    safeRegisterEvent(frame, "MAIL_INBOX_UPDATE")
    safeRegisterEvent(frame, "MAIL_SEND_SUCCESS")
    safeRegisterEvent(frame, "MAIL_FAILED")
    safeRegisterEvent(frame, "AUCTION_HOUSE_SHOW")
    safeRegisterEvent(frame, "AUCTION_HOUSE_CLOSED")
    safeRegisterEvent(frame, "OWNED_AUCTIONS_UPDATED")
    safeRegisterEvent(frame, "AUCTION_OWNED_LIST_UPDATE")
    safeRegisterEvent(frame, "AUCTION_HOUSE_AUCTION_CREATED")
    safeRegisterEvent(frame, "AUCTION_CANCELED")
    safeRegisterEvent(frame, "AUCTION_MULTISELL_UPDATE")
    safeRegisterEvent(frame, "AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    safeRegisterEvent(frame, "CHAT_MSG_SYSTEM")
    safeRegisterEvent(frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
    safeRegisterEvent(frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE")

    frame:SetScript("OnEvent", function(_, event, arg1)
        if event == "BAG_UPDATE_DELAYED" then
            local delay = self:IsMailAccessible() and 0.40 or 2.0
            self:ScheduleCarriedScan(delay, "bag_update")
            if self:IsBankAccessible() then
                self:ScheduleBankScan(1.5, "bank_update")
            end
            if self:IsAuctionHouseAccessible() then
                -- Catches posting/cancelling from Auctionator, TSM, or any AH tab
                self:RequestOwnedAuctionsRefresh(1.0, "ah_bag_update")
            end

        elseif event == "BANKFRAME_OPENED" then
            self:OnBankOpened()

        elseif event == "BANKFRAME_CLOSED" then
            self:OnBankClosed()

        elseif event == "MAIL_SHOW" then
            self:OnMailOpened()

        elseif event == "MAIL_CLOSED" then
            self.pendingOutgoingMail = nil
            self:OnMailClosed()

        elseif event == "MAIL_INBOX_UPDATE" then
            if self:IsMailAccessible() then
                self:ScheduleMailScan(0.20, "mail_update")
            end

        elseif event == "MAIL_SEND_SUCCESS" then
            if self.pendingOutgoingMail then
                local committed = ns.Database:RecordOutgoingTransit(self.pendingOutgoingMail)
                self.pendingOutgoingMail = nil
                if committed then
                    ns.Database:RecordDailyItemLedger()
                    ns.UI:RefreshIfShown()
                end
            end

        elseif event == "MAIL_FAILED" then
            self.pendingOutgoingMail = nil

        elseif event == "AUCTION_HOUSE_SHOW" then
            self:OnAuctionHouseOpened()

        elseif event == "AUCTION_HOUSE_CLOSED" then
            self:OnAuctionHouseClosed()

        elseif event == "OWNED_AUCTIONS_UPDATED" or event == "AUCTION_OWNED_LIST_UPDATE" then
            if self:IsAuctionHouseAccessible() then
                self.ahDataReceivedThisSession = true
                self:ScheduleAuctionScan(0.20, self.ahQueryReason or "ah_update")
            end

        elseif event == "AUCTION_HOUSE_AUCTION_CREATED" or event == "AUCTION_MULTISELL_UPDATE" then
            if self:IsAuctionHouseAccessible() then
                self:RequestOwnedAuctionsRefresh(0.50, "ah_post")
            end

        elseif event == "AUCTION_CANCELED" then
            if self:IsAuctionHouseAccessible() then
                self:RequestOwnedAuctionsRefresh(0.50, "ah_cancel")
            end

        elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
            if self.ahQueryPending and self:IsAuctionHouseAccessible() then
                self:ExecuteOwnedAuctionsQuery()
            end

        elseif event == "CHAT_MSG_SYSTEM" then
            if self:IsAuctionHouseAccessible() and ns.IsReadableString(arg1) then
                local startedMsg = _G and _G.ERR_AUCTION_STARTED
                local removedMsg = _G and _G.ERR_AUCTION_REMOVED
                if (ns.IsReadableString(startedMsg) and arg1 == startedMsg)
                    or (ns.IsReadableString(removedMsg) and arg1 == removedMsg)
                then
                    self:RequestOwnedAuctionsRefresh(0.50, "ah_sysmsg")
                end
            end

        elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
            local pTypes = Enum and Enum.PlayerInteractionType
            if pTypes then
                if pTypes.Banker ~= nil and arg1 == pTypes.Banker then
                    self:OnBankOpened()
                elseif pTypes.MailInfo ~= nil and arg1 == pTypes.MailInfo then
                    self:OnMailOpened()
                elseif pTypes.Auctioneer ~= nil and arg1 == pTypes.Auctioneer then
                    self:OnAuctionHouseOpened()
                end
            end

        elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
            local pTypes = Enum and Enum.PlayerInteractionType
            if pTypes then
                if pTypes.Banker ~= nil and arg1 == pTypes.Banker then
                    self:OnBankClosed()
                elseif pTypes.MailInfo ~= nil and arg1 == pTypes.MailInfo then
                    self:OnMailClosed()
                elseif pTypes.Auctioneer ~= nil and arg1 == pTypes.Auctioneer then
                    self:OnAuctionHouseClosed()
                end
            end

        elseif event == "PLAYERBANKSLOTS_CHANGED" then
            if self:IsBankAccessible() then
                self:ScheduleBankScan(1.0, "bank_update")
            end
        end
    end)

    self.eventFrame = frame
    self:HookSendMail()
    self:HookAuctionHouse()
end

function Scanner:HookAuctionHouse()
    if self.ahHooked or type(hooksecurefunc) ~= "function" then
        return
    end
    self.ahHooked = true

    local function onAhAction(reason)
        if self:IsAuctionHouseAccessible() then
            self:RequestOwnedAuctionsRefresh(0.55, reason)
        end
    end

    if type(C_AuctionHouse) == "table" then
        if type(C_AuctionHouse.PostItem) == "function" then
            pcall(hooksecurefunc, C_AuctionHouse, "PostItem", function() onAhAction("ah_post") end)
        end
        if type(C_AuctionHouse.PostCommodity) == "function" then
            pcall(hooksecurefunc, C_AuctionHouse, "PostCommodity", function() onAhAction("ah_post") end)
        end
        if type(C_AuctionHouse.CancelAuction) == "function" then
            pcall(hooksecurefunc, C_AuctionHouse, "CancelAuction", function() onAhAction("ah_cancel") end)
        end
    end

    if type(PostAuction) == "function" then
        pcall(hooksecurefunc, "PostAuction", function() onAhAction("ah_post") end)
    end
    if type(CancelAuction) == "function" then
        pcall(hooksecurefunc, "CancelAuction", function() onAhAction("ah_cancel") end)
    end
end

function Scanner:HookSendMail()
    if self.sendMailHooked or type(hooksecurefunc) ~= "function" or type(SendMail) ~= "function" then
        return
    end
    self.sendMailHooked = true
    hooksecurefunc("SendMail", function(recipient)
        if not ns.IsReadableString(recipient) or recipient == "" then
            self.pendingOutgoingMail = nil
            return
        end
        local gold = (type(GetSendMailMoney) == "function") and (GetSendMailMoney() or 0) or 0
        local maxSend = ns.IsReadableNumber(ATTACHMENTS_MAX_SEND) and ATTACHMENTS_MAX_SEND or 12
        local items = {}
        if type(GetSendMailItem) == "function" then
            for slot = 1, maxSend do
                local okIt, itemName, itemID, _, count = pcall(GetSendMailItem, slot)
                if okIt and ns.IsReadableNumber(itemID) then
                    local qty = (ns.IsReadableNumber(count) and count > 0) and count or 1
                    local link = nil
                    if type(GetSendMailItemLink) == "function" then
                        local okL, l = pcall(GetSendMailItemLink, slot)
                        if okL and ns.IsReadableString(l) then
                            link = l
                        end
                    end
                    local cat = "other"
                    if C_Item and type(C_Item.GetItemInfo) == "function" then
                        local okM, _, _, _, _, _, _, _, _, _, _, _, classID, _, _, _, _, isReagent = pcall(C_Item.GetItemInfo, link or itemID)
                        if okM and ns.Inventory and type(ns.Inventory.ClassifyItem) == "function" then
                            cat = ns.Inventory:ClassifyItem(classID, isReagent)
                        end
                    end
                    table.insert(items, {
                        itemID = itemID,
                        name = ns.IsReadableString(itemName) and itemName or ("Item #" .. itemID),
                        link = link,
                        category = cat,
                        quantity = qty,
                    })
                end
            end
        end
        if gold > 0 or #items > 0 then
            self.pendingOutgoingMail = {
                recipient = recipient,
                gold = gold,
                items = items,
            }
        else
            self.pendingOutgoingMail = nil
        end
    end)
end

function Scanner:OnBankOpened()
    self.bankOpen = true
    self:ScheduleBankScan(0.5, "bank_open")
end

function Scanner:OnBankClosed()
    self.bankOpen = false
    self.bankDebounceToken = (self.bankDebounceToken or 0) + 1
end

function Scanner:OnMailOpened()
    self.mailOpen = true
    self:ScheduleMailScan(0.35, "mail_open")
end

function Scanner:OnMailClosed()
    self.mailOpen = false
    self.mailDebounceToken = (self.mailDebounceToken or 0) + 1
end

function Scanner:ExecuteOwnedAuctionsQuery()
    if not self:IsAuctionHouseAccessible() then
        self.ahQueryPending = false
        return false
    end

    if type(C_AuctionHouse) == "table" and type(C_AuctionHouse.QueryOwnedAuctions) == "function" then
        if type(C_AuctionHouse.IsThrottledMessageSystemReady) == "function" then
            local okReady, ready = pcall(C_AuctionHouse.IsThrottledMessageSystemReady)
            if okReady and ready == false then
                -- Defer politely until AUCTION_HOUSE_THROTTLED_SYSTEM_READY so we never collide with Auctionator
                self.ahQueryPending = true
                return false
            end
        end
        self.ahQueryPending = false
        pcall(C_AuctionHouse.QueryOwnedAuctions, {})
        return true
    elseif type(GetOwnerAuctionItems) == "function" then
        self.ahQueryPending = false
        pcall(GetOwnerAuctionItems)
        return true
    end

    self.ahQueryPending = false
    return false
end

function Scanner:RequestOwnedAuctionsRefresh(delaySeconds, reason)
    if not self:IsAuctionHouseAccessible() then
        return
    end
    self.ahQueryPending = true
    self.ahQueryReason = reason or "ah_update"
    self.ahQueryToken = (self.ahQueryToken or 0) + 1
    local myToken = self.ahQueryToken
    local delay = tonumber(delaySeconds) or 0.45

    if delay <= 0 or not (C_Timer and C_Timer.After) then
        self:ExecuteOwnedAuctionsQuery()
        return
    end

    C_Timer.After(delay, function()
        if myToken ~= self.ahQueryToken then
            return
        end
        if not self:IsAuctionHouseAccessible() then
            self.ahQueryPending = false
            return
        end
        self:ExecuteOwnedAuctionsQuery()
    end)
end

function Scanner:OnAuctionHouseOpened()
    self.ahOpen = true
    self.ahDataReceivedThisSession = false
    -- Short delay lets Auctionator/Blizzard initialize their AH frame cleanly before querying owned listings
    self:RequestOwnedAuctionsRefresh(0.45, "ah_open")
end

function Scanner:OnAuctionHouseClosed()
    self.ahOpen = false
    self.ahQueryPending = false
    self.ahQueryToken = (self.ahQueryToken or 0) + 1
    self.ahDebounceToken = (self.ahDebounceToken or 0) + 1
end

-------------------------------------------------------------------------------
-- Bank & Mail Accessibility Guards
-------------------------------------------------------------------------------

function Scanner:GetCharacterBankBagIDs()
    local bagIDs = {}
    local seen = {}

    if C_Bank and type(C_Bank.FetchPurchasedBankTabIDs) == "function"
        and Enum and Enum.BankType and Enum.BankType.Character ~= nil
    then
        local ok, tabIDs = pcall(C_Bank.FetchPurchasedBankTabIDs, Enum.BankType.Character)
        if ok and type(tabIDs) == "table" then
            for _, bagID in ipairs(tabIDs) do
                if ns.IsReadableNumber(bagID)
                    and bagID >= CHAR_BANK_MIN_BAG
                    and bagID <= CHAR_BANK_MAX_BAG
                    and not seen[bagID]
                then
                    seen[bagID] = true
                    table.insert(bagIDs, bagID)
                end
            end
        end
    end

    if #bagIDs == 0 then
        return ns.Inventory.CHARACTER_BANK_BAG_IDS
    end

    table.sort(bagIDs)
    return bagIDs
end

function Scanner:GetAccessibleBankSlotCount()
    if not C_Container or type(C_Container.GetContainerNumSlots) ~= "function" then
        return 0
    end
    local total = 0
    for _, bagID in ipairs(self:GetCharacterBankBagIDs()) do
        local ok, slots = pcall(C_Container.GetContainerNumSlots, bagID)
        if ok and ns.IsReadableNumber(slots) and slots > 0 then
            total = total + slots
        end
    end
    return total
end

function Scanner:IsBankAccessible()
    local apiSaysOpen = false
    if C_Bank and type(C_Bank.CanViewBank) == "function"
        and Enum and Enum.BankType and Enum.BankType.Character ~= nil
    then
        local ok, canView = pcall(C_Bank.CanViewBank, Enum.BankType.Character)
        if ok and canView == true then
            apiSaysOpen = true
        end
    end

    if not self.bankOpen and not apiSaysOpen then
        return false
    end

    return self:GetAccessibleBankSlotCount() > 0
end

function Scanner:IsMailAccessible()
    return self.mailOpen == true
end

function Scanner:IsAuctionHouseAccessible()
    if self.ahOpen == true then
        return true
    end
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        return true
    end
    if AuctionFrame and AuctionFrame.IsShown and AuctionFrame:IsShown() then
        return true
    end
    return false
end

-------------------------------------------------------------------------------
-- Scan Scheduling & Execution (Carried, Bank & Mail)
-------------------------------------------------------------------------------

function Scanner:ScheduleCarriedScan(delaySeconds, reason)
    local delay = tonumber(delaySeconds) or 1.5
    self.carriedDebounceToken = (self.carriedDebounceToken or 0) + 1
    local myToken = self.carriedDebounceToken

    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            if myToken ~= self.carriedDebounceToken then
                return
            end
            self:ScanCarried(reason or "scheduled")
        end)
    else
        self:ScanCarried(reason or "scheduled")
    end
end

function Scanner:ScheduleBankScan(delaySeconds, reason)
    local delay = tonumber(delaySeconds) or 1.0
    self.bankDebounceToken = (self.bankDebounceToken or 0) + 1
    local myToken = self.bankDebounceToken

    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            if myToken ~= self.bankDebounceToken then
                return
            end
            self:ScanBank(reason or "bank_update")
        end)
    else
        self:ScanBank(reason or "bank_update")
    end
end

function Scanner:ScheduleMailScan(delaySeconds, reason)
    local delay = tonumber(delaySeconds) or 0.25
    self.mailDebounceToken = (self.mailDebounceToken or 0) + 1
    local myToken = self.mailDebounceToken

    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            if myToken ~= self.mailDebounceToken then
                return
            end
            self:ScanMail(reason or "mail_update")
        end)
    else
        self:ScanMail(reason or "mail_update")
    end
end

function Scanner:ScheduleAuctionScan(delaySeconds, reason)
    local delay = tonumber(delaySeconds) or 0.35
    self.ahDebounceToken = (self.ahDebounceToken or 0) + 1
    local myToken = self.ahDebounceToken

    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            if myToken ~= self.ahDebounceToken then
                return
            end
            self:ScanAuctions(reason or "ah_update")
        end)
    else
        self:ScanAuctions(reason or "ah_update")
    end
end

function Scanner:ScanCarried(reason, onComplete)
    ns.Inventory:ScanBags(ns.Inventory.CARRIED_BAG_IDS, "carried", reason or "manual", function(result)
        result.valuation = ns.Pricing:ValueItemList(result.items)
        ns.Database:SaveInventoryScan(result)
        ns.Database:RecordDailyItemLedger()

        local forceImmediate = (reason == "login" or reason == "manual")
        self:RecordSnapshotIfChanged(reason or "inventory", forceImmediate)
        ns.UI:RefreshIfShown()

        if type(onComplete) == "function" then
            onComplete(result)
        end
    end)
end

function Scanner:ScanBank(reason, onComplete)
    if not self:IsBankAccessible() then
        if type(onComplete) == "function" then
            onComplete(nil)
        end
        return false
    end

    local bankBags = self:GetCharacterBankBagIDs()
    ns.Inventory:ScanBags(bankBags, "bank", reason or "bank_open", function(result)
        if not result or not result.stats or (result.stats.totalSlotsChecked or 0) <= 0 then
            if type(onComplete) == "function" then
                onComplete(nil)
            end
            return
        end

        result.valuation = ns.Pricing:ValueItemList(result.items)
        ns.Database:SaveBankScan(result)
        ns.Database:RecordDailyItemLedger()

        local forceImmediate = (reason == "bank_open" or reason == "manual")
        self:RecordSnapshotIfChanged(reason or "bank", forceImmediate)
        ns.UI:RefreshIfShown()

        if type(onComplete) == "function" then
            onComplete(result)
        end
    end)
    return true
end

function Scanner:ScanMail(reason, onComplete)
    if not self:IsMailAccessible() then
        if type(onComplete) == "function" then
            onComplete(nil)
        end
        return false
    end

    if ns.Transactions and type(ns.Transactions.ScanInboxForPurchases) == "function" then
        ns.Transactions:ScanInboxForPurchases()
    end

    local started = ns.Inventory:ScanInbox(reason or "mail_open", function(result)
        if not result then
            if type(onComplete) == "function" then
                onComplete(nil)
            end
            return
        end

        result.valuation = ns.Pricing:ValueItemList(result.items)
        ns.Database:SaveMailScan(result)
        ns.Database:RecordDailyItemLedger()

        local forceImmediate = (reason == "mail_open" or reason == "manual")
        self:RecordSnapshotIfChanged(reason or "mail", forceImmediate)
        ns.UI:RefreshIfShown()

        if type(onComplete) == "function" then
            onComplete(result)
        end
    end)

    if not started and type(onComplete) == "function" then
        onComplete(nil)
    end
    return started
end

function Scanner:ScanAuctions(reason, onComplete)
    if not self:IsAuctionHouseAccessible() then
        if type(onComplete) == "function" then
            onComplete(nil)
        end
        return false
    end

    local started = ns.Inventory:ScanOwnedAuctions(reason or "ah_update", function(result)
        if not result then
            if type(onComplete) == "function" then
                onComplete(nil)
            end
            return
        end

        result.valuation = ns.Pricing:ValueItemList(result.items)
        ns.Database:SaveAuctionScan(result)
        ns.Database:RecordDailyItemLedger()

        local forceImmediate = (reason == "ah_open" or reason == "manual")
        self:RecordSnapshotIfChanged(reason or "auctions", forceImmediate)
        ns.UI:RefreshIfShown()

        if type(onComplete) == "function" then
            onComplete(result)
        end
    end)

    if not started and type(onComplete) == "function" then
        onComplete(nil)
    end
    return started
end

function Scanner:ManualRescan(onComplete)
    local bankWasOpen = self:IsBankAccessible()
    local mailWasOpen = self:IsMailAccessible()
    local ahWasOpen = self:IsAuctionHouseAccessible()
    local pending = 1 + (bankWasOpen and 1 or 0) + (mailWasOpen and 1 or 0) + (ahWasOpen and 1 or 0)
    local carriedRes, bankRes, mailRes, ahRes = nil, nil, nil, nil

    local function checkDone()
        pending = pending - 1
        if pending > 0 then
            return
        end

        local parts = {}
        if carriedRes and carriedRes.valuation then
            local v = carriedRes.valuation
            table.insert(parts, string.format(
                "Inv %s (%d priced, %d missing)",
                ns.FormatGold(v.totalValue),
                v.pricedUnique or 0,
                v.missingPriceUnique or 0
            ))
        end
        if bankRes and bankRes.valuation then
            table.insert(parts, "Bank " .. ns.FormatGold(bankRes.valuation.totalValue))
        elseif not bankWasOpen then
            table.insert(parts, "Bank preserved")
        end
        if mailRes and mailRes.valuation then
            local mTotal = ((mailRes.mailMeta and mailRes.mailMeta.mailGold) or 0) + (mailRes.valuation.totalValue or 0)
            table.insert(parts, "Mail " .. ns.FormatGold(mTotal))
        elseif not mailWasOpen then
            table.insert(parts, "Mail preserved")
        end
        if ahRes and ahRes.valuation then
            table.insert(parts, "AH " .. ns.FormatGold(ahRes.valuation.totalValue))
        elseif not ahWasOpen then
            table.insert(parts, "AH preserved")
        end

        local msg = "Rescan complete: " .. table.concat(parts, " | ")
        if type(onComplete) == "function" then
            onComplete(msg)
        end
    end

    self:ScanCarried("manual", function(res)
        carriedRes = res
        checkDone()
    end)

    if bankWasOpen then
        self:ScanBank("manual", function(res)
            bankRes = res
            checkDone()
        end)
    end

    if mailWasOpen then
        self:ScanMail("manual", function(res)
            mailRes = res
            checkDone()
        end)
    end

    if ahWasOpen then
        self:RequestOwnedAuctionsRefresh(0, "manual")
        self:ScanAuctions("manual", function(res)
            ahRes = res
            checkDone()
        end)
    end
end

-------------------------------------------------------------------------------
-- Append-Only Historical Snapshots (Deduplicated)
-------------------------------------------------------------------------------

local function buildSnapshotFromRecord(record, reason)
    local w = ns.Database:GetCharacterWealth(record)
    return {
        timestamp = time(),
        reason = reason or "scan",
        character = record.name,
        realm = record.realm,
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
        auctionsValue = w.hasAuctionData and w.auctionsValue or nil,
        hasAuctionData = w.hasAuctionData,
        transitValue = w.hasTransitData and w.transitValue or nil,
        hasTransitData = w.hasTransitData,
        totalWealth = w.totalWealth,
        missingPriceUnique = w.missingPriceUnique,
        stalePriceUnique = w.stalePriceUnique,
    }
end

local function snapshotsMatch(a, b)
    if not a or not b then
        return false
    end
    return a.gold == b.gold
        and a.equipment == b.equipment
        and a.materials == b.materials
        and a.consumables == b.consumables
        and a.other == b.other
        and a.inventoryValue == b.inventoryValue
        and a.bankValue == b.bankValue
        and a.hasBankData == b.hasBankData
        and a.mailValue == b.mailValue
        and a.hasMailData == b.hasMailData
        and a.auctionsValue == b.auctionsValue
        and a.hasAuctionData == b.hasAuctionData
        and a.transitValue == b.transitValue
        and a.totalWealth == b.totalWealth
        and a.missingPriceUnique == b.missingPriceUnique
end

function Scanner:RecordSnapshotIfChanged(reason, forceImmediate)
    local record = ns.Database:GetCurrentCharacterRecord()
    if not record then
        return false
    end

    if not record.inventory or not record.inventory.valuation then
        return false
    end

    local candidate = buildSnapshotFromRecord(record, reason)
    local latest = ns.Database:GetLatestSnapshot(record)

    if not latest then
        return ns.Database:AppendSnapshot(record, candidate)
    end

    if snapshotsMatch(latest, candidate) then
        return false
    end

    if not forceImmediate then
        local elapsed = candidate.timestamp - (latest.timestamp or 0)
        if elapsed < AUTO_SNAPSHOT_COOLDOWN then
            return false
        end
    end

    return ns.Database:AppendSnapshot(record, candidate)
end

function Scanner:OnPlayerLogout()
    ns.Database:RecordDailyItemLedger()
    self:RecordSnapshotIfChanged("logout", true)
    ns.Database:RecordLogout()
end

-------------------------------------------------------------------------------
-- Account-Wide Item Search (Bags + Last-Known Banks + Last-Known Mailboxes)
-------------------------------------------------------------------------------

function Scanner:SearchItems(rawQuery)
    local query = (type(rawQuery) == "string") and rawQuery:gsub("^%s*(.-)%s*$", "%1") or ""
    local lowerQuery = string.lower(query)
    if lowerQuery == "" then
        return {
            query = "",
            matches = {},
            totalQty = 0,
            totalValue = 0,
            characterCount = 0,
        }
    end

    local matches = {}
    local totalQty = 0
    local totalValue = 0
    local charSet = {}

    local function scanContainer(char, container, locationLabel)
        if not container or type(container.items) ~= "table" then
            return
        end
        for _, item in ipairs(container.items) do
            local name = item.name or ""
            local cat = item.category or ""
            local subType = item.itemSubType or ""
            local idStr = tostring(item.itemID or "")

            local matched = string.find(string.lower(name), lowerQuery, 1, true) ~= nil
                or string.find(string.lower(cat), lowerQuery, 1, true) ~= nil
                or string.find(string.lower(subType), lowerQuery, 1, true) ~= nil
                or (idStr ~= "" and idStr == lowerQuery)

            if matched then
                local qty = item.quantity or 0
                local val = item.totalValue
                table.insert(matches, {
                    item = item,
                    name = name,
                    itemID = item.itemID,
                    category = cat,
                    quantity = qty,
                    unitPrice = item.unitPrice,
                    totalValue = val,
                    priceStatus = item.priceStatus or "missing",
                    priceAgeDays = item.priceAgeDays,
                    location = locationLabel,
                    charRecord = char,
                    charName = char.name or "?",
                    charClassFile = char.classFile,
                    realm = char.realm or "Forever",
                })
                totalQty = totalQty + qty
                if ns.IsReadableNumber(val) then
                    totalValue = totalValue + val
                end
                charSet[char.key or char.name or "?"] = true
            end
        end
    end

    for _, char in pairs(ns.Database:GetAllCharacters()) do
        scanContainer(char, char.inventory, "Inv")
        scanContainer(char, char.bank, "Bank")
        scanContainer(char, char.mail, "Mail")
        scanContainer(char, char.auctions, "AH")
        scanContainer(char, char.transit, "Transit")
    end

    table.sort(matches, function(a, b)
        local va = a.totalValue or -1
        local vb = b.totalValue or -1
        if va ~= vb then
            return va > vb
        end
        if a.quantity ~= b.quantity then
            return a.quantity > b.quantity
        end
        if a.name ~= b.name then
            return a.name < b.name
        end
        return a.charName < b.charName
    end)

    local charCount = 0
    for _ in pairs(charSet) do
        charCount = charCount + 1
    end

    return {
        query = query,
        matches = matches,
        totalQty = totalQty,
        totalValue = totalValue,
        characterCount = charCount,
    }
end

-------------------------------------------------------------------------------
-- Inspection & History Reports (Carried, Bank & Mailbox)
-------------------------------------------------------------------------------

local function appendContainerBreakdown(lines, title, containerData, isMail)
    local function add(s)
        table.insert(lines, s)
    end

    add("")
    add("================================================================")
    add(title)
    add("================================================================")

    if not containerData then
        add("  Not scanned yet.")
        return
    end

    local stats = containerData.stats or {}
    local val = containerData.valuation or {}
    local byCatVal = val.byCategoryValue or {}

    if isMail then
        local mailGold = containerData.mailGold or 0
        local mailItemsVal = val.totalValue or 0
        local capNote = containerData.isPartial
            and string.format(" [PARTIAL: %d/%d mails visible - 50-mail client cap]", containerData.numMails or 0, containerData.totalMails or 0)
            or string.format(" (%d mail(s))", containerData.numMails or 0)

        add(string.format(
            "Scanned: %s (%s)%s | Priced: %s",
            ns.FormatTimestamp(containerData.scannedAt),
            tostring(containerData.reason or "?"),
            capNote,
            ns.FormatTimestamp(val.valuedAt)
        ))
        add(string.format(
            "Mail Gold: %s | Mail Items: %s | Mail Subtotal: %s | Excluded C.O.D. Mails: %d",
            ns.FormatGoldPlain(mailGold),
            ns.FormatGoldPlain(mailItemsVal),
            ns.FormatGoldPlain(mailGold + mailItemsVal),
            containerData.excludedCODCount or 0
        ))
    else
        add(string.format(
            "Scanned: %s (%s) | Priced: %s | Subtotal: %s",
            ns.FormatTimestamp(containerData.scannedAt),
            tostring(containerData.reason or "?"),
            ns.FormatTimestamp(val.valuedAt),
            ns.FormatGoldPlain(val.totalValue or 0)
        ))
    end

    add(string.format(
        "Coverage: %d priced, %d missing, %d stale (>%dd) | Excluded: %d bound, %d poor, %d conjured, %d lockbox | Unresolved: %d",
        val.pricedUnique or 0,
        val.missingPriceUnique or 0,
        val.stalePriceUnique or 0,
        val.staleThresholdDays or ns.Database:GetStalePriceDays(),
        stats.excludedBoundQty or 0,
        stats.excludedPoorQty or 0,
        stats.excludedConjuredQty or 0,
        stats.excludedContainerQty or 0,
        stats.unresolvedCount or 0
    ))

    local grouped = {}
    for _, cat in ipairs(ns.Inventory.CATEGORY_ORDER) do
        grouped[cat] = {}
    end
    for _, item in ipairs(containerData.items or {}) do
        local cat = grouped[item.category] and item.category or "other"
        table.insert(grouped[cat], item)
    end

    local missingList = {}

    for _, cat in ipairs(ns.Inventory.CATEGORY_ORDER) do
        local list = grouped[cat]
        table.sort(list, function(a, b)
            local va = a.totalValue or -1
            local vb = b.totalValue or -1
            if va ~= vb then
                return va > vb
            end
            return (a.name or "") < (b.name or "")
        end)

        add("")
        add(string.format(
            "--- %s (%d unique | Est: %s) ---",
            ns.Inventory.CATEGORY_LABELS[cat],
            #list,
            ns.FormatGoldPlain(byCatVal[cat] or 0)
        ))
        if #list == 0 then
            add("  (none)")
        else
            for _, item in ipairs(list) do
                local status = item.priceStatus or "missing"
                if status == "missing" or status == "unavailable" then
                    table.insert(missingList, item)
                    add(string.format(
                        "  x%-4d %-32s [%s] (ID:%d)",
                        item.quantity or 0,
                        item.name or "?",
                        string.upper(status),
                        item.itemID or 0
                    ))
                else
                    local ageStr = ns.IsReadableNumber(item.priceAgeDays)
                        and string.format("%dd", item.priceAgeDays)
                        or "?d"
                    local staleTag = (status == "stale") and " [STALE]" or ""
                    add(string.format(
                        "  x%-4d %-32s %12s ea = %14s (%s)%s",
                        item.quantity or 0,
                        item.name or "?",
                        ns.FormatGoldPlain(item.unitPrice),
                        ns.FormatGoldPlain(item.totalValue),
                        ageStr,
                        staleTag
                    ))
                end
            end
        end
    end

    if #missingList > 0 then
        add("")
        add(string.format("--- Missing Prices (%d unique - NOT counted as 0g) ---", #missingList))
        for _, item in ipairs(missingList) do
            add(string.format(
                "  x%-4d %-32s [ID:%d | %s/%s]",
                item.quantity or 0,
                item.name or "?",
                item.itemID or 0,
                tostring(item.itemType or ""),
                tostring(item.itemSubType or "")
            ))
        end
    end

    if containerData.unresolvedItems and #containerData.unresolvedItems > 0 then
        add("")
        add("--- Unresolved Metadata (Skipped Conservatively) ---")
        for _, u in ipairs(containerData.unresolvedItems) do
            add(string.format("  x%-4d %s [ID:%d | loc:%d slot:%d]", u.quantity, u.name, u.itemID, u.bagID, u.slot))
        end
    end
end

function Scanner:BuildInspectionReport(targetRecord)
    local record = targetRecord or ns.Database:GetCurrentCharacterRecord()
    if not record then
        return "No character record found yet. Run /iv scan first."
    end

    local w = ns.Database:GetCharacterWealth(record)
    local lines = {}
    table.insert(lines, string.format("=== iValue Breakdown: %s (%s) ===", record.name or "?", record.realm or "Forever"))
    table.insert(lines, string.format(
        "Raw Gold: %s | Inv: %s | Bank: %s | Mail: %s | Total Est. Wealth: %s",
        ns.FormatGoldPlain(w.gold),
        ns.FormatGoldPlain(w.inventoryValue),
        w.hasBankData and ns.FormatGoldPlain(w.bankValue) or "Not scanned",
        w.hasMailData and ns.FormatGoldPlain(w.mailValue) or "Not scanned",
        ns.FormatGoldPlain(w.totalWealth)
    ))

    appendContainerBreakdown(lines, "CARRIED INVENTORY (Bags 0-5)", record.inventory, false)
    appendContainerBreakdown(lines, "CHARACTER BANK (Last Known Snapshot, Tabs 6-14)", record.bank, false)
    appendContainerBreakdown(lines, "MAILBOX (Last Known Snapshot)", record.mail, true)

    return table.concat(lines, "\n")
end

function Scanner:BuildHistoryReport()
    local chars = ns.Database:GetSortedCharacters()
    local lines = {}
    table.insert(lines, "=== iValue Historical Snapshots (Account-Wide) ===")

    local totalRows = 0
    for _, char in ipairs(chars) do
        local snaps = char.snapshots or {}
        table.insert(lines, "")
        table.insert(lines, string.format("--- %s (%s) : %d snapshot(s) ---", char.name or "?", char.realm or "Forever", #snaps))
        if #snaps == 0 then
            table.insert(lines, "  (no snapshots recorded yet)")
        else
            for i = #snaps, 1, -1 do
                local s = snaps[i]
                totalRows = totalRows + 1
                local bankStr = s.hasBankData and ns.FormatGoldPlain(s.bankValue or 0) or "Unscanned"
                local mailStr = s.hasMailData and ns.FormatGoldPlain(s.mailValue or 0) or "Unscanned"
                table.insert(lines, string.format(
                    "  %s [%-12s] Gold: %-11s | Inv: %-11s | Bank: %-11s | Mail: %-11s | Total: %-11s | ?%d",
                    ns.FormatTimestamp(s.timestamp),
                    tostring(s.reason or "scan"),
                    ns.FormatGoldPlain(s.gold or 0),
                    ns.FormatGoldPlain(s.inventoryValue or 0),
                    bankStr,
                    mailStr,
                    ns.FormatGoldPlain(s.totalWealth or 0),
                    s.missingPriceUnique or 0
                ))
            end
        end
    end

    table.insert(lines, 2, string.format("Total Recorded Snapshots: %d across %d character(s)", totalRows, #chars))
    return table.concat(lines, "\n")
end