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
    self.activeTab = "overview" -- "overview", "loans", or "options"
    self.selectedLoanIdx = 1
    self.loanScrollOffset = 0
    self.ledgerScrollOffset = 0
    self._draggingScrollbar = nil -- "loans" or "ledger"
    self._loanTrackInfo = nil
    self._ledgerTrackInfo = nil
    self._hitboxes = {}
    self._extraPrincipalFocused = false
    self._extraPrincipalText = ""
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

function PR_FinanceFrame:onFrameClose()
    if self._solidOverlay ~= nil then
        if self._solidOverlay.delete ~= nil then
            pcall(self._solidOverlay.delete, self._solidOverlay)
        end
        self._solidOverlay = nil
    end
    PR_FinanceFrame:superClass().onFrameClose(self)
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

    local monthLabel = MONTH_NAMES[monthIdx] or ("M" .. tostring(monthIdx))
    if g_i18n ~= nil and g_i18n.formatPeriod ~= nil then
        local ok, formattedPeriod = pcall(g_i18n.formatPeriod, g_i18n, monthIdx, true)
        if ok and type(formattedPeriod) == "string" and formattedPeriod ~= "" then
            monthLabel = formattedPeriod
        end
    end

    return string.format("%s %d, Yr %d", monthLabel, dayNum, yearNum)
end

local function formatCurrentDateTime()
    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1
    local currentDayInPeriod = (env and env.currentDayInPeriod) or 1
    if currentDayInPeriod < 1 then
        currentDayInPeriod = 1
    end

    local dateStr = formatMonthDayFromPeriod(currentPeriod, currentDayInPeriod)

    local dayTimeMs = (env and env.dayTime) or 0
    local totalMinutes = math.floor((dayTimeMs / 1000) / 60) % (24 * 60)
    local hour24 = math.floor(totalMinutes / 60)
    local minute = totalMinutes % 60
    local ampm = (hour24 >= 12) and "PM" or "AM"
    local hour12 = hour24 % 12
    if hour12 == 0 then
        hour12 = 12
    end

    return string.format("%s — %d:%02d %s", dateStr, hour12, minute, ampm)
end

local function getLoanScheduleInfo(loan)
    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1

    local nextPeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or (currentPeriod + 1)
    local dueLabel = formatMonthDayFromPeriod(nextPeriod, 1)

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
    local payoffLabel = remainingMonths > 0 and formatMonthDayFromPeriod(payoffPeriod, 1) or "Paid Off"

    return {
        dueLabel = dueLabel,
        payoffLabel = payoffLabel,
        remainingMonths = remainingMonths
    }
end

function PR_FinanceFrame:drawHighlightBox(x, y, w, h, fillColor, accentColor, accentH)
    if self._solidOverlay == nil and Overlay ~= nil and g_baseUIFilename ~= nil then
        local ov = Overlay.new(g_baseUIFilename, 0, 0, 0.01, 0.01)
        if ov ~= nil then
            if ov.setUVs ~= nil then
                ov:setUVs({ 0.0002, 0.0002, 0.0002, 0.0003, 0.0003, 0.0002, 0.0003, 0.0003 })
            end
            self._solidOverlay = ov
        end
    end

    local ov = self._solidOverlay
    if ov == nil then
        return
    end

    if fillColor ~= nil then
        ov:setColor(fillColor[1], fillColor[2], fillColor[3], fillColor[4])
        ov:setPosition(x, y)
        ov:setDimension(w, h)
        ov:render()
    end

    if accentColor ~= nil then
        local ah = accentH or 0.0035
        ov:setColor(accentColor[1], accentColor[2], accentColor[3], accentColor[4])
        ov:setPosition(x, y)
        ov:setDimension(w, ah)
        ov:render()
    end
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

local function getDueCountdownInfo(loan)
    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1
    local currentDayInPeriod = (env and env.currentDayInPeriod) or 1
    local daysPerPeriod = math.max(1, (env and env.daysPerPeriod) or 1)

    local nextPeriod = tonumber(loan and (loan.nextDuePeriod or loan.nextDueDay)) or (currentPeriod + 1)
    local dueDayOfMonth = 1
    local dueLabel = formatMonthDayFromPeriod(nextPeriod, dueDayOfMonth)

    local totalCurrentDays = ((currentPeriod - 1) * daysPerPeriod) + math.max(1, math.floor(currentDayInPeriod))
    local totalDueDays = ((nextPeriod - 1) * daysPerPeriod) + dueDayOfMonth
    local daysUntilDue = math.max(0, totalDueDays - totalCurrentDays)

    local countdownLabel
    if daysUntilDue == 0 then
        countdownLabel = "due today"
    elseif daysUntilDue == 1 then
        countdownLabel = "in 1 day"
    else
        countdownLabel = string.format("in %d days", daysUntilDue)
    end

    return dueLabel, countdownLabel
end

local function confirmAndPayToday(frame, loan)
    if frame == nil or loan == nil then
        return
    end

    local fmt = PR_FinanceUI.formatMoney
    local catchUpAmt = (PR_LoanEngine and PR_LoanEngine.getCatchUpAmount and PR_LoanEngine.getCatchUpAmount(loan)) or 0
    local isPastDue = (loan.isPastDue == true) or catchUpAmt > 0

    if isPastDue then
        local title = (loan.label and loan.label ~= "") and loan.label or ("Loan #" .. tostring(loan.id or 1))
        local pastDueDisplayAmt = catchUpAmt > 0 and catchUpAmt or math.max(0, math.floor(tonumber(loan.pastDueAmount or loan.monthlyPayment or 0) or 0))
        local noticeMsg = string.format(
            "This account is currently past due.\n\nYou must pay the past-due balance (%s) to bring the account current before submitting regular monthly installments.\n\nLoan: %s",
            fmt(pastDueDisplayAmt),
            title
        )

        if InfoDialog ~= nil and InfoDialog.show ~= nil then
            InfoDialog.show(noticeMsg, nil, nil, "Account Past Due")
        elseif YesNoDialog ~= nil and YesNoDialog.show ~= nil then
            YesNoDialog.show(function() end, nil, noticeMsg, "Account Past Due")
        end
        return
    end

    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1
    local currentDuePeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or (currentPeriod + 1)
    local cycleAlreadyPaid = (tonumber(loan.lastPaidDuePeriod) == currentDuePeriod) or (currentDuePeriod > currentPeriod and tonumber(loan.lastInstallmentPeriod) == currentPeriod)
    local payAmt = math.max(0, math.floor(tonumber(loan.monthlyPayment or loan.balance or 0) or 0))
    local title = (loan.label and loan.label ~= "") and loan.label or ("Loan #" .. tostring(loan.id or 1))

    local msg
    local dialogTitle
    if cycleAlreadyPaid then
        dialogTitle = "Apply Toward Principal"
        msg = string.format(
            "Upcoming installment for this billing cycle has already been paid.\nDo you want to apply this payment towards principal?\n\nLoan: %s\nPayment Amount: %s\nRemaining Balance: %s",
            title,
            fmt(payAmt),
            fmt(loan.balance or 0)
        )
    else
        dialogTitle = "Confirm Payment"
        msg = string.format(
            "Submit monthly installment?\n\nLoan: %s\nInstallment Amount: %s\nRemaining Balance: %s",
            title,
            fmt(payAmt),
            fmt(loan.balance or 0)
        )
    end

    local isManualInstallment = not cycleAlreadyPaid

    if YesNoDialog ~= nil and YesNoDialog.show ~= nil then
        YesNoDialog.show(function(accepted)
            if accepted then
                if PR_FinanceUI.payLoan ~= nil then
                    PR_FinanceUI.payLoan(loan.id, 0, nil, isManualInstallment, false)
                end
                frame:refreshDisplay()
            end
        end, nil, msg, dialogTitle)
    else
        if PR_FinanceUI.payLoan ~= nil then
            PR_FinanceUI.payLoan(loan.id, 0, nil, isManualInstallment, false)
        end
        frame:refreshDisplay()
    end
end

local function confirmAndPayExtraPrincipal(frame, loan, rawText)
    if frame == nil or loan == nil then
        return
    end

    local digitsOnly = tostring(rawText or ""):gsub("[^%d]", "")
    local requested = tonumber(digitsOnly) or 0
    if requested <= 0 then
        return
    end

    local maxBalance = math.max(0, math.floor(tonumber(loan.balance or 0) or 0))
    local payAmt = math.min(maxBalance, math.floor(requested))
    if payAmt <= 0 then
        return
    end

    local fmt = (PR_FinanceUI and type(PR_FinanceUI.formatMoney) == "function" and PR_FinanceUI.formatMoney) or function(v)
        return string.format("$%d", math.floor(v or 0))
    end
    local title = (loan.label and loan.label ~= "") and loan.label or ("Loan #" .. tostring(loan.id or 1))
    local msg = string.format(
        "Apply extra principal payment?\n\nLoan: %s\nExtra Principal: %s\nCurrent Balance: %s",
        title,
        fmt(payAmt),
        fmt(maxBalance)
    )

    local function executeExtra()
        if PR_FinanceUI ~= nil and type(PR_FinanceUI.payLoan) == "function" then
            PR_FinanceUI.payLoan(loan.id, payAmt, nil, false, false)
        elseif PR_LoanEngine ~= nil and type(PR_LoanEngine.makePayment) == "function" then
            local farmId = (PR_FinanceUI and type(PR_FinanceUI.getActiveFarmId) == "function" and PR_FinanceUI.getActiveFarmId()) or 1
            PR_LoanEngine.makePayment(farmId, loan.id, payAmt, false, false, false)
            if PR_FinanceNet ~= nil and type(PR_FinanceNet.broadcastFarmState) == "function" then
                PR_FinanceNet.broadcastFarmState(farmId)
            end
        end

        frame._extraPrincipalText = ""
        frame._extraPrincipalFocused = false
        frame:refreshDisplay()
    end

    if YesNoDialog ~= nil and YesNoDialog.show ~= nil then
        YesNoDialog.show(function(accepted)
            if accepted then
                executeExtra()
            end
        end, nil, msg, "Confirm Extra Principal")
    else
        executeExtra()
    end
end

local function promptExtraPrincipal(frame, loan, rawText)
    if frame == nil or loan == nil then
        return
    end

    local fmt = PR_FinanceUI.formatMoney
    local catchUpAmt = (PR_LoanEngine and PR_LoanEngine.getCatchUpAmount and PR_LoanEngine.getCatchUpAmount(loan)) or 0
    local isPastDue = (loan.isPastDue == true) or catchUpAmt > 0
    local title = (loan.label and loan.label ~= "") and loan.label or ("Loan #" .. tostring(loan.id or 1))

    if isPastDue then
        local pastDueDisplayAmt = catchUpAmt > 0 and catchUpAmt or math.max(0, math.floor(tonumber(loan.pastDueAmount or loan.monthlyPayment or 0) or 0))
        local noticeMsg = string.format(
            "This account is currently past due.\n\nYou must pay the past-due balance (%s) to bring the account current before making extra principal payments.\n\nLoan: %s",
            fmt(pastDueDisplayAmt),
            title
        )

        frame._extraPrincipalFocused = false
        frame._extraPrincipalText = ""

        if InfoDialog ~= nil and InfoDialog.show ~= nil then
            InfoDialog.show(noticeMsg, nil, nil, "Account Past Due")
        elseif YesNoDialog ~= nil and YesNoDialog.show ~= nil then
            YesNoDialog.show(function() end, nil, noticeMsg, "Account Past Due")
        end
        return
    end

    local env = g_currentMission and g_currentMission.environment
    local currentPeriod = (env and env.currentPeriod) or 1
    local currentDuePeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or (currentPeriod + 1)
    local cycleAlreadyPaid = (tonumber(loan.lastPaidDuePeriod) == currentDuePeriod) or (currentDuePeriod > currentPeriod and tonumber(loan.lastInstallmentPeriod) == currentPeriod)
    local _, countdownLabel = getDueCountdownInfo(loan)
    local dueAmt = math.max(0, math.floor(tonumber(loan.monthlyPayment or 0) or 0))

    if not cycleAlreadyPaid and countdownLabel == "due today" and dueAmt > 0 then
        local dueMsg = string.format(
            "This installment is due today.\n\nPlease submit the current monthly installment (%s) before making an extra principal payment.\n\nLoan: %s",
            fmt(dueAmt),
            title
        )

        frame._extraPrincipalFocused = false
        frame._extraPrincipalText = ""

        if InfoDialog ~= nil and InfoDialog.show ~= nil then
            InfoDialog.show(dueMsg, nil, nil, "Installment Due Today")
        elseif YesNoDialog ~= nil and YesNoDialog.show ~= nil then
            YesNoDialog.show(function() end, nil, dueMsg, "Installment Due Today")
        end
        return
    end

    if rawText ~= nil then
        confirmAndPayExtraPrincipal(frame, loan, rawText)
    else
        frame._extraPrincipalFocused = true
    end
end

local function confirmAndPayCatchUp(frame, loan, catchUpAmt)
    if frame == nil or loan == nil then
        return
    end

    local amt = math.max(0, math.floor(tonumber(catchUpAmt or 0) or 0))
    if amt <= 0 then
        return
    end

    local fmt = PR_FinanceUI.formatMoney
    local title = (loan.label and loan.label ~= "") and loan.label or ("Loan #" .. tostring(loan.id or 1))
    local msg = string.format(
        "Pay amount to bring account current?\n\nLoan: %s\nCatch-Up Amount: %s\nRemaining Balance: %s",
        title,
        fmt(amt),
        fmt(loan.balance or 0)
    )

    local function executeCatchUp()
        if PR_FinanceUI.payLoan ~= nil then
            PR_FinanceUI.payLoan(loan.id, amt, nil, false, true)
        end
        frame:refreshDisplay()
    end

    if YesNoDialog ~= nil and YesNoDialog.show ~= nil then
        YesNoDialog.show(function(accepted)
            if accepted then
                executeCatchUp()
            end
        end, nil, msg, "Confirm Catch-Up Payment")
    else
        executeCatchUp()
    end
end

function PR_FinanceFrame:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if isUp and button == Input.MOUSE_BUTTON_LEFT and self._draggingScrollbar ~= nil then
        self._draggingScrollbar = nil
        return true
    end

    if self._draggingScrollbar == "loans" and self._loanTrackInfo ~= nil then
        local info = self._loanTrackInfo
        if info.maxOffset > 0 and info.trackH > 0 then
            local ratio = 1 - math.max(0, math.min(1, (posY - info.trackBottomY) / info.trackH))
            self.loanScrollOffset = math.floor((ratio * info.maxOffset) + 0.5)
        end
        return true
    elseif self._draggingScrollbar == "ledger" and self._ledgerTrackInfo ~= nil then
        local info = self._ledgerTrackInfo
        if info.maxOffset > 0 and info.trackH > 0 then
            local ratio = 1 - math.max(0, math.min(1, (posY - info.trackBottomY) / info.trackH))
            self.ledgerScrollOffset = math.floor((ratio * info.maxOffset) + 0.5)
        end
        return true
    end

    if isDown and self.activeTab == "loans" then
        if button == Input.MOUSE_BUTTON_WHEEL_UP then
            if self._loanListBounds ~= nil and posX >= self._loanListBounds.x1 and posX <= self._loanListBounds.x2 and posY >= self._loanListBounds.y1 and posY <= self._loanListBounds.y2 then
                self.loanScrollOffset = math.max(0, (self.loanScrollOffset or 0) - 1)
                return true
            elseif self._ledgerBounds ~= nil and posX >= self._ledgerBounds.x1 and posX <= self._ledgerBounds.x2 and posY >= self._ledgerBounds.y1 and posY <= self._ledgerBounds.y2 then
                self.ledgerScrollOffset = math.max(0, (self.ledgerScrollOffset or 0) - 1)
                return true
            end
        elseif button == Input.MOUSE_BUTTON_WHEEL_DOWN then
            if self._loanListBounds ~= nil and posX >= self._loanListBounds.x1 and posX <= self._loanListBounds.x2 and posY >= self._loanListBounds.y1 and posY <= self._loanListBounds.y2 then
                local maxOff = (self._loanTrackInfo and self._loanTrackInfo.maxOffset) or 0
                self.loanScrollOffset = math.min(maxOff, (self.loanScrollOffset or 0) + 1)
                return true
            elseif self._ledgerBounds ~= nil and posX >= self._ledgerBounds.x1 and posX <= self._ledgerBounds.x2 and posY >= self._ledgerBounds.y1 and posY <= self._ledgerBounds.y2 then
                local maxOff = (self._ledgerTrackInfo and self._ledgerTrackInfo.maxOffset) or 0
                self.ledgerScrollOffset = math.min(maxOff, (self.ledgerScrollOffset or 0) + 1)
                return true
            end
        end
    end

    if isDown and button == Input.MOUSE_BUTTON_LEFT and self._hitboxes ~= nil then
        local clickedBox = false
        for _, hb in ipairs(self._hitboxes) do
            if posX >= hb.x and posX <= (hb.x + hb.w) and posY >= hb.y and posY <= (hb.y + hb.h) then
                clickedBox = true
                hb.fn()
                return true
            end
        end
        if not clickedBox and self._extraPrincipalFocused then
            self._extraPrincipalFocused = false
        end
    end
    return PR_FinanceFrame:superClass().mouseEvent(self, posX, posY, isDown, isUp, button, eventUsed)
end

function PR_FinanceFrame:keyEvent(unicode, sym, modifier, isDown)
    if isDown and self.activeTab == "loans" and self._extraPrincipalFocused then
        local loan = self.loansCache[self.selectedLoanIdx] or self.loansCache[1]
        if sym == Input.KEY_return or sym == Input.KEY_KP_enter then
            promptExtraPrincipal(self, loan, self._extraPrincipalText)
            return true
        elseif sym == Input.KEY_backspace then
            local cur = self._extraPrincipalText or ""
            if #cur > 0 then
                self._extraPrincipalText = string.sub(cur, 1, #cur - 1)
            end
            return true
        elseif sym == Input.KEY_escape then
            self._extraPrincipalFocused = false
            return true
        elseif unicode ~= nil and unicode >= 48 and unicode <= 57 then
            local ch = string.char(unicode)
            local cur = self._extraPrincipalText or ""
            if #cur < 10 then
                self._extraPrincipalText = cur .. ch
            end
            return true
        end
    end
    return PR_FinanceFrame:superClass().keyEvent(self, unicode, sym, modifier, isDown)
end

function PR_FinanceFrame:draw()
    PR_FinanceFrame:superClass().draw(self)
    self._hitboxes = {}
    self._loanTrackInfo = nil
    self._ledgerTrackInfo = nil
    self._loanListBounds = nil
    self._ledgerBounds = nil

    local farmId = PR_FinanceUI and PR_FinanceUI.getActiveFarmId and PR_FinanceUI.getActiveFarmId() or 1
    local state = PR_FinanceCore and PR_FinanceCore.getOrCreateFarmState and PR_FinanceCore.getOrCreateFarmState(farmId) or nil
    if state == nil then
        setTextColor(1, 0.85, 0.2, 1)
        setTextBold(true)
        renderText(0.20, 0.50, 0.025, "PR FINANCE — Waiting for farm state...")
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
    local interactiveColor = { 1.0, 0.62, 0.12, 1.0 }
    local selectedBlueColor = { 0.35, 0.78, 1.0, 1.0 }
    local pastDueRedColor = { 1.0, 0.28, 0.28, 1.0 }

    setTextColor(0.65, 0.88, 0.25, 1)
    setTextBold(true)
    renderText(leftX, 0.89, 0.028, "PR FINANCE")
    setTextBold(false)

    local activeTab = self.activeTab or "overview"
    local isOverview = (activeTab == "overview")
    local isLoans = (activeTab == "loans")
    local isOptions = (activeTab == "options")

    local tabOverviewX = leftX
    local tabOverviewW = 0.13
    local tabLoansX = leftX + 0.14
    local tabLoansW = 0.16
    local tabOptionsX = leftX + 0.31
    local tabOptionsW = 0.13
    local tabY = 0.836
    local tabH = 0.036

    -- Overview sub-tab
    if isOverview then
        self:drawHighlightBox(tabOverviewX, tabY, tabOverviewW, tabH, { 0.48, 0.72, 0.08, 0.90 }, { 0.80, 0.98, 0.30, 1.0 }, 0.0035)
        setTextColor(0.45, 1.0, 0.15, 1)
    else
        self:drawHighlightBox(tabOverviewX, tabY, tabOverviewW, tabH, { 0.14, 0.16, 0.14, 0.80 }, nil, 0)
        setTextColor(0.82, 0.84, 0.82, 1)
    end
    setTextBold(isOverview)
    renderText(tabOverviewX + 0.014, 0.846, 0.019, "OVERVIEW")
    setTextBold(false)
    addHitbox(self._hitboxes, tabOverviewX, tabY, tabOverviewW, tabH, function()
        self.activeTab = "overview"
        self:refreshDisplay()
    end)

    -- Loans sub-tab
    if isLoans then
        self:drawHighlightBox(tabLoansX, tabY, tabLoansW, tabH, { 0.48, 0.72, 0.08, 0.90 }, { 0.80, 0.98, 0.30, 1.0 }, 0.0035)
        setTextColor(0.45, 1.0, 0.15, 1)
    else
        self:drawHighlightBox(tabLoansX, tabY, tabLoansW, tabH, { 0.14, 0.16, 0.14, 0.80 }, nil, 0)
        setTextColor(0.82, 0.84, 0.82, 1)
    end
    local loansTabText = "LOANS (" .. tostring(#(summary.loans or {})) .. ")"
    setTextBold(isLoans)
    renderText(tabLoansX + 0.014, 0.846, 0.019, loansTabText)
    setTextBold(false)
    addHitbox(self._hitboxes, tabLoansX, tabY, tabLoansW, tabH, function()
        self.activeTab = "loans"
        self:refreshDisplay()
    end)

    -- Options sub-tab
    if isOptions then
        self:drawHighlightBox(tabOptionsX, tabY, tabOptionsW, tabH, { 0.48, 0.72, 0.08, 0.90 }, { 0.80, 0.98, 0.30, 1.0 }, 0.0035)
        setTextColor(0.45, 1.0, 0.15, 1)
    else
        self:drawHighlightBox(tabOptionsX, tabY, tabOptionsW, tabH, { 0.14, 0.16, 0.14, 0.80 }, nil, 0)
        setTextColor(0.82, 0.84, 0.82, 1)
    end
    setTextBold(isOptions)
    renderText(tabOptionsX + 0.014, 0.846, 0.019, "OPTIONS")
    setTextBold(false)
    addHitbox(self._hitboxes, tabOptionsX, tabY, tabOptionsW, tabH, function()
        self.activeTab = "options"
        self:refreshDisplay()
    end)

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

        -- Left column: Assets Breakdown
        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(leftX, 0.65, 0.020, "ASSETS BREAKDOWN")
        setTextBold(false)

        local assets = {
            { "Farmland",     summary.farmland },
            { "Buildings",    summary.buildings },
            { "Equipment",    summary.equipment },
            { "Livestock",    summary.livestock },
            { "Inventory",    summary.inventory },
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

        -- Right column (under Total Liabilities): Loans Breakdown
        local landTotal = 0
        local vehicleEquipTotal = 0
        local personalTotal = 0

        for _, loan in ipairs(summary.loans or {}) do
            if loan ~= nil then
                local bal = math.max(0, tonumber(loan.balance or 0) or 0)
                local cat = string.lower(tostring(loan.category or "personal"))
                if cat == "land" then
                    landTotal = landTotal + bal
                elseif cat == "vehicle" or cat == "equipment" then
                    vehicleEquipTotal = vehicleEquipTotal + bal
                else
                    personalTotal = personalTotal + bal
                end
            end
        end

        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(col3X, 0.65, 0.020, "LOANS BREAKDOWN")
        setTextBold(false)

        local loanBreakdown = {
            { "Land Loans",              landTotal },
            { "Vehicle/Equipment Loans", vehicleEquipTotal },
            { "Personal Loans",          personalTotal },
            { "Total Liabilities",       summary.totalLiabilities }
        }

        local ly = 0.60
        for i, item in ipairs(loanBreakdown) do
            local isTotal = (i == #loanBreakdown)
            setTextColor(isTotal and 0.65 or 0.85, isTotal and 0.88 or 0.88, isTotal and 0.25 or 0.85, 1)
            setTextBold(isTotal)
            renderText(col3X, ly, 0.018, string.format("%s: %s", item[1], fmt(item[2])))
            setTextBold(false)
            ly = ly - 0.042
        end
	elseif isLoans then
        -- Cash Balance + Current In-Game Date & Time + Credit Score + Current Borrowing Power across the top
        local cashStr = fmt(summary.cash)
        setTextColor(0.72, 0.76, 0.72, 1)
        renderText(leftX, 0.806, 0.015, "CASH BALANCE")
        setTextColor(1, 1, 1, 1)
        setTextBold(true)
        renderText(leftX, 0.782, 0.021, cashStr)
        setTextBold(false)

        local cashW = getTextWidth and getTextWidth(0.021, cashStr) or 0.115
        local dateX = leftX + cashW + 0.032
        local dateStr = formatCurrentDateTime()
        setTextColor(0.72, 0.76, 0.72, 1)
        renderText(dateX, 0.806, 0.015, "CURRENT DATE & TIME")
        setTextColor(0.92, 0.95, 0.92, 1)
        setTextBold(true)
        renderText(dateX, 0.782, 0.019, dateStr)
        setTextBold(false)

        local dateW = getTextWidth and getTextWidth(0.019, dateStr) or 0.195
        local creditX = dateX + dateW + 0.032
        local creditStr = string.format("%d (%s)", summary.creditScore or 680, summary.creditTierLabel or "Fair")
        setTextColor(0.72, 0.76, 0.72, 1)
        renderText(creditX, 0.806, 0.015, "CREDIT SCORE")
        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(creditX, 0.782, 0.019, creditStr)
        setTextBold(false)

        local creditHeaderW = getTextWidth and getTextWidth(0.015, "CREDIT SCORE") or 0.085
        local creditValW = getTextWidth and getTextWidth(0.019, creditStr) or 0.115
        local creditW = math.max(creditHeaderW, creditValW)
        local bpX = creditX + creditW + 0.032

        local getCap = (PR_LoanEngine and PR_LoanEngine.getBorrowingCapacity) or nil
        local landCap = getCap and getCap(state, "land", 0) or 0
        local vehEquipCap = getCap and getCap(state, "vehicle", 0) or 0
        local personalCap = getCap and getCap(state, "personal", 0) or 0

		local bpAmtX = bpX + 0.03
        local bpAmtRightX = bpAmtX + 0.075

        local function drawRightAlignedText(rightX, y, size, text)
            local w = (getTextWidth and getTextWidth(size, text)) or 0
            renderText(rightX - w, y, size, text)
        end

        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(bpX, 0.806, 0.015, "Current Borrowing Power")
        setTextBold(false)

        setTextColor(0.88, 0.90, 0.88, 1)
        renderText(bpX, 0.786, 0.014, "Land loan:")
        drawRightAlignedText(bpAmtRightX, 0.786, 0.014, fmt(landCap))

        renderText(bpX, 0.766, 0.014, "Vehicle/Equipment loan:")
        drawRightAlignedText(bpAmtRightX, 0.766, 0.014, fmt(vehEquipCap))

        renderText(bpX, 0.746, 0.014, "Personal loan:")
        drawRightAlignedText(bpAmtRightX, 0.746, 0.014, fmt(personalCap))

        local applyLabel = "+Apply for Personal Loan"
        local applyBtnX = leftX
        local applyBtnY = 0.720
        local applyBtnH = 0.028
        local applyBtnW = (getTextWidth and getTextWidth(0.016, applyLabel) or 0.115) + 0.004
        setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
        setTextBold(true)
        renderText(applyBtnX, applyBtnY + 0.006, 0.016, applyLabel)
        setTextBold(false)
        addHitbox(self._hitboxes, applyBtnX, applyBtnY, applyBtnW, applyBtnH, function() self:onClickNewPersonalLoan() end)

        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(leftX, 0.668, 0.016, "CURRENT LOANS")
        setTextBold(false)

        local loans = summary.loans or {}
        if #loans == 0 then
            setTextColor(0.8, 0.82, 0.8, 1)
            renderText(leftX, 0.633, 0.018, "No active loans.")
            return
        end

        if self.selectedLoanIdx < 1 or self.selectedLoanIdx > #loans then
            self.selectedLoanIdx = 1
        end
        local selected = loans[self.selectedLoanIdx] or loans[1]

        local maxVisibleLoans = 6
        local maxLoanOffset = math.max(0, #loans - maxVisibleLoans)
        self.loanScrollOffset = math.max(0, math.min(maxLoanOffset, self.loanScrollOffset or 0))

        local hasLoanScroll = (#loans > maxVisibleLoans)
        local loanRowTextX = hasLoanScroll and (leftX + 0.018) or leftX
        local ly = 0.633
        local startLoanIdx = self.loanScrollOffset + 1
        local endLoanIdx = math.min(#loans, startLoanIdx + maxVisibleLoans - 1)

        self._loanListBounds = {
            x1 = leftX - 0.024,
            x2 = loanRowTextX + 0.86,
            y1 = 0.440,
            y2 = 0.647
        }

        for idx = startLoanIdx, endLoanIdx do
            local loan = loans[idx]
            if loan ~= nil then
                local sched = getLoanScheduleInfo(loan)
                local isSel = (idx == self.selectedLoanIdx)
                local title = (loan.label and loan.label ~= "") and loan.label or (string.upper(string.sub(loan.category or "loan", 1, 1)) .. string.sub(loan.category or "loan", 2) .. " Loan")
                local landId = loan.farmlandId or loan.landId
                if landId ~= nil and tonumber(landId) ~= nil and tonumber(landId) > 0 then
                    title = string.format("%s (Land #%d)", title, tonumber(landId))
                end

                if isSel then
                    self:drawHighlightBox(loanRowTextX - 0.005, ly - 0.006, 0.84, 0.030, { 0.10, 0.22, 0.34, 0.88 }, selectedBlueColor, 0.002)
                end

                local rowBaseText = string.format(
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
                )

                setTextColor(isSel and selectedBlueColor[1] or 0.95, isSel and selectedBlueColor[2] or 0.95, isSel and selectedBlueColor[3] or 0.95, 1)
                setTextBold(isSel)
                renderText(loanRowTextX, ly, 0.016, rowBaseText)

                local isPastDue = (loan.isPastDue == true) or ((tonumber(loan.pastDueAmount or 0) or 0) > 0)
                if isPastDue then
                    local duePeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or 0
                    local dueDateStr = duePeriod > 0 and formatMonthDayFromPeriod(duePeriod, 1) or sched.dueLabel
                    local noticeText = (dueDateStr ~= nil and dueDateStr ~= "")
                        and string.format("(Notice: Loan Past Due - %s)", dueDateStr)
                        or "(Notice: Loan Past Due Date)"
                    local baseW = getTextWidth and getTextWidth(0.016, rowBaseText) or 0.62
                    setTextColor(pastDueRedColor[1], pastDueRedColor[2], pastDueRedColor[3], 1)
                    setTextBold(true)
                    renderText(loanRowTextX + baseW + 0.008, ly, 0.016, noticeText)
                end
                setTextBold(false)

                addHitbox(self._hitboxes, loanRowTextX - 0.005, ly - 0.006, 0.84, 0.030, function()
                    self.selectedLoanIdx = idx
                    self.ledgerScrollOffset = 0
                    self._extraPrincipalText = ""
                    self:refreshDisplay()
                end)
            end
            ly = ly - 0.034
        end

        if hasLoanScroll then
            local barX = leftX + 0.002
            local topY = 0.633
            local botY = 0.463
            local trackBottomY = botY + 0.018
            local trackTopY = topY - 0.004
            local trackH = math.max(0.02, trackTopY - trackBottomY)

            self._loanTrackInfo = {
                trackBottomY = trackBottomY,
                trackH = trackH,
                maxOffset = maxLoanOffset
            }

            -- Scroll up (^)
            setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
            setTextBold(true)
            renderText(barX, topY, 0.015, "^")
            setTextBold(false)
            addHitbox(self._hitboxes, barX - 0.003, topY - 0.002, 0.014, 0.020, function()
                self.loanScrollOffset = math.max(0, self.loanScrollOffset - 1)
            end)

            -- Visible text-based vertical bar along left edge
            local steps = 6
            local scrollRatio = maxLoanOffset > 0 and (self.loanScrollOffset / maxLoanOffset) or 0
            local thumbStep = math.floor((scrollRatio * (steps - 1)) + 0.5)
            for s = 0, steps - 1 do
                local sy = trackTopY - 0.010 - (s * ((trackH - 0.012) / math.max(1, steps - 1)))
                if s == thumbStep then
                    setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
                    setTextBold(true)
                    renderText(barX + 0.001, sy, 0.013, "#")
                    setTextBold(false)
                else
                    setTextColor(0.50, 0.54, 0.50, 1)
                    renderText(barX + 0.001, sy, 0.013, "|")
                end
            end
            addHitbox(self._hitboxes, barX - 0.003, trackBottomY, 0.014, trackH, function()
                self._draggingScrollbar = "loans"
            end)

            -- Scroll down (v)
            setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
            setTextBold(true)
            renderText(barX + 0.001, botY, 0.015, "v")
            setTextBold(false)
            addHitbox(self._hitboxes, barX - 0.003, botY - 0.002, 0.014, 0.020, function()
                self.loanScrollOffset = math.min(maxLoanOffset, self.loanScrollOffset + 1)
            end)
        end

        if selected ~= nil then
            local sched = getLoanScheduleInfo(selected)
            local dueDateLabel, countdownLabel = getDueCountdownInfo(selected)
            local dueAmt = selected.monthlyPayment or 0

            setTextColor(selectedBlueColor[1], selectedBlueColor[2], selectedBlueColor[3], 1)
            setTextBold(true)
            renderText(leftX, 0.390, 0.018, string.format("SELECTED LOAN #%d — Payoff: %s (%d mos left)", selected.id or 1, sched.payoffLabel, sched.remainingMonths))
            setTextBold(false)

            -- Row 1: Payment Due | Pay Today | Pay Extra Principal
            local actY = 0.342
            local actH = 0.030
            local fontSize = 0.016
            local padGap = 0.012
            local curX = leftX

            local dueText = string.format("Payment Due: %s (%s)", dueDateLabel, countdownLabel)
            setTextColor(0.95, 0.96, 0.95, 1)
            renderText(curX, actY + 0.007, fontSize, dueText)
            curX = curX + (getTextWidth and getTextWidth(fontSize, dueText) or 0.115) + padGap

            setTextColor(0.55, 0.62, 0.55, 1)
            renderText(curX, actY + 0.007, fontSize, "|")
            curX = curX + (getTextWidth and getTextWidth(fontSize, "|") or 0.005) + padGap

            local payPrefixText = string.format("Pay Today: %s   ", fmt(dueAmt))
            local yesText = "(Yes)"
            local payPrefixW = getTextWidth and getTextWidth(fontSize, payPrefixText) or 0.076
            local yesTextW = getTextWidth and getTextWidth(fontSize, yesText) or 0.022

            setTextColor(0.95, 0.96, 0.95, 1)
            renderText(curX, actY + 0.007, fontSize, payPrefixText)

            local yesX = curX + payPrefixW
            setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
            setTextBold(true)
            renderText(yesX, actY + 0.007, fontSize, yesText)
            setTextBold(false)

            addHitbox(self._hitboxes, yesX, actY, yesTextW + 0.004, actH, function()
                confirmAndPayToday(self, selected)
            end)
            curX = yesX + yesTextW + padGap

            setTextColor(0.55, 0.62, 0.55, 1)
            renderText(curX, actY + 0.007, fontSize, "|")
            curX = curX + (getTextWidth and getTextWidth(fontSize, "|") or 0.005) + padGap

            local extraLabelText = "Pay Extra Principal: "
            local extraLabelW = getTextWidth and getTextWidth(fontSize, extraLabelText) or 0.068
            setTextColor(0.95, 0.96, 0.95, 1)
            renderText(curX, actY + 0.007, fontSize, extraLabelText)

            local inputBoxX = curX + extraLabelW
            local typedVal = tonumber(self._extraPrincipalText or "")
            local displayInput = ""
            if typedVal ~= nil and typedVal > 0 then
                displayInput = fmt(typedVal) .. (self._extraPrincipalFocused and "_" or "")
            elseif self._extraPrincipalFocused then
                displayInput = "_"
            else
                displayInput = "(Enter Amount)"
            end

            local inputTextW = getTextWidth and getTextWidth(fontSize, displayInput) or 0.055
            local inputBoxW = math.max(0.064, inputTextW + 0.010)
            local inputBorder = self._extraPrincipalFocused and { 1.0, 0.78, 0.25, 1.0 } or interactiveColor
            local inputFill = self._extraPrincipalFocused and { 0.24, 0.16, 0.06, 0.95 } or { 0.16, 0.13, 0.09, 0.85 }
            self:drawHighlightBox(inputBoxX, actY, inputBoxW, actH, inputFill, inputBorder, 0.002)

            setTextColor(typedVal and 1 or interactiveColor[1], typedVal and 1 or interactiveColor[2], typedVal and 1 or interactiveColor[3], 1)
            setTextBold(self._extraPrincipalFocused)
            renderText(inputBoxX + 0.005, actY + 0.007, fontSize, displayInput)
            setTextBold(false)
            addHitbox(self._hitboxes, inputBoxX, actY, inputBoxW, actH, function()
                promptExtraPrincipal(self, selected, nil)
            end)

            -- Row 2 only when past due / catch-up balance exists: red label + orange (Yes)
            local catchUpAmt = (PR_LoanEngine and PR_LoanEngine.getCatchUpAmount and PR_LoanEngine.getCatchUpAmount(selected)) or 0
            local isPastDueSelected = (selected.isPastDue == true) or catchUpAmt > 0
            if isPastDueSelected and catchUpAmt > 0 then
                local catchUpY = 0.304
                local catchUpPrefix = string.format("Pay pass due balance to bring account current:  %s  ", fmt(catchUpAmt))
                local catchUpYes = "(Yes)"
                local catchUpPrefixW = getTextWidth and getTextWidth(fontSize, catchUpPrefix) or 0.185
                local catchUpYesW = getTextWidth and getTextWidth(fontSize, catchUpYes) or 0.022

                setTextColor(pastDueRedColor[1], pastDueRedColor[2], pastDueRedColor[3], 1)
                renderText(leftX, catchUpY + 0.007, fontSize, catchUpPrefix)

                local catchUpYesX = leftX + catchUpPrefixW
                setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
                setTextBold(true)
                renderText(catchUpYesX, catchUpY + 0.007, fontSize, catchUpYes)
                setTextBold(false)
                addHitbox(self._hitboxes, catchUpYesX, catchUpY, catchUpYesW + 0.004, actH, function()
                    confirmAndPayCatchUp(self, selected, catchUpAmt)
                end)
            end

            -- Loan Ledger below the action controls
            setTextColor(selectedBlueColor[1], selectedBlueColor[2], selectedBlueColor[3], 1)
            setTextBold(true)
            renderText(leftX, 0.262, 0.016, "LOAN LEDGER")
            setTextBold(false)

            -- Newest entries placed at top of ledger
            local entries = selected.ledger or {}
            local maxVisibleLedger = 5
            local maxLedgerOffset = math.max(0, #entries - maxVisibleLedger)
            self.ledgerScrollOffset = math.max(0, math.min(maxLedgerOffset, self.ledgerScrollOffset or 0))

            local hasLedgerScroll = (#entries > maxVisibleLedger)
            local ledgerRowTextX = hasLedgerScroll and (leftX + 0.018) or leftX
            local topIdx = math.min(#entries, math.max(1, #entries - self.ledgerScrollOffset))
            local botIdx = math.max(1, topIdx - maxVisibleLedger + 1)
            local entryY = 0.230

            self._ledgerBounds = {
                x1 = leftX - 0.020,
                x2 = ledgerRowTextX + 0.36,
                y1 = 0.105,
                y2 = 0.250
            }

            if #entries > 0 then
                for idx = topIdx, botIdx, -1 do
                    local item = entries[idx]
                    if item ~= nil then
                        local dateText = formatMonthDayFromPeriod(item.period or 1, 1)
                        local amtVal = item.amount or 0
                        local signPrefix = amtVal > 0 and "+" or ""
                        local isWarning = (item.kind == "past_due_warning")
                        local isPenalty = (item.kind == "late_fee")

                        if isWarning or isPenalty then
                            setTextColor(pastDueRedColor[1], pastDueRedColor[2], pastDueRedColor[3], 1)
                            setTextBold(isWarning)
                        else
                            setTextColor(0.88, 0.90, 0.88, 1)
                            setTextBold(false)
                        end

                        renderText(ledgerRowTextX, entryY, 0.015, string.format("%s — %s: %s%s", dateText, item.note or "Entry", signPrefix, fmt(amtVal)))
                        setTextBold(false)
                        entryY = entryY - 0.025
                    end
                end
            end

            if hasLedgerScroll then
                local lBarX = leftX + 0.002
                local lTopY = 0.230
                local lBotY = 0.115
                local lTrackBot = lBotY + 0.015
                local lTrackTop = lTopY - 0.004
                local lTrackH = math.max(0.02, lTrackTop - lTrackBot)

                self._ledgerTrackInfo = {
                    trackBottomY = lTrackBot,
                    trackH = lTrackH,
                    maxOffset = maxLedgerOffset
                }

                setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
                setTextBold(true)
                renderText(lBarX, lTopY, 0.014, "^")
                setTextBold(false)
                addHitbox(self._hitboxes, lBarX - 0.003, lTopY - 0.002, 0.014, 0.018, function()
                    self.ledgerScrollOffset = math.max(0, self.ledgerScrollOffset - 1)
                end)

                local lSteps = 5
                local lRatio = maxLedgerOffset > 0 and (self.ledgerScrollOffset / maxLedgerOffset) or 0
                local lThumbStep = math.floor((lRatio * (lSteps - 1)) + 0.5)
                for s = 0, lSteps - 1 do
                    local sy = lTrackTop - 0.007 - (s * ((lTrackH - 0.009) / math.max(1, lSteps - 1)))
                    if s == lThumbStep then
                        setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
                        setTextBold(true)
                        renderText(lBarX + 0.001, sy, 0.012, "#")
                        setTextBold(false)
                    else
                        setTextColor(0.50, 0.54, 0.50, 1)
                        renderText(lBarX + 0.001, sy, 0.012, "|")
                    end
                end
                addHitbox(self._hitboxes, lBarX - 0.003, lTrackBot, 0.014, lTrackH, function()
                    self._draggingScrollbar = "ledger"
                end)

                setTextColor(interactiveColor[1], interactiveColor[2], interactiveColor[3], 1)
                setTextBold(true)
                renderText(lBarX + 0.001, lBotY, 0.014, "v")
                setTextBold(false)
                addHitbox(self._hitboxes, lBarX - 0.003, lBotY - 0.002, 0.014, 0.018, function()
                    self.ledgerScrollOffset = math.min(maxLedgerOffset, self.ledgerScrollOffset + 1)
                end)
            end
        end
    else -- isOptions
        setTextColor(0.65, 0.88, 0.25, 1)
        setTextBold(true)
        renderText(leftX, 0.77, 0.020, "AUTO-PAY SETTINGS")
        setTextBold(false)

        self:drawHighlightBox(leftX, 0.70, 0.34, 0.038, { 0.16, 0.19, 0.16, 0.85 }, { 0.65, 0.88, 0.25, 0.9 }, 0.0025)
        setTextColor(summary.autoPayEnabled and 0.65 or 0.95, summary.autoPayEnabled and 0.88 or 0.65, summary.autoPayEnabled and 0.25 or 0.45, 1)
        renderText(leftX + 0.012, 0.711, 0.018, string.format("Auto-Pay: %s (Click to Toggle)", summary.autoPayEnabled and "ON" or "OFF"))
        addHitbox(self._hitboxes, leftX, 0.70, 0.34, 0.038, function() self:onClickToggleAutoPay() end)

        setTextColor(0.72, 0.76, 0.72, 1)
        renderText(leftX, 0.645, 0.016, "Automatically pays scheduled monthly installments when due.")
    end
end