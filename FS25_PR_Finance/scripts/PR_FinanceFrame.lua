PR_FinanceFrame = {}
local PR_FinanceFrame_mt = Class(PR_FinanceFrame, TabbedMenuFrameElement)

PR_FinanceFrame.CONTROLS = {
    "valCash",
    "valNetWorth",
    "valLiabilities",
    "valCredit",
    "valFarmland",
    "valBuildings",
    "valEquipment",
    "valLivestock",
    "valInventory",
    "valTotalAssets",
    "valLoansSummary",
    "btnToggleAutoPay"
}

if PR_FinanceFrame.registerControls ~= nil then
    PR_FinanceFrame:registerControls(PR_FinanceFrame.CONTROLS)
end

local MONTH_NAMES = {
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
}

function PR_FinanceFrame.new(target, custom_mt)
    local self = TabbedMenuFrameElement.new(target, custom_mt or PR_FinanceFrame_mt)
    self.loansCache = {}
    self.activeTab = "overview"
    self.selectedLoanIdx = 1
    self._hitboxes = {}
    return self
end

function PR_FinanceFrame:onCreate()
    if self.registerControls ~= nil then
        self:registerControls(PR_FinanceFrame.CONTROLS)
    end
end

function PR_FinanceFrame:onFrameOpen()
    PR_FinanceFrame:superClass().onFrameOpen(self)
    if self.setSize ~= nil and (self.absSize == nil or self.absSize[1] == 0 or self.absSize[2] == 0) then
        self:setSize(1, 1)
        if self.invalidateLayout ~= nil then
            self:invalidateLayout()
        end
    end

    local farmId = PR_FinanceUI.getActiveFarmId()
    if PR_FinanceNet ~= nil and PR_FinanceNet.sendAction ~= nil and PR_FinanceNet.ACTION_REFRESH_NET_WORTH ~= nil then
        PR_FinanceNet.sendAction(PR_FinanceNet.ACTION_REFRESH_NET_WORTH, farmId)
    end
    self:refreshDisplay()
end

local function setTextSafe(ctrl, text)
    if ctrl ~= nil and ctrl.setText ~= nil then
        ctrl:setText(text)
    end
end

local function formatMonthDayFromPeriod(periodIndex, dayOfMonth)
    local p = math.max(1, math.floor(periodIndex or 1))
    local yearNum = math.floor((p - 1) / 12) + 1
    local monthIdx = ((p - 1) % 12) + 1
    local dayNum = math.max(1, math.floor(dayOfMonth or 1))
    return string.format("%s %d, Yr %d", MONTH_NAMES[monthIdx] or ("M" .. tostring(monthIdx)), dayNum, yearNum)
end

local function getLoanScheduleInfo(loan)
    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1
    local daysPerPeriod = (env and env.daysPerPeriod) or 1
    local lastDayOfMonth = math.max(1, daysPerPeriod)

    local nextPeriod = loan.nextDuePeriod or loan.nextDueDay or (currentPeriod + 1)
    local dueLabel = formatMonthDayFromPeriod(nextPeriod, lastDayOfMonth)

    local balance = math.max(0, loan.balance or 0)
    local annualRate = loan.annualRate or 0
    local monthlyRate = annualRate / 12
    local payment = math.max(1, loan.monthlyPayment or 1)
    local remainingMonths = loan.remainingMonths or loan.termMonths or 1

    if balance > 0 then
        if monthlyRate > 0 and payment > (balance * monthlyRate) then
            remainingMonths = math.ceil(math.log(payment / (payment - balance * monthlyRate)) / math.log(1 + monthlyRate))
        else
            remainingMonths = math.max(1, math.ceil(balance / payment))
        end
    else
        remainingMonths = 0
    end

    local payoffPeriod = nextPeriod + math.max(0, remainingMonths - 1)
    local payoffLabel = remainingMonths > 0 and formatMonthDayFromPeriod(payoffPeriod, lastDayOfMonth) or "Paid Off"

    return {
        dueLabel = dueLabel,
        payoffLabel = payoffLabel,
        remainingMonths = remainingMonths
    }
end

function PR_FinanceFrame:refreshDisplay()
    local summary = PR_FinanceUI.getFinancialSummary()
    if summary == nil then
        return
    end

    local fmt = PR_FinanceUI.formatMoney
    setTextSafe(self.valCash, fmt(summary.cash))
    setTextSafe(self.valNetWorth, fmt(summary.netWorth))
    setTextSafe(self.valLiabilities, fmt(summary.totalLiabilities))
    setTextSafe(self.valCredit, string.format("%d (%s)", summary.creditScore or 680, summary.creditTierLabel or "Fair"))

    setTextSafe(self.valFarmland, fmt(summary.farmland))
    setTextSafe(self.valBuildings, fmt(summary.buildings))
    setTextSafe(self.valEquipment, fmt(summary.equipment))
    setTextSafe(self.valLivestock, fmt(summary.livestock))
    setTextSafe(self.valInventory, fmt(summary.inventory))
    setTextSafe(self.valTotalAssets, fmt(summary.totalAssets))

    setTextSafe(self.btnToggleAutoPay, summary.autoPayEnabled and "AUTO-PAY: ON" or "AUTO-PAY: OFF")

    self.loansCache = summary.loans or {}
    if self.selectedLoanIdx > math.max(1, #self.loansCache) then
        self.selectedLoanIdx = 1
    end
    setTextSafe(self.valLoansSummary, #self.loansCache == 0 and "No active loans." or string.format("%d active loan(s)", #self.loansCache))
end

function PR_FinanceFrame:payPrincipalExtra(loan, extraAmount)
    if loan == nil or extraAmount == nil or extraAmount <= 0 then
        return
    end
    local payAmt = math.min(loan.balance or 0, math.floor(extraAmount))
    if payAmt <= 0 then
        return
    end
    PR_FinanceUI.payLoan(loan.id, payAmt)
    self:refreshDisplay()
end

function PR_FinanceFrame:onClickToggleAutoPay()
    local summary = PR_FinanceUI.getFinancialSummary()
    if summary ~= nil then
        PR_FinanceUI.setAutoPay(not summary.autoPayEnabled, summary.farmId)
        self:refreshDisplay()
    end
end

function PR_FinanceFrame:onClickNewPersonalLoan()
    PR_FinanceUI.openLoanDialog("personal", 0)
end

function PR_FinanceFrame:onClickNewLandLoan()
    PR_FinanceUI.openLoanDialog("land", 0)
end

function PR_FinanceFrame:onClickPayInstallment()
    local loan = self.loansCache[self.selectedLoanIdx] or self.loansCache[1]
    if loan ~= nil then
        PR_FinanceUI.payLoan(loan.id, 0)
        self:refreshDisplay()
    end
end

function PR_FinanceFrame:onClickPayOffSelected()
    local loan = self.loansCache[self.selectedLoanIdx] or self.loansCache[1]
    if loan ~= nil then
        PR_FinanceUI.payLoan(loan.id, loan.balance)
        self:refreshDisplay()
    end
end

local function addHitbox(list, x, y, w, h, fn)
    table.insert(list, { x = x, y = y, w = w, h = h, fn = fn })
end

function PR_FinanceFrame:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if isDown and button == Input.MOUSE_BUTTON_LEFT and self._hitboxes ~= nil then
        for _, hb in ipairs(self._hitboxes) do
            if posX >= hb.x and posX <= (hb.x + hb.w) and posY >= hb.y and posY <= (hb.y + hb.h) then
                hb.fn()
                return true
            end
        end
    end
    return PR_FinanceFrame:superClass().mouseEvent(self, posX, posY, isDown, isUp, button, eventUsed)
end

function PR_FinanceFrame:draw()
    PR_FinanceFrame:superClass().draw(self)
    self._hitboxes = {}

    local farmId = PR_FinanceUI and PR_FinanceUI.getActiveFarmId and PR_FinanceUI.getActiveFarmId() or 1
    local state = PR_FinanceCore and PR_FinanceCore.getOrCreateFarmState and PR_FinanceCore.getOrCreateFarmState(farmId) or nil
    if state == nil then
        setTextColor(1, 0.85, 0.2, 1)
        setTextBold(true)
        renderText(0.20, 0.50, 0.025, "PAPAREAP FINANCE — Waiting for farm state...")
        setTextBold(false)
        return
    end

    local nw = state.netWorth or {}
    local tier = (PR_LoanEngine and PR_LoanEngine.getCreditTier and PR_LoanEngine.getCreditTier(state.creditScore)) or { label = "Fair" }
    local summary = {
        farmId = farmId,
        creditScore = state.creditScore,
        creditTierLabel = tier.label,
        autoPayEnabled = state.autoPayEnabled == true,
        loans = state.loans or {},
        cash = nw.cash or 0,
        farmland = nw.farmland or 0,
        buildings = nw.buildings or 0,
        equipment = nw.equipment or 0,
        livestock = nw.livestock or 0,
        inventory = nw.inventory or 0,
        totalAssets = nw.totalAssets or 0,
        totalLiabilities = nw.totalLiabilities or 0,
        netWorth = nw.netWorth or 0
    }

    local fmt = PR_FinanceUI.formatMoney
    local leftX = 0.16

    -- Header + Top Sub-Tabs ("Overview" and "Loans")
    setTextColor(0.65, 0.88, 0.25, 1)
    setTextBold(true)
    renderText(leftX, 0.89, 0.028, "PAPAREAP FINANCE")
    setTextBold(false)

    local isOverview = (self.activeTab ~= "loans")
    setTextColor(isOverview and 0.65 or 0.75, isOverview and 0.88 or 0.75, isOverview and 0.25 or 0.75, 1)
    setTextBold(isOverview)
    renderText(leftX, 0.845, 0.020, isOverview and "[ OVERVIEW ]" or "OVERVIEW")
    addHitbox(self._hitboxes, leftX, 0.84, 0.12, 0.03, function()
        self.activeTab = "overview"
        self:refreshDisplay()
    end)

    setTextColor((not isOverview) and 0.65 or 0.75, (not isOverview) and 0.88 or 0.75, (not isOverview) and 0.25 or 0.75, 1)
    setTextBold(not isOverview)
    renderText(leftX + 0.14, 0.845, 0.020, (not isOverview) and "[ LOANS (" .. tostring(#(summary.loans or {})) .. ") ]" or ("LOANS (" .. tostring(#(summary.loans or {})) .. ")"))
    addHitbox(self._hitboxes, leftX + 0.14, 0.84, 0.15, 0.03, function()
        self.activeTab = "loans"
        self:refreshDisplay()
    end)
    setTextBold(false)

    if isOverview then
        local col2X = 0.37
        local col3X = 0.58
        local col4X = 0.79

        setTextColor(0.72, 0.76, 0.72, 1)
        renderText(leftX, 0.78, 0.016, "CASH BALANCE")
        renderText(col2X, 0.78, 0.016, "NET WORTH")
        renderText(col3X, 0.78, 0.016, "TOTAL LIABILITIES")
        renderText(col4X, 0.78, 0.016, "CREDIT SCORE")

        setTextColor(1, 1, 1, 1)
        setTextBold(true)
        renderText(leftX, 0.74, 0.024, fmt(summary.cash))
        renderText(col2X, 0.74, 0.024, fmt(summary.netWorth))
        renderText(col3X, 0.74, 0.024, fmt(summary.totalLiabilities))
        setTextColor(0.65, 0.88, 0.25, 1)
        renderText(col4X, 0.74, 0.024, string.format("%d (%s)", summary.creditScore or 680, summary.creditTierLabel or "Fair"))
        setTextBold(false)

        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(leftX, 0.65, 0.020, "ASSETS BREAKDOWN")
        setTextBold(false)

        local assets = {
            { "Farmland",  summary.farmland },
            { "Buildings", summary.buildings },
            { "Equipment", summary.equipment },
            { "Livestock", summary.livestock },
            { "Inventory", summary.inventory },
            { "Total Assets", summary.totalAssets }
        }

        local y = 0.60
        for i, item in ipairs(assets) do
            local isTotal = (i == #assets)
            setTextColor(isTotal and 0.65 or 0.85, isTotal and 0.88 or 0.88, isTotal and 0.25 or 0.85, 1)
            setTextBold(isTotal)
            renderText(leftX, y, 0.018, string.format("%s: %s", item[1], fmt(item[2])))
            setTextBold(false)
            y = y - 0.042
        end

        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(0.52, 0.65, 0.020, "FINANCING & AUTO-PAY")
        setTextBold(false)

        renderText(0.52, 0.59, 0.018, "+ New Personal Loan")
        addHitbox(self._hitboxes, 0.52, 0.585, 0.20, 0.03, function() self:onClickNewPersonalLoan() end)

        renderText(0.52, 0.54, 0.018, "+ New Land Loan")
        addHitbox(self._hitboxes, 0.52, 0.535, 0.20, 0.03, function() self:onClickNewLandLoan() end)

        setTextColor(summary.autoPayEnabled and 0.65 or 0.9, summary.autoPayEnabled and 0.88 or 0.55, summary.autoPayEnabled and 0.25 or 0.45, 1)
        renderText(0.52, 0.48, 0.018, string.format("Auto-Pay: %s (Click to Toggle)", summary.autoPayEnabled and "ON" or "OFF"))
        addHitbox(self._hitboxes, 0.52, 0.475, 0.30, 0.03, function() self:onClickToggleAutoPay() end)
    else
        local loans = summary.loans or {}
        if #loans == 0 then
            setTextColor(0.8, 0.82, 0.8, 1)
            renderText(leftX, 0.76, 0.018, "No active loans.")
            return
        end

        local selected = loans[self.selectedLoanIdx] or loans[1]
        local ly = 0.78

        for idx, loan in ipairs(loans) do
            local sched = getLoanScheduleInfo(loan)
            local isSel = (idx == self.selectedLoanIdx)
            local title = (loan.label and loan.label ~= "") and loan.label or (string.upper(string.sub(loan.category, 1, 1)) .. string.sub(loan.category, 2) .. " Loan")
            local landId = loan.farmlandId or loan.landId
            if landId ~= nil and tonumber(landId) ~= nil and tonumber(landId) > 0 then
                title = string.format("%s (Land #%d)", title, tonumber(landId))
            end

            setTextColor(isSel and 0.65 or 0.95, isSel and 0.88 or 0.95, isSel and 0.25 or 0.95, 1)
            setTextBold(isSel)
            renderText(leftX, ly, 0.016, string.format(
                "%s#%d %s — Bal: %s | %s/mo | Due: %s | Orig APR: %.2f%% | Term: %d mos | Payoff: %s",
                isSel and "> " or "  ",
                loan.id or idx,
                title,
                fmt(loan.balance or 0),
                fmt(loan.monthlyPayment or 0),
                sched.dueLabel,
                (loan.annualRate or 0) * 100,
                loan.termMonths or 0,
                sched.payoffLabel
            ))
            setTextBold(false)
            addHitbox(self._hitboxes, leftX, ly - 0.005, 0.78, 0.028, function()
                self.selectedLoanIdx = idx
                self:refreshDisplay()
            end)
            ly = ly - 0.034
        end

        if selected ~= nil then
            local sched = getLoanScheduleInfo(selected)
            setTextColor(0.65, 0.88, 0.25, 1)
            setTextBold(true)
            renderText(leftX, 0.43, 0.018, string.format("SELECTED LOAN #%d — Payoff: %s (%d mos left)", selected.id or 1, sched.payoffLabel, sched.remainingMonths))
            setTextBold(false)

            setTextColor(1, 1, 1, 1)
            renderText(leftX, 0.385, 0.017, "[ Pay Due / Early (" .. fmt(selected.monthlyPayment or 0) .. ") ]")
            addHitbox(self._hitboxes, leftX, 0.38, 0.24, 0.03, function() self:onClickPayInstallment() end)

            renderText(leftX + 0.26, 0.385, 0.017, "[ +$10,000 Extra Principal ]")
            addHitbox(self._hitboxes, leftX + 0.26, 0.38, 0.22, 0.03, function() self:payPrincipalExtra(selected, 10000) end)

            renderText(leftX + 0.50, 0.385, 0.017, "[ +$50,000 Extra Principal ]")
            addHitbox(self._hitboxes, leftX + 0.50, 0.38, 0.22, 0.03, function() self:payPrincipalExtra(selected, 50000) end)

            -- Ledger entries for the selected loan
            setTextColor(0.65, 0.88, 0.25, 1)
            setTextBold(true)
            renderText(leftX, 0.33, 0.016, "LOAN LEDGER")
            setTextBold(false)

            local entries = selected.ledger or {}
            local entryY = 0.295
            local startIdx = math.max(1, #entries - 4)
            for idx = startIdx, #entries do
                local item = entries[idx]
                local dateText = formatMonthDayFromPeriod(item.period or 1, 1)
                local amtVal = item.amount or 0
                local signPrefix = amtVal > 0 and "+" or ""
                setTextColor(0.88, 0.90, 0.88, 1)
                renderText(leftX, entryY, 0.015, string.format("  %s — %s: %s%s", dateText, item.note or "Entry", signPrefix, fmt(amtVal)))
                entryY = entryY - 0.028
            end
        end
    end
end