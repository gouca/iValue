local _, ns = ...

local UI = {}
ns.UI = UI

-- Visual defaults (BG_ALPHA is configurable live via /iv alpha <0.0-1.0>)
local BG_ALPHA = 0.25          -- 25% opaque dark background (75% transparent)
local HEADER_ALPHA_BOOST = 0.15
local BORDER_ALPHA = 0.30
local ROW_HEIGHT = 24
local MIN_WIDTH, MIN_HEIGHT = 640, 290
local MAX_WIDTH, MAX_HEIGHT = 1280, 760

local FONT_PATH = "Fonts\\FRIZQT__.TTF"

-- Clean 6-column additive character table: Gold + Inventory + Bank + Mail = Total
local CHAR_COLUMNS = {
    { key = "name",      label = "Character", weight = 0.28, justify = "LEFT"  },
    { key = "gold",      label = "Gold",      weight = 0.14, justify = "RIGHT" },
    { key = "inventory", label = "Inventory", weight = 0.14, justify = "RIGHT" },
    { key = "bank",      label = "Bank",      weight = 0.14, justify = "RIGHT" },
    { key = "mail",      label = "Mail",      weight = 0.14, justify = "RIGHT" },
    { key = "total",     label = "Total",     weight = 0.16, justify = "RIGHT" },
}

-- Account-wide search results columns (same 6-column count for clean alignment)
local SEARCH_COLUMNS = {
    { key = "item",      label = "Item",      weight = 0.36, justify = "LEFT"  },
    { key = "character", label = "Character", weight = 0.20, justify = "LEFT"  },
    { key = "location",  label = "Loc",       weight = 0.08, justify = "CENTER"},
    { key = "qty",       label = "Qty",       weight = 0.08, justify = "RIGHT" },
    { key = "unit",      label = "Unit",      weight = 0.13, justify = "RIGHT" },
    { key = "total",     label = "Total",     weight = 0.15, justify = "RIGHT" },
}

local MAX_COLUMNS = math.max(#CHAR_COLUMNS, #SEARCH_COLUMNS)

local function registerEscapeFrame(frameName)
    for _, existing in ipairs(UISpecialFrames) do
        if existing == frameName then
            return
        end
    end
    table.insert(UISpecialFrames, frameName)
end

local function addBorder(frame, r, g, b, a)
    local top = frame:CreateTexture(nil, "BORDER")
    top:SetColorTexture(r, g, b, a)
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(1)

    local bottom = frame:CreateTexture(nil, "BORDER")
    bottom:SetColorTexture(r, g, b, a)
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(1)

    local left = frame:CreateTexture(nil, "BORDER")
    left:SetColorTexture(r, g, b, a)
    left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -1)
    left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 1)
    left:SetWidth(1)

    local right = frame:CreateTexture(nil, "BORDER")
    right:SetColorTexture(r, g, b, a)
    right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -1)
    right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 1)
    right:SetWidth(1)
end

local function createText(parent, size, r, g, b, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(FONT_PATH, size, "")
    fs:SetShadowOffset(1, -1)
    fs:SetShadowColor(0, 0, 0, 0.9)
    fs:SetTextColor(r or 0.92, g or 0.94, b or 0.98, 1)
    fs:SetJustifyH(justify or "LEFT")
    fs:SetWordWrap(false)
    return fs
end

local function createStyledButton(parent, label, width, height, style, onClick)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width, height)

    local normalBg = style.bg or { 0.18, 0.24, 0.34, 0.55 }
    local hoverBg  = style.hover or { 0.26, 0.36, 0.50, 0.78 }
    local borderC  = style.border or { 0.70, 0.78, 0.90, 0.35 }
    local textC    = style.text or { 0.92, 0.95, 1.0, 1.0 }
    local fontSize = style.fontSize or 10

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(btn)
    bg:SetColorTexture(normalBg[1], normalBg[2], normalBg[3], normalBg[4])
    addBorder(btn, borderC[1], borderC[2], borderC[3], borderC[4])

    local txt = createText(btn, fontSize, textC[1], textC[2], textC[3], "CENTER")
    txt:SetAllPoints(btn)
    txt:SetText(label)
    if style.noShadow then
        txt:SetShadowOffset(0, 0)
    end

    btn.bg = bg
    btn.labelText = txt

    btn:SetScript("OnEnter", function()
        bg:SetColorTexture(hoverBg[1], hoverBg[2], hoverBg[3], hoverBg[4])
    end)
    btn:SetScript("OnLeave", function()
        bg:SetColorTexture(normalBg[1], normalBg[2], normalBg[3], normalBg[4])
    end)
    btn:SetScript("OnClick", onClick)
    return btn
end

local function createFlatButton(parent, label, width, height, onClick)
    return createStyledButton(parent, label, width, height, {}, onClick)
end

local function highlightSubstring(text, query)
    if not ns.IsReadableString(text) then
        return "?"
    end
    if not ns.IsReadableString(query) then
        return text
    end

    local lowerText = string.lower(text)
    local lowerQuery = string.lower(query)
    local out = {}
    local pos = 1

    while true do
        local s, e = string.find(lowerText, lowerQuery, pos, true)
        if not s then
            table.insert(out, string.sub(text, pos))
            break
        end
        if s > pos then
            table.insert(out, string.sub(text, pos, s - 1))
        end
        table.insert(out, "|cffffe066" .. string.sub(text, s, e) .. "|r")
        pos = e + 1
    end

    return table.concat(out)
end

-------------------------------------------------------------------------------
-- Main Window Initialization
-------------------------------------------------------------------------------

function UI:Init()
    if self.frame then
        return
    end

    self.searchQuery = ""
    self.activeColumns = CHAR_COLUMNS

    local frame = CreateFrame("Frame", "iValueMainFrame", UIParent)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:SetResizable(true)
    frame:EnableMouse(true)
    frame:Hide()

    if frame.SetResizeBounds then
        frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    elseif frame.SetMinResize then
        frame:SetMinResize(MIN_WIDTH, MIN_HEIGHT)
        frame:SetMaxResize(MAX_WIDTH, MAX_HEIGHT)
    end

    registerEscapeFrame("iValueMainFrame")

    local bg = frame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(frame)
    self.bgTexture = bg
    addBorder(frame, 0.80, 0.86, 0.95, BORDER_ALPHA)

    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(f)
        f:StartMoving()
    end)
    frame:SetScript("OnDragStop", function(f)
        f:StopMovingOrSizing()
        ns.Database:SaveWindowLayout(f)
    end)

    -- Header bar
    local header = CreateFrame("Frame", nil, frame)
    header:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
    header:SetHeight(32)
    self.header = header

    local headerBg = header:CreateTexture(nil, "BACKGROUND")
    headerBg:SetAllPoints(header)
    self.headerBgTexture = headerBg

    local title = createText(header, 13, 0.45, 0.82, 1.0, "LEFT")
    title:SetPoint("LEFT", header, "LEFT", 12, 0)
    title:SetText("|cff66ccffiValue|r |cffeef4ffInventory Value|r")

    -- Close button
    local closeBtn = CreateFrame("Button", nil, header)
    closeBtn:SetSize(24, 24)
    closeBtn:SetPoint("RIGHT", header, "RIGHT", -6, 0)
    local closeText = createText(closeBtn, 14, 0.80, 0.84, 0.90, "CENTER")
    closeText:SetAllPoints(closeBtn)
    closeText:SetText("x")
    closeBtn:SetScript("OnEnter", function()
        closeText:SetTextColor(1, 0.45, 0.45, 1)
    end)
    closeBtn:SetScript("OnLeave", function()
        closeText:SetTextColor(0.80, 0.84, 0.90, 1)
    end)
    closeBtn:SetScript("OnClick", function()
        frame:Hide()
    end)

    -- Top-right button order (left -> right): Quick Gains (yellow) | Rescan | Trade Log | Export (green)
    local exportBtn = createStyledButton(header, "Export", 54, 20, {
        bg = { 0.14, 0.56, 0.28, 0.90 },
        hover = { 0.20, 0.68, 0.36, 1.0 },
        border = { 0.48, 0.92, 0.62, 0.85 },
        text = { 0.96, 1.0, 0.97, 1.0 },
    }, function()
        self:ShowExportDialog()
    end)
    exportBtn:SetPoint("RIGHT", closeBtn, "LEFT", -8, 0)

    local tradeLogBtn = createFlatButton(header, "Trade Log", 64, 20, function()
        local report = ns.Transactions:BuildTransactionReport()
        self:ShowCopyDialog("iValue Trade Log (v" .. ns.VERSION .. ")", report)
    end)
    tradeLogBtn:SetPoint("RIGHT", exportBtn, "LEFT", -5, 0)

    local rescanBtn = createFlatButton(header, "Rescan", 54, 20, function()
        ns.Scanner:ManualRescan(function(summary)
            ns.Print(summary)
        end)
    end)
    rescanBtn:SetPoint("RIGHT", tradeLogBtn, "LEFT", -5, 0)

    local quickGainsBtn = createStyledButton(header, "Quick Gains", 76, 20, {
        bg = { 0.92, 0.74, 0.14, 0.92 },
        hover = { 1.0, 0.84, 0.24, 1.0 },
        border = { 1.0, 0.92, 0.55, 0.95 },
        text = { 0.08, 0.06, 0.02, 1.0 },
        noShadow = true,
    }, function()
        local report = ns.Export:BuildQuickGainsReport()
        self:ShowCopyDialog("iValue Quick Gains — Sell for Quick Gold", report)
    end)
    quickGainsBtn:SetPoint("RIGHT", rescanBtn, "LEFT", -5, 0)

    -- Prominent Red Freshness Warning Banner (shown only when AH scan > 24h old)
    local warningBanner = CreateFrame("Frame", nil, frame)
    warningBanner:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 10, -6)
    warningBanner:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", -10, -6)
    warningBanner:SetHeight(24)
    warningBanner:Hide()

    local warnBg = warningBanner:CreateTexture(nil, "BACKGROUND")
    warnBg:SetAllPoints(warningBanner)
    warnBg:SetColorTexture(0.62, 0.07, 0.07, 0.88)
    addBorder(warningBanner, 1.0, 0.28, 0.28, 0.95)

    local warnText = createText(warningBanner, 11, 1.0, 0.94, 0.90, "LEFT")
    warnText:SetPoint("LEFT", warningBanner, "LEFT", 10, 0)
    warnText:SetPoint("RIGHT", warningBanner, "RIGHT", -10, 0)
    warningBanner.text = warnText
    self.warningBanner = warningBanner

    -- Clean Top Search Bar (anchored below header or warning banner)
    local searchBar = CreateFrame("Frame", nil, frame)
    searchBar:SetHeight(24)
    self.searchBar = searchBar

    local searchContainer = CreateFrame("Frame", nil, searchBar)
    searchContainer:SetPoint("TOPLEFT", searchBar, "TOPLEFT", 0, 0)
    searchContainer:SetPoint("BOTTOMLEFT", searchBar, "BOTTOMLEFT", 0, 0)
    searchContainer:SetWidth(280)

    local searchBg = searchContainer:CreateTexture(nil, "BACKGROUND")
    searchBg:SetAllPoints(searchContainer)
    searchBg:SetColorTexture(0.02, 0.03, 0.06, 0.55)
    addBorder(searchContainer, 0.65, 0.76, 0.90, 0.32)

    local clearSearchBtn = CreateFrame("Button", nil, searchContainer)
    clearSearchBtn:SetSize(20, 20)
    clearSearchBtn:SetPoint("RIGHT", searchContainer, "RIGHT", -2, 0)
    clearSearchBtn:Hide()
    local clearTxt = createText(clearSearchBtn, 11, 0.82, 0.86, 0.92, "CENTER")
    clearTxt:SetAllPoints(clearSearchBtn)
    clearTxt:SetText("x")
    clearSearchBtn:SetScript("OnEnter", function() clearTxt:SetTextColor(1, 0.45, 0.45, 1) end)
    clearSearchBtn:SetScript("OnLeave", function() clearTxt:SetTextColor(0.82, 0.86, 0.92, 1) end)

    local searchBox = CreateFrame("EditBox", nil, searchContainer)
    searchBox:SetAutoFocus(false)
    searchBox:SetFont(FONT_PATH, 11, "")
    searchBox:SetTextColor(0.95, 0.97, 1.0, 1)
    searchBox:SetPoint("LEFT", searchContainer, "LEFT", 8, 0)
    searchBox:SetPoint("RIGHT", clearSearchBtn, "LEFT", -2, 0)
    searchBox:SetHeight(20)

    local placeholder = createText(searchContainer, 10, 0.58, 0.64, 0.74, "LEFT")
    placeholder:SetPoint("LEFT", searchBox, "LEFT", 0, 0)
    placeholder:SetText("Search items across bags, bank & mail...")

    local searchHintText = createText(searchBar, 10, 0.76, 0.82, 0.92, "RIGHT")
    searchHintText:SetPoint("LEFT", searchContainer, "RIGHT", 10, 0)
    searchHintText:SetPoint("RIGHT", searchBar, "RIGHT", -2, 0)
    self.searchHintText = searchHintText

    clearSearchBtn:SetScript("OnClick", function()
        searchBox:SetText("")
        searchBox:ClearFocus()
    end)

    searchBox:SetScript("OnTextChanged", function(eb)
        local raw = eb:GetText() or ""
        local trimmed = raw:gsub("^%s*(.-)%s*$", "%1")
        if raw == "" then
            placeholder:Show()
            clearSearchBtn:Hide()
        else
            placeholder:Hide()
            clearSearchBtn:Show()
        end
        if trimmed ~= self.searchQuery then
            self.searchQuery = trimmed
            self:Refresh()
        end
    end)

    searchBox:SetScript("OnEscapePressed", function(eb)
        if (eb:GetText() or "") ~= "" then
            eb:SetText("")
        end
        eb:ClearFocus()
    end)

    searchBox:SetScript("OnEnterPressed", function(eb)
        eb:ClearFocus()
    end)

    self.searchBox = searchBox

    -- Column header row
    local colHeader = CreateFrame("Frame", nil, frame)
    colHeader:SetPoint("TOPLEFT", searchBar, "BOTTOMLEFT", 0, -6)
    colHeader:SetPoint("TOPRIGHT", searchBar, "BOTTOMRIGHT", 0, -6)
    colHeader:SetHeight(20)
    self.colHeader = colHeader

    local colSep = colHeader:CreateTexture(nil, "ARTWORK")
    colSep:SetColorTexture(0.80, 0.86, 0.95, 0.28)
    colSep:SetPoint("BOTTOMLEFT", colHeader, "BOTTOMLEFT", 0, 0)
    colSep:SetPoint("BOTTOMRIGHT", colHeader, "BOTTOMRIGHT", 0, 0)
    colSep:SetHeight(1)

    self.headerLabels = {}
    for i = 1, MAX_COLUMNS do
        local label = createText(colHeader, 11, 0.72, 0.80, 0.92, "LEFT")
        self.headerLabels[i] = label
    end

    -- Pinned Combined Sum Row (aligned directly over the columns)
    local totalRow = CreateFrame("Frame", nil, frame)
    totalRow:SetPoint("TOPLEFT", colHeader, "BOTTOMLEFT", 0, -2)
    totalRow:SetPoint("TOPRIGHT", colHeader, "BOTTOMRIGHT", 0, -2)
    totalRow:SetHeight(26)
    self.totalRow = totalRow

    local totalBg = totalRow:CreateTexture(nil, "BACKGROUND")
    totalBg:SetAllPoints(totalRow)
    totalBg:SetColorTexture(0.22, 0.36, 0.56, 0.24)

    local totalSep = totalRow:CreateTexture(nil, "ARTWORK")
    totalSep:SetColorTexture(0.55, 0.75, 0.98, 0.38)
    totalSep:SetPoint("BOTTOMLEFT", totalRow, "BOTTOMLEFT", 0, 0)
    totalSep:SetPoint("BOTTOMRIGHT", totalRow, "BOTTOMRIGHT", 0, 0)
    totalSep:SetHeight(1)

    totalRow.cells = {}
    for i = 1, MAX_COLUMNS do
        totalRow.cells[i] = createText(totalRow, 12, 0.98, 0.98, 1.0, "LEFT")
    end

    -- Footer bar: "2026 gouca" first, then version number, then Reset Data on right
    local footer = CreateFrame("Frame", nil, frame)
    footer:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 10, 6)
    footer:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -22, 6)
    footer:SetHeight(20)

    self.footerLeft = createText(footer, 10, 0.65, 0.70, 0.78, "LEFT")
    self.footerLeft:SetPoint("LEFT", footer, "LEFT", 2, 0)
    self.footerLeft:SetText("(c) 2026 gouca  |  v" .. ns.VERSION .. "  |  Click any character row to inspect bags, bank & mail")

    local resetDataBtn = createStyledButton(footer, "Reset Data", 72, 18, {
        bg = { 0.42, 0.12, 0.14, 0.62 },
        hover = { 0.62, 0.16, 0.18, 0.88 },
        border = { 0.92, 0.42, 0.42, 0.50 },
        text = { 1.0, 0.88, 0.88, 1.0 },
        fontSize = 9,
    }, function()
        self:ShowResetConfirmDialog()
    end)
    resetDataBtn:SetPoint("RIGHT", footer, "RIGHT", -2, 0)

    -- Scrollable table list (anchored below pinned combined sum row)
    local scrollFrame = CreateFrame("ScrollFrame", nil, frame)
    scrollFrame:SetPoint("TOPLEFT", totalRow, "BOTTOMLEFT", 0, -2)
    scrollFrame:SetPoint("BOTTOMRIGHT", footer, "TOPRIGHT", 12, 6)
    scrollFrame:EnableMouseWheel(true)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(1, 1)
    scrollFrame:SetScrollChild(content)

    scrollFrame:SetScript("OnMouseWheel", function(sf, delta)
        local current = sf:GetVerticalScroll()
        local maxScroll = math.max(0, content:GetHeight() - sf:GetHeight())
        local nextScroll = current - (delta * ROW_HEIGHT * 2)
        if nextScroll < 0 then
            nextScroll = 0
        elseif nextScroll > maxScroll then
            nextScroll = maxScroll
        end
        sf:SetVerticalScroll(nextScroll)
    end)

    self.frame = frame
    self.scrollFrame = scrollFrame
    self.content = content
    self.rows = {}

    -- Resize grip
    local resizeGrip = CreateFrame("Button", nil, frame)
    resizeGrip:SetSize(16, 16)
    resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    resizeGrip:EnableMouse(true)

    local gripTex = resizeGrip:CreateTexture(nil, "OVERLAY")
    gripTex:SetAllPoints(resizeGrip)
    gripTex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    gripTex:SetAlpha(0.75)

    resizeGrip:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            frame:StartSizing("BOTTOMRIGHT")
        end
    end)
    resizeGrip:SetScript("OnMouseUp", function()
        frame:StopMovingOrSizing()
        ns.Database:SaveWindowLayout(frame)
        self:LayoutColumns()
    end)

    frame:SetScript("OnSizeChanged", function()
        self:LayoutColumns()
    end)

    self:ApplySavedLayout()
    self:ApplyAppearance()
    self:UpdateFreshnessBanner()
    self:LayoutColumns()
    self:InitMinimapButton()
end

-------------------------------------------------------------------------------
-- Native Draggable Minimap Button
-------------------------------------------------------------------------------

function UI:InitMinimapButton()
    if self.minimapButton or not Minimap then
        return
    end

    local btn = CreateFrame("Button", "iValueMinimapButton", Minimap)
    btn:SetSize(28, 28)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel((Minimap:GetFrameLevel() or 1) + 8)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(btn)
    bg:SetColorTexture(0.06, 0.08, 0.13, 0.90)
    btn.bg = bg
    addBorder(btn, 0.45, 0.78, 1.0, 0.80)

    local label = createText(btn, 12, 1, 1, 1, "CENTER")
    label:SetAllPoints(btn)
    label:SetText("|cff66ccffi|r|cffffd700V|r")

    btn:SetScript("OnEnter", function(b)
        b.bg:SetColorTexture(0.14, 0.22, 0.34, 0.95)
        if GameTooltip then
            local summary = ns.Database:GetAccountSummary()
            local freshness = ns.Pricing:GetScanFreshness()
            GameTooltip:SetOwner(b, "ANCHOR_LEFT")
            GameTooltip:ClearLines()
            GameTooltip:AddLine("|cff66ccffiValue|r Inventory Value")
            GameTooltip:AddDoubleLine("Account Total:", ns.FormatGold(summary.totalWealth), 0.85, 0.85, 0.85, 1, 1, 1)
            if freshness.isStale24h then
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("|cffff4444" .. (freshness.message or "Auctionator scan >24h old!") .. "|r", 1, 0.3, 0.3, true)
            end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("|cff99bbddLeft-click:|r Toggle window", 0.8, 0.85, 0.92)
            GameTooltip:AddLine("|cff99bbddRight-click:|r Manual rescan", 0.8, 0.85, 0.92)
            GameTooltip:AddLine("|cff99bbddDrag:|r Move around minimap", 0.8, 0.85, 0.92)
            GameTooltip:Show()
        end
    end)

    btn:SetScript("OnLeave", function(b)
        b.bg:SetColorTexture(0.06, 0.08, 0.13, 0.90)
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    btn:SetScript("OnClick", function(_, mouseButton)
        if mouseButton == "RightButton" then
            ns.Scanner:ManualRescan(function(summary)
                ns.Print(summary)
            end)
        else
            self:Toggle()
        end
    end)

    local atan2 = math.atan2 or math.atan
    btn:SetScript("OnDragStart", function(b)
        b:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            if mx and my and cx and cy and scale and scale > 0 then
                local angle = math.deg(atan2((cy / scale) - my, (cx / scale) - mx))
                ns.Database:SetMinimapAngle(angle)
                self:UpdateMinimapButtonPosition()
            end
        end)
    end)

    btn:SetScript("OnDragStop", function(b)
        b:SetScript("OnUpdate", nil)
    end)

    self.minimapButton = btn
    self:UpdateMinimapButtonPosition()
    self:ApplyMinimapVisibility()
end

function UI:UpdateMinimapButtonPosition()
    if not self.minimapButton or not Minimap then
        return
    end
    local angleDeg = ns.Database:GetMinimapAngle()
    local rad = math.rad(angleDeg)
    local w = Minimap:GetWidth()
    local radius = (w and w > 40) and ((w / 2) + 8) or 80

    self.minimapButton:ClearAllPoints()
    self.minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * radius, math.sin(rad) * radius)
end

function UI:ApplyMinimapVisibility()
    if not self.minimapButton then
        return
    end
    if ns.Database:IsMinimapButtonShown() then
        self.minimapButton:Show()
    else
        self.minimapButton:Hide()
    end
end

-------------------------------------------------------------------------------
-- Appearance, Layout & Freshness Banner
-------------------------------------------------------------------------------

function UI:UpdateFreshnessBanner()
    if not self.warningBanner or not self.searchBar or not self.header then
        return
    end

    local freshness = ns.Pricing:GetScanFreshness()
    self.searchBar:ClearAllPoints()

    if freshness.isStale24h and freshness.message then
        self.warningBanner.text:SetText(freshness.message)
        self.warningBanner:Show()
        self.searchBar:SetPoint("TOPLEFT", self.warningBanner, "BOTTOMLEFT", 0, -6)
        self.searchBar:SetPoint("TOPRIGHT", self.warningBanner, "BOTTOMRIGHT", 0, -6)
    else
        self.warningBanner:Hide()
        self.searchBar:SetPoint("TOPLEFT", self.header, "BOTTOMLEFT", 10, -8)
        self.searchBar:SetPoint("TOPRIGHT", self.header, "BOTTOMRIGHT", -10, -8)
    end
end

function UI:ApplyAppearance()
    local alpha = ns.Database and ns.Database:GetBackgroundAlpha() or BG_ALPHA
    if self.bgTexture then
        self.bgTexture:SetColorTexture(0.04, 0.05, 0.08, alpha)
    end
    if self.headerBgTexture then
        local headerAlpha = math.min(1.0, alpha + HEADER_ALPHA_BOOST)
        self.headerBgTexture:SetColorTexture(0.03, 0.04, 0.07, headerAlpha)
    end
end

function UI:ApplySavedLayout()
    if not self.frame then
        return
    end
    local layout = ns.Database:GetUILayout()
    self.frame:ClearAllPoints()
    self.frame:SetPoint(
        layout.point or "CENTER",
        UIParent,
        layout.relativePoint or "CENTER",
        layout.x or 0,
        layout.y or 0
    )
    local w = math.max(MIN_WIDTH, layout.width or 720)
    local h = math.max(MIN_HEIGHT, layout.height or 380)
    self.frame:SetSize(w, h)
end

function UI:InspectCharacter(charRecord)
    local target = charRecord or ns.Database:GetCurrentCharacterRecord()
    local report = ns.Scanner:BuildInspectionReport(target)
    local charTitle = target and (target.name .. " (" .. (target.realm or "Forever") .. ")") or "Current Character"
    self:ShowCopyDialog("iValue Breakdown: " .. charTitle, report)
end

-------------------------------------------------------------------------------
-- Row Pooling, Tooltips & Click Handling
-------------------------------------------------------------------------------

local function showCharacterTooltip(row)
    local char = row.charRecord
    if not char or not GameTooltip then
        return
    end

    local w = ns.Database:GetCharacterWealth(char)

    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:ClearLines()

    local colorHex = ns.GetClassColorHex(char.classFile)
    GameTooltip:AddLine("|c" .. colorHex .. (char.name or "?") .. "|r  |cffaaaaaa(" .. (char.realm or "Forever") .. ")|r")
    GameTooltip:AddDoubleLine("Class / Faction:", (char.className or "?") .. " / " .. (char.faction or "?"), 0.75, 0.80, 0.88, 0.95, 0.95, 0.95)
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Raw Gold:", ns.FormatGold(w.gold), 0.85, 0.85, 0.85, 1, 1, 1)
    GameTooltip:AddDoubleLine("Carried Inventory:", ns.FormatGold(w.inventoryValue), 0.85, 0.85, 0.85, 1, 1, 1)
    GameTooltip:AddDoubleLine("Bank (Last Known):", w.hasBankData and ns.FormatGold(w.bankValue) or "|cff888888Not scanned|r", 0.85, 0.85, 0.85, 1, 1, 1)

    if w.hasMailData then
        local mailDetail = ns.FormatGold(w.mailValue)
        if w.mailGold > 0 and w.mailItemsValue > 0 then
            mailDetail = mailDetail .. string.format(" |cff99aabb(%s + %s)|r", ns.FormatGoldCompact(w.mailGold, false), ns.FormatGoldCompact(w.mailItemsValue, false))
        end
        if w.mailIsPartial and char.mail then
            mailDetail = mailDetail .. string.format(" |cffffaa44[%d/%d]|r", char.mail.numMails or 0, char.mail.totalMails or 0)
        end
        GameTooltip:AddDoubleLine("Mailbox (Last Known):", mailDetail, 0.85, 0.85, 0.85, 1, 1, 1)
    else
        GameTooltip:AddDoubleLine("Mailbox (Last Known):", "|cff888888Not scanned|r", 0.85, 0.85, 0.85, 1, 1, 1)
    end

    GameTooltip:AddDoubleLine("Total Est. Wealth:", ns.FormatGold(w.totalWealth), 0.45, 0.82, 1.0, 1, 1, 1)

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Items by Category (Inv + Bank + Mail):", 0.68, 0.78, 0.92)
    GameTooltip:AddDoubleLine("  Equipment:", ns.FormatGold(w.equipment), 0.75, 0.80, 0.88, 0.95, 0.95, 0.95)
    GameTooltip:AddDoubleLine("  Materials:", ns.FormatGold(w.materials), 0.75, 0.80, 0.88, 0.95, 0.95, 0.95)
    GameTooltip:AddDoubleLine("  Consumables:", ns.FormatGold(w.consumables), 0.75, 0.80, 0.88, 0.95, 0.95, 0.95)
    GameTooltip:AddDoubleLine("  Other:", ns.FormatGold(w.other), 0.75, 0.80, 0.88, 0.95, 0.95, 0.95)

    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Last Inv / Bank / Mail:", string.format(
        "%s  |  %s  |  %s",
        ns.FormatTimestamp(char.lastInventoryScan),
        ns.FormatTimestamp(char.lastBankScan),
        ns.FormatTimestamp(char.lastMailScan)
    ), 0.70, 0.76, 0.84, 0.90, 0.92, 0.95)

    if w.missingPriceUnique > 0 or w.stalePriceUnique > 0 then
        GameTooltip:AddDoubleLine("Missing / Stale Prices:", string.format(
            "|cffffaa44%d missing|r / |cffe6d267%d stale|r",
            w.missingPriceUnique, w.stalePriceUnique
        ), 0.75, 0.80, 0.88, 1, 0.92, 0.75)
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cff66ccffClick row to open latest Inv, Bank & Mail breakdown|r")

    GameTooltip:Show()
end

local function showSearchMatchTooltip(row)
    local m = row.searchMatch
    if not m or not GameTooltip then
        return
    end

    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:ClearLines()

    GameTooltip:AddLine(m.name or "?", 1, 0.96, 0.82)
    GameTooltip:AddDoubleLine("Item ID:", tostring(m.itemID or "?"), 0.70, 0.76, 0.84, 0.95, 0.95, 0.95)
    GameTooltip:AddDoubleLine("Category:", ns.Inventory.CATEGORY_LABELS[m.category] or m.category or "?", 0.70, 0.76, 0.84, 0.95, 0.95, 0.95)
    GameTooltip:AddLine(" ")
    local colorHex = ns.GetClassColorHex(m.charClassFile)
    GameTooltip:AddDoubleLine("Held By:", "|c" .. colorHex .. m.charName .. "|r (" .. m.location .. ")", 0.75, 0.80, 0.88, 1, 1, 1)
    GameTooltip:AddDoubleLine("Quantity:", tostring(m.quantity or 0), 0.75, 0.80, 0.88, 1, 1, 1)
    GameTooltip:AddDoubleLine("Unit Price:", m.unitPrice and ns.FormatGold(m.unitPrice) or "|cffffaa44Missing|r", 0.75, 0.80, 0.88, 1, 1, 1)
    GameTooltip:AddDoubleLine("Total Value:", m.totalValue and ns.FormatGold(m.totalValue) or "|cffffaa44Missing|r", 0.45, 0.82, 1.0, 1, 1, 1)
    if ns.IsReadableNumber(m.priceAgeDays) then
        GameTooltip:AddDoubleLine("Price Age:", string.format("%d day(s) [%s]", m.priceAgeDays, m.priceStatus or "?"), 0.70, 0.76, 0.84, 0.92, 0.92, 0.92)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cff66ccffClick row to inspect " .. m.charName .. "'s inventory|r")

    GameTooltip:Show()
end

function UI:GetOrCreateRow(index)
    if self.rows[index] then
        return self.rows[index]
    end

    local row = CreateFrame("Frame", nil, self.content)
    row:SetHeight(ROW_HEIGHT)
    row:EnableMouse(true)

    local rowBg = row:CreateTexture(nil, "BACKGROUND")
    rowBg:SetAllPoints(row)
    row.baseAlpha = (index % 2 == 0) and 0.05 or 0.08
    row.isEven = (index % 2 == 0)
    if row.isEven then
        rowBg:SetColorTexture(1, 1, 1, row.baseAlpha)
    else
        rowBg:SetColorTexture(0, 0, 0, row.baseAlpha)
    end
    row.bg = rowBg

    row:SetScript("OnEnter", function(r)
        r.bg:SetColorTexture(0.35, 0.55, 0.85, 0.22)
        if r.searchMatch then
            showSearchMatchTooltip(r)
        elseif r.charRecord then
            showCharacterTooltip(r)
        end
    end)
    row:SetScript("OnLeave", function(r)
        if r.isEven then
            r.bg:SetColorTexture(1, 1, 1, r.baseAlpha)
        else
            r.bg:SetColorTexture(0, 0, 0, r.baseAlpha)
        end
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    row:SetScript("OnMouseUp", function(r, button)
        if button == "LeftButton" and r:IsMouseOver() then
            local target = (r.searchMatch and r.searchMatch.charRecord) or r.charRecord
            if target then
                self:InspectCharacter(target)
            end
        end
    end)

    row.cells = {}
    for i = 1, MAX_COLUMNS do
        row.cells[i] = createText(row, 11, 0.92, 0.94, 0.98, "LEFT")
    end

    self.rows[index] = row
    return row
end

function UI:LayoutColumns()
    if not self.colHeader or not self.scrollFrame then
        return
    end

    local totalWidth = self.colHeader:GetWidth()
    if not totalWidth or totalWidth <= 0 then
        return
    end

    local cols = self.activeColumns or CHAR_COLUMNS
    local pad = 6
    local usableWidth = math.max(100, totalWidth - (pad * 2))
    local xOffset = pad

    local colPositions = {}
    for i = 1, MAX_COLUMNS do
        local col = cols[i]
        local headerLabel = self.headerLabels[i]
        if col then
            local colWidth = math.floor(usableWidth * col.weight)
            colPositions[i] = { x = xOffset, width = math.max(20, colWidth - 6), justify = col.justify }

            headerLabel:ClearAllPoints()
            headerLabel:SetPoint("LEFT", self.colHeader, "LEFT", xOffset, 2)
            headerLabel:SetWidth(math.max(20, colWidth - 6))
            headerLabel:SetJustifyH(col.justify or "LEFT")
            headerLabel:SetText(col.label)
            headerLabel:Show()

            xOffset = xOffset + colWidth
        else
            headerLabel:Hide()
        end
    end

    -- Align pinned Combined Sum Row identically to the column headers
    if self.totalRow then
        for i = 1, MAX_COLUMNS do
            local cell = self.totalRow.cells[i]
            local pos = colPositions[i]
            if pos then
                cell:ClearAllPoints()
                cell:SetPoint("LEFT", self.totalRow, "LEFT", pos.x, 0)
                cell:SetWidth(pos.width)
                cell:SetJustifyH(pos.justify or "LEFT")
                cell:Show()
            else
                cell:Hide()
            end
        end
    end

    self.content:SetWidth(totalWidth)

    for index, row in ipairs(self.rows) do
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", self.content, "TOPLEFT", 0, -((index - 1) * ROW_HEIGHT))
        row:SetWidth(totalWidth)

        for i = 1, MAX_COLUMNS do
            local cell = row.cells[i]
            local pos = colPositions[i]
            if pos then
                cell:ClearAllPoints()
                cell:SetPoint("LEFT", row, "LEFT", pos.x, 0)
                cell:SetWidth(pos.width)
                cell:SetJustifyH(pos.justify or "LEFT")
                cell:Show()
            else
                cell:Hide()
            end
        end
    end
end

function UI:Refresh()
    if not self.frame then
        return
    end

    ns.Database:EnsureCurrentCharacter("login")
    self:UpdateFreshnessBanner()

    local query = self.searchQuery or ""
    if query ~= "" then
        self:RenderSearchResults(query)
    else
        self:RenderCharacterTable()
    end
end

function UI:RenderCharacterTable()
    self.activeColumns = CHAR_COLUMNS
    self.searchHintText:SetText("")

    local summary = ns.Database:GetAccountSummary()

    -- Top pinned sum row aligned directly over Gold / Inventory / Bank / Mail / Total
    self.totalRow.cells[1]:SetText("|cff66ccffAccount Total|r")
    self.totalRow.cells[2]:SetText(ns.FormatGoldCompact(summary.totalGold, false))
    self.totalRow.cells[3]:SetText(ns.FormatGoldCompact(summary.totalInventoryValue, false))
    self.totalRow.cells[4]:SetText(ns.FormatGoldCompact(summary.totalBankValue, false))
    self.totalRow.cells[5]:SetText(ns.FormatGoldCompact(summary.totalMailValue, false))
    self.totalRow.cells[6]:SetText(ns.FormatGoldCompact(summary.totalWealth, false))

    local characters = ns.Database:GetSortedCharacters()
    local currentKey = ns.Database:GetCurrentCharacterKey()

    for i, char in ipairs(characters) do
        local row = self:GetOrCreateRow(i)
        row.charRecord = char
        row.searchMatch = nil
        row:Show()

        local colorHex = ns.GetClassColorHex(char.classFile)
        local marker = (char.key == currentKey) and " |cff66ccff*|r" or ""
        local w = ns.Database:GetCharacterWealth(char)

        local invText = char.lastInventoryScan
            and ns.FormatGoldCompact(w.inventoryValue, false)
            or "|cff777777--|r"
        local bankText = w.hasBankData
            and ns.FormatGoldCompact(w.bankValue, false)
            or "|cff777777--|r"
        local mailText = "|cff777777--|r"
        if w.hasMailData then
            mailText = ns.FormatGoldCompact(w.mailValue, false)
            if w.mailIsPartial then
                mailText = mailText .. "|cffffaa44+|r"
            end
        end

        row.cells[1]:SetText("|c" .. colorHex .. (char.name or "?") .. "|r" .. marker)
        row.cells[2]:SetText(ns.FormatGoldCompact(w.gold, false))
        row.cells[3]:SetText(invText)
        row.cells[4]:SetText(bankText)
        row.cells[5]:SetText(mailText)
        row.cells[6]:SetText(ns.FormatGoldCompact(w.totalWealth, false))
    end

    for i = #characters + 1, #self.rows do
        self.rows[i].charRecord = nil
        self.rows[i].searchMatch = nil
        self.rows[i]:Hide()
    end

    self.content:SetHeight(math.max(1, #characters * ROW_HEIGHT))
    self:LayoutColumns()
end

function UI:RenderSearchResults(query)
    self.activeColumns = SEARCH_COLUMNS

    local res = ns.Scanner:SearchItems(query)
    local matches = res.matches

    if #matches == 0 then
        self.searchHintText:SetText("|cffffaa44No matching items found|r")
        self.totalRow.cells[1]:SetText("|cff8892a0Search Total|r")
        self.totalRow.cells[2]:SetText("")
        self.totalRow.cells[3]:SetText("")
        self.totalRow.cells[4]:SetText("0")
        self.totalRow.cells[5]:SetText("")
        self.totalRow.cells[6]:SetText(ns.FormatGoldCompact(0, true))

        local row = self:GetOrCreateRow(1)
        row.charRecord = nil
        row.searchMatch = nil
        row:Show()
        row.cells[1]:SetText("|cff8892a0No items matching \"" .. query .. "\"|r")
        for c = 2, #SEARCH_COLUMNS do
            row.cells[c]:SetText("")
        end
        for i = 2, #self.rows do
            self.rows[i].charRecord = nil
            self.rows[i].searchMatch = nil
            self.rows[i]:Hide()
        end
        self.content:SetHeight(ROW_HEIGHT)
        self.scrollFrame:SetVerticalScroll(0)
        self:LayoutColumns()
        return
    end

    self.searchHintText:SetText(string.format("|cffffe066%d match(es)|r across %d character(s)", #matches, res.characterCount))

    self.totalRow.cells[1]:SetText("|cff66ccffSearch Total|r")
    self.totalRow.cells[2]:SetText("")
    self.totalRow.cells[3]:SetText("")
    self.totalRow.cells[4]:SetText(tostring(res.totalQty))
    self.totalRow.cells[5]:SetText("")
    self.totalRow.cells[6]:SetText(ns.FormatGoldCompact(res.totalValue, false))

    for i, m in ipairs(matches) do
        local row = self:GetOrCreateRow(i)
        row.charRecord = m.charRecord
        row.searchMatch = m
        row:Show()

        local colorHex = ns.GetClassColorHex(m.charClassFile)
        local locColored
        if m.location == "Bank" then
            locColored = "|cff88bbffBank|r"
        elseif m.location == "Mail" then
            locColored = "|cffd8aaffMail|r"
        else
            locColored = "|cff99ddaaInv|r"
        end

        local unitText = m.unitPrice
            and ns.FormatGoldCompact(m.unitPrice, false)
            or "|cffffaa44?|r"
        local totalText = m.totalValue
            and ns.FormatGoldCompact(m.totalValue, false)
            or "|cffffaa44?|r"

        if m.priceStatus == "stale" then
            totalText = totalText .. " |cffe6d267~|r"
        end

        row.cells[1]:SetText(highlightSubstring(m.name, query))
        row.cells[2]:SetText("|c" .. colorHex .. m.charName .. "|r")
        row.cells[3]:SetText(locColored)
        row.cells[4]:SetText(tostring(m.quantity))
        row.cells[5]:SetText(unitText)
        row.cells[6]:SetText(totalText)
    end

    for i = #matches + 1, #self.rows do
        self.rows[i].charRecord = nil
        self.rows[i].searchMatch = nil
        self.rows[i]:Hide()
    end

    self.content:SetHeight(math.max(1, #matches * ROW_HEIGHT))
    self.scrollFrame:SetVerticalScroll(0)
    self:LayoutColumns()
end

function UI:RefreshIfShown()
    if self.frame and self.frame:IsShown() then
        self:Refresh()
    end
end

function UI:Toggle()
    if not self.frame then
        return
    end
    if self.frame:IsShown() then
        self.frame:Hide()
    else
        self:Refresh()
        self.frame:Show()
    end
end

-------------------------------------------------------------------------------
-- General Copyable Text Dialog (Breakdown / Trade Log / Quick Gains / Diagnostics)
-------------------------------------------------------------------------------

function UI:EnsureCopyDialog()
    if self.copyDialog then
        return self.copyDialog
    end

    local dialog = CreateFrame("Frame", "iValueCopyDialog", UIParent)
    dialog:SetSize(760, 460)
    dialog:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    dialog:SetFrameStrata("DIALOG")
    dialog:SetClampedToScreen(true)
    dialog:SetMovable(true)
    dialog:EnableMouse(true)
    dialog:Hide()

    registerEscapeFrame("iValueCopyDialog")

    local bg = dialog:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(dialog)
    bg:SetColorTexture(0.05, 0.06, 0.10, 0.90)
    addBorder(dialog, 0.70, 0.80, 0.95, 0.45)

    dialog:RegisterForDrag("LeftButton")
    dialog:SetScript("OnDragStart", function(f) f:StartMoving() end)
    dialog:SetScript("OnDragStop", function(f) f:StopMovingOrSizing() end)

    local title = createText(dialog, 13, 0.45, 0.82, 1.0, "LEFT")
    title:SetPoint("TOPLEFT", dialog, "TOPLEFT", 12, -10)
    dialog.titleText = title

    local hint = createText(dialog, 10, 0.72, 0.76, 0.84, "LEFT")
    hint:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    hint:SetText("Press Ctrl+C to copy all text, then Esc or Close.")

    local scroll = CreateFrame("ScrollFrame", nil, dialog)
    scroll:SetPoint("TOPLEFT", dialog, "TOPLEFT", 12, -46)
    scroll:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -12, 42)
    scroll:EnableMouseWheel(true)

    local boxBg = scroll:CreateTexture(nil, "BACKGROUND")
    boxBg:SetAllPoints(scroll)
    boxBg:SetColorTexture(0.02, 0.03, 0.05, 0.75)

    local editBox = CreateFrame("EditBox", nil, scroll)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    if editBox.SetMaxLetters then
        editBox:SetMaxLetters(0)
    end
    editBox:SetFont(FONT_PATH, 11, "")
    editBox:SetTextColor(0.92, 0.95, 1.0, 1)
    editBox:SetWidth(720)
    editBox:SetScript("OnEscapePressed", function()
        dialog:Hide()
    end)
    scroll:SetScrollChild(editBox)

    scroll:SetScript("OnMouseWheel", function(sf, delta)
        local current = sf:GetVerticalScroll()
        local maxScroll = math.max(0, sf:GetVerticalScrollRange())
        local nextScroll = current - (delta * 36)
        if nextScroll < 0 then
            nextScroll = 0
        elseif nextScroll > maxScroll then
            nextScroll = maxScroll
        end
        sf:SetVerticalScroll(nextScroll)
    end)

    local selectAllBtn = createFlatButton(dialog, "Select All", 90, 24, function()
        editBox:SetFocus()
        editBox:HighlightText()
    end)
    selectAllBtn:SetPoint("BOTTOMLEFT", dialog, "BOTTOMLEFT", 12, 10)

    local closeBtn = createFlatButton(dialog, "Close", 80, 24, function()
        dialog:Hide()
    end)
    closeBtn:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -12, 10)

    dialog.scroll = scroll
    dialog.editBox = editBox
    self.copyDialog = dialog
    return dialog
end

function UI:ShowCopyDialog(titleText, bodyText)
    local dialog = self:EnsureCopyDialog()
    dialog.titleText:SetText(titleText or "iValue Copy")
    dialog.editBox:SetText(bodyText or "")
    dialog.scroll:SetVerticalScroll(0)
    dialog:Show()
    dialog.editBox:SetFocus()
    dialog.editBox:HighlightText()
end

-------------------------------------------------------------------------------
-- Unified One-Click Google Sheets Export Dialog
-------------------------------------------------------------------------------

function UI:EnsureExportDialog()
    if self.exportDialog then
        return self.exportDialog
    end

    local dialog = CreateFrame("Frame", "iValueExportDialog", UIParent)
    dialog:SetSize(800, 480)
    dialog:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    dialog:SetFrameStrata("DIALOG")
    dialog:SetClampedToScreen(true)
    dialog:SetMovable(true)
    dialog:EnableMouse(true)
    dialog:Hide()

    registerEscapeFrame("iValueExportDialog")

    local bg = dialog:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(dialog)
    bg:SetColorTexture(0.05, 0.06, 0.10, 0.92)
    addBorder(dialog, 0.70, 0.80, 0.95, 0.45)

    dialog:RegisterForDrag("LeftButton")
    dialog:SetScript("OnDragStart", function(f) f:StartMoving() end)
    dialog:SetScript("OnDragStop", function(f) f:StopMovingOrSizing() end)

    local title = createText(dialog, 13, 0.45, 0.82, 1.0, "LEFT")
    title:SetPoint("TOPLEFT", dialog, "TOPLEFT", 12, -10)
    title:SetText("iValue Full Account Export (Google Sheets TSV)")

    local statusText = createText(dialog, 10, 0.78, 0.84, 0.92, "LEFT")
    statusText:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    dialog.statusText = statusText

    local unitBtn = createFlatButton(dialog, "Units: Gold", 86, 22, function()
        local cur = ns.Database:GetExportSettings().unit
        ns.Database:SetExportUnit(cur == "gold" and "copper" or "gold")
        self:RefreshExportDialog()
    end)
    unitBtn:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -12, -12)

    local decBtn = createFlatButton(dialog, "Dec: .", 50, 22, function()
        local cur = ns.Database:GetExportSettings().decimalSep
        ns.Database:SetExportDecimalSeparator(cur == "." and "," or ".")
        self:RefreshExportDialog()
    end)
    decBtn:SetPoint("RIGHT", unitBtn, "LEFT", -6, 0)

    local scroll = CreateFrame("ScrollFrame", nil, dialog)
    scroll:SetPoint("TOPLEFT", dialog, "TOPLEFT", 12, -48)
    scroll:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -12, 44)
    scroll:EnableMouseWheel(true)

    local boxBg = scroll:CreateTexture(nil, "BACKGROUND")
    boxBg:SetAllPoints(scroll)
    boxBg:SetColorTexture(0.02, 0.03, 0.05, 0.78)

    local editBox = CreateFrame("EditBox", nil, scroll)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    if editBox.SetMaxLetters then
        editBox:SetMaxLetters(0)
    end
    editBox:SetFont(FONT_PATH, 10, "")
    editBox:SetTextColor(0.92, 0.95, 1.0, 1)
    editBox:SetWidth(760)
    editBox:SetScript("OnEscapePressed", function()
        dialog:Hide()
    end)
    scroll:SetScrollChild(editBox)

    scroll:SetScript("OnMouseWheel", function(sf, delta)
        local current = sf:GetVerticalScroll()
        local maxScroll = math.max(0, sf:GetVerticalScrollRange())
        local nextScroll = current - (delta * 36)
        if nextScroll < 0 then
            nextScroll = 0
        elseif nextScroll > maxScroll then
            nextScroll = maxScroll
        end
        sf:SetVerticalScroll(nextScroll)
    end)

    local selectAllBtn = createFlatButton(dialog, "Select All", 84, 24, function()
        editBox:SetFocus()
        editBox:HighlightText()
    end)
    selectAllBtn:SetPoint("BOTTOMLEFT", dialog, "BOTTOMLEFT", 12, 10)

    local markBtn = createFlatButton(dialog, "Mark Exported", 104, 24, function()
        local ok, msg = ns.Export:MarkExported(dialog.lastResult)
        ns.Print(msg)
        if ok then
            self:RefreshExportDialog()
        end
    end)
    markBtn:SetPoint("LEFT", selectAllBtn, "RIGHT", 8, 0)

    local hintBottom = createText(dialog, 10, 0.65, 0.70, 0.78, "LEFT")
    hintBottom:SetPoint("LEFT", markBtn, "RIGHT", 12, 0)
    hintBottom:SetText("Ctrl+C -> Paste into Sheets -> Mark Exported (auto-prunes logs every 2 exports)")

    local closeBtn = createFlatButton(dialog, "Close", 74, 24, function()
        dialog:Hide()
    end)
    closeBtn:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -12, 10)

    dialog.unitBtn = unitBtn
    dialog.decBtn = decBtn
    dialog.scroll = scroll
    dialog.editBox = editBox

    self.exportDialog = dialog
    return dialog
end

function UI:RefreshExportDialog()
    local dialog = self:EnsureExportDialog()
    local res = ns.Export:GenerateUnifiedTSV()
    dialog.lastResult = res

    dialog.unitBtn.labelText:SetText(res.unit == "gold" and "Units: Gold" or "Units: Copper")
    dialog.decBtn.labelText:SetText("Dec: " .. res.decimalSep)

    local c = res.counts or {}
    dialog.statusText:SetText(string.format(
        "%d rows (%d chars, %d items, %d snaps, %d daily, %d tx)  |  Auto-cleanup: %d/%d exports",
        res.rowCount or 0,
        c.summary or 0,
        c.items or 0,
        c.history or 0,
        c.itemDaily or 0,
        c.txCount or 0,
        res.exportsSincePrune or 0,
        res.pruneEveryExports or 2
    ))

    dialog.editBox:SetText(res.text or "")
    dialog.scroll:SetVerticalScroll(0)
    if (res.rowCount or 0) > 0 then
        dialog.editBox:SetFocus()
        dialog.editBox:HighlightText()
    end
end

function UI:ShowExportDialog()
    local dialog = self:EnsureExportDialog()
    dialog:Show()
    self:RefreshExportDialog()
end

-------------------------------------------------------------------------------
-- Reset Data Confirmation Dialog
-------------------------------------------------------------------------------

function UI:EnsureResetConfirmDialog()
    if self.resetDialog then
        return self.resetDialog
    end

    local dialog = CreateFrame("Frame", "iValueResetConfirmDialog", UIParent)
    dialog:SetSize(420, 148)
    dialog:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    dialog:SetFrameStrata("FULLSCREEN_DIALOG")
    dialog:SetClampedToScreen(true)
    dialog:SetMovable(true)
    dialog:EnableMouse(true)
    dialog:Hide()

    registerEscapeFrame("iValueResetConfirmDialog")

    local bg = dialog:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(dialog)
    bg:SetColorTexture(0.06, 0.05, 0.08, 0.95)
    addBorder(dialog, 0.92, 0.35, 0.35, 0.75)

    local title = createText(dialog, 13, 1.0, 0.45, 0.45, "LEFT")
    title:SetPoint("TOPLEFT", dialog, "TOPLEFT", 14, -12)
    title:SetText("Reset All iValue Data?")

    local body = createText(dialog, 11, 0.88, 0.90, 0.95, "LEFT")
    body:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    body:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -14, -36)
    body:SetWordWrap(true)
    body:SetText("This clears all tracked characters, inventories, bank/mail snapshots, trade logs, and daily item history. Window position and opacity are kept.")

    local confirmBtn = createStyledButton(dialog, "Confirm Reset", 110, 24, {
        bg = { 0.65, 0.14, 0.14, 0.90 },
        hover = { 0.82, 0.20, 0.20, 1.0 },
        border = { 1.0, 0.45, 0.45, 0.90 },
        text = { 1.0, 0.96, 0.96, 1.0 },
    }, function()
        dialog:Hide()
        ns.Database:ResetAllData()
        ns.UI:Refresh()
        ns.Print("All iValue data cleared. Scanning current character...")
        ns.Scanner:ScheduleCarriedScan(0.3, "manual")
    end)
    confirmBtn:SetPoint("BOTTOMLEFT", dialog, "BOTTOMLEFT", 14, 12)

    local cancelBtn = createFlatButton(dialog, "Cancel", 80, 24, function()
        dialog:Hide()
    end)
    cancelBtn:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -14, 12)

    self.resetDialog = dialog
    return dialog
end

function UI:ShowResetConfirmDialog()
    local dialog = self:EnsureResetConfirmDialog()
    dialog:Show()
end