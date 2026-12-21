local _, ns = ...

local GoldFlow = {}
ns.GoldFlow = GoldFlow

local function nowClock()
    return (type(GetTime) == "function" and GetTime()) or 0
end

local function safeRegister(frame, eventName)
    pcall(function()
        frame:RegisterEvent(eventName)
    end)
end

function GoldFlow:Init()
    if self.initialized then
        return
    end
    self.initialized = true

    self.merchantOpen = false
    self.mailOpen = false
    self.ahOpen = false
    self.tradeOpen = false
    self.trainerOpen = false
    self.taxiOpen = false
    self.lootOpen = false

    self.lastRepairAt = 0
    self.lastQuestAt = 0
    self.lastLootMoneyAt = 0
    self.lastTradeClosedAt = 0
    self.lastAhClosedAt = 0
    self.lastMailClosedAt = 0
    self.lastTaxiAt = 0

    local frame = CreateFrame("Frame")
    safeRegister(frame, "MERCHANT_SHOW")
    safeRegister(frame, "MERCHANT_CLOSED")
    safeRegister(frame, "QUEST_TURNED_IN")
    safeRegister(frame, "QUEST_COMPLETE")
    safeRegister(frame, "LOOT_OPENED")
    safeRegister(frame, "LOOT_CLOSED")
    safeRegister(frame, "CHAT_MSG_MONEY")
    safeRegister(frame, "MAIL_SHOW")
    safeRegister(frame, "MAIL_CLOSED")
    safeRegister(frame, "TRADE_SHOW")
    safeRegister(frame, "TRADE_CLOSED")
    safeRegister(frame, "AUCTION_HOUSE_SHOW")
    safeRegister(frame, "AUCTION_HOUSE_CLOSED")
    safeRegister(frame, "TRAINER_SHOW")
    safeRegister(frame, "TRAINER_CLOSED")
    safeRegister(frame, "TAXIMAP_OPENED")
    safeRegister(frame, "TAXIMAP_CLOSED")
    safeRegister(frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
    safeRegister(frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE")

    frame:SetScript("OnEvent", function(_, event, arg1)
        local t = nowClock()
        if event == "MERCHANT_SHOW" then
            self.merchantOpen = true
        elseif event == "MERCHANT_CLOSED" then
            self.merchantOpen = false
        elseif event == "QUEST_TURNED_IN" or event == "QUEST_COMPLETE" then
            self.lastQuestAt = t
        elseif event == "LOOT_OPENED" then
            self.lootOpen = true
            self.lastLootMoneyAt = t
        elseif event == "LOOT_CLOSED" then
            self.lootOpen = false
            self.lastLootMoneyAt = t
        elseif event == "CHAT_MSG_MONEY" then
            self.lastLootMoneyAt = t
        elseif event == "MAIL_SHOW" then
            self.mailOpen = true
        elseif event == "MAIL_CLOSED" then
            self.mailOpen = false
            self.lastMailClosedAt = t
        elseif event == "TRADE_SHOW" then
            self.tradeOpen = true
        elseif event == "TRADE_CLOSED" then
            self.tradeOpen = false
            self.lastTradeClosedAt = t
        elseif event == "AUCTION_HOUSE_SHOW" then
            self.ahOpen = true
        elseif event == "AUCTION_HOUSE_CLOSED" then
            self.ahOpen = false
            self.lastAhClosedAt = t
        elseif event == "TRAINER_SHOW" then
            self.trainerOpen = true
        elseif event == "TRAINER_CLOSED" then
            self.trainerOpen = false
        elseif event == "TAXIMAP_OPENED" then
            self.taxiOpen = true
            self.lastTaxiAt = t
        elseif event == "TAXIMAP_CLOSED" then
            self.taxiOpen = false
            self.lastTaxiAt = t
        elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
            local p = Enum and Enum.PlayerInteractionType
            if p then
                if p.Merchant ~= nil and arg1 == p.Merchant then self.merchantOpen = true
                elseif p.MailInfo ~= nil and arg1 == p.MailInfo then self.mailOpen = true
                elseif p.Auctioneer ~= nil and arg1 == p.Auctioneer then self.ahOpen = true
                elseif p.Trainer ~= nil and arg1 == p.Trainer then self.trainerOpen = true
                elseif p.TaxiNode ~= nil and arg1 == p.TaxiNode then self.taxiOpen = true; self.lastTaxiAt = t
                end
            end
        elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
            local p = Enum and Enum.PlayerInteractionType
            if p then
                if p.Merchant ~= nil and arg1 == p.Merchant then self.merchantOpen = false
                elseif p.MailInfo ~= nil and arg1 == p.MailInfo then self.mailOpen = false; self.lastMailClosedAt = t
                elseif p.Auctioneer ~= nil and arg1 == p.Auctioneer then self.ahOpen = false; self.lastAhClosedAt = t
                elseif p.Trainer ~= nil and arg1 == p.Trainer then self.trainerOpen = false
                elseif p.TaxiNode ~= nil and arg1 == p.TaxiNode then self.taxiOpen = false; self.lastTaxiAt = t
                end
            end
        end
    end)

    self.eventFrame = frame

    if type(hooksecurefunc) == "function" then
        if type(RepairAllItems) == "function" then
            pcall(hooksecurefunc, "RepairAllItems", function()
                self.lastRepairAt = nowClock()
            end)
        end
        if type(TakeTaxiNode) == "function" then
            pcall(hooksecurefunc, "TakeTaxiNode", function()
                self.lastTaxiAt = nowClock()
            end)
        end
    end
end

function GoldFlow:ClassifySource(delta)
    local t = nowClock()

    if self.tradeOpen or (t - self.lastTradeClosedAt) <= 2.5 then
        return "Trade"
    end
    if self.ahOpen or (t - self.lastAhClosedAt) <= 1.5 then
        return "AH"
    end
    if self.mailOpen or (t - self.lastMailClosedAt) <= 1.5 then
        return "Mail"
    end
    if delta < 0 and (t - self.lastRepairAt) <= 2.0 then
        return "Repair"
    end
    if self.merchantOpen then
        return "Vendor"
    end
    if self.trainerOpen or self.taxiOpen or (t - self.lastTaxiAt) <= 2.0 then
        return "Services"
    end
    if delta > 0 and (t - self.lastQuestAt) <= 3.0 then
        return "Quest"
    end
    if delta > 0 and (self.lootOpen or (t - self.lastLootMoneyAt) <= 2.5) then
        return "Loot"
    end
    return "Other"
end

function GoldFlow:OnMoneyDelta(deltaCopper)
    if not ns.IsReadableNumber(deltaCopper) or deltaCopper == 0 then
        return
    end
    local source = self:ClassifySource(deltaCopper)
    ns.Database:RecordGoldFlow(source, deltaCopper)
end
