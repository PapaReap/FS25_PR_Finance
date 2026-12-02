PR_VehicleFinanceDialog = {}
local PR_VehicleFinanceDialog_mt = Class(PR_VehicleFinanceDialog, MessageDialog)

PR_VehicleFinanceDialog.CONTROLS = {
    "txtDialogTitle",
    "txtItemTitle",
    "optDeposit",
    "optTerm",
    "txtItemValue",
    "txtDownValue",
    "lblOriginationFee",
    "txtOriginationFee",
    "txtLoanAmount",
    "txtAprValue",
    "txtMonthlyPayment",
    "btnApplyLoan",
    "btnCancel"
}

PR_VehicleFinanceDialog.MONTH_TERMS = {
    { months = 6,  label = "6 MONTHS" },
    { months = 12, label = "12 MONTHS" },
    { months = 24, label = "24 MONTHS" },
    { months = 36, label = "36 MONTHS" },
    { months = 48, label = "48 MONTHS" },
    { months = 60, label = "60 MONTHS" },
    { months = 72, label = "72 MONTHS" }
}

-- Constructs a new PR_VehicleFinanceDialog instance with default down payment and term selections.
function PR_VehicleFinanceDialog.new(target, custom_mt)
    local self = MessageDialog.new(target, custom_mt or PR_VehicleFinanceDialog_mt)
    self.farmId = 1
    self.category = "vehicle"
    self.isUsed = false
    self.itemTitle = "Selected Item"
    self.itemPrice = 0
    self.onConfirmBuyCallback = nil
    self.termEntries = PR_VehicleFinanceDialog.MONTH_TERMS
    self.downSteps = {}
    for pct = 0, 90, 5 do
        table.insert(self.downSteps, pct / 100)
    end
    self.termIdx = 4 -- Default 36 MONTHS
    self.downIdx = 3 -- Default 10% (0%, 5%, 10%...)
    return self
end

-- Registers named XML GUI controls on dialog creation.
function PR_VehicleFinanceDialog:onCreate()
    if self.registerControls ~= nil then
        self:registerControls(PR_VehicleFinanceDialog.CONTROLS)
    end
end

-- Initializes layout, populates dropdown options, and sets initial focus when opened.
function PR_VehicleFinanceDialog:onOpen()
    PR_VehicleFinanceDialog:superClass().onOpen(self)
    if self.updateAbsolutePosition ~= nil then
        self:updateAbsolutePosition()
    end
    self:rebuildSelectors()
    self:refreshDialog()
    if FocusManager ~= nil then
        local target = self.optDeposit or self.btnApplyLoan
        if target ~= nil then
            FocusManager:setFocus(target)
        end
    end
end

-- Ensures the mouse cursor remains visible when closing the dialog.
function PR_VehicleFinanceDialog:onClose()
    PR_VehicleFinanceDialog:superClass().onClose(self)
    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(true)
    end
end

-- Populates the dialog with the selected new or used vehicle/equipment data and purchase callback.
function PR_VehicleFinanceDialog:setShopItemData(category, itemTitle, itemPrice, isUsed, farmId, onConfirmBuyCallback)
    self.category = category or "vehicle"
    self.itemTitle = (itemTitle ~= nil and itemTitle ~= "") and itemTitle or "Selected Item"
    self.itemPrice = math.floor(tonumber(itemPrice) or 0)
    self.isUsed = (isUsed == true)
    self.farmId = farmId or PR_FinanceUI.getActiveFarmId()
    self.onConfirmBuyCallback = onConfirmBuyCallback

    self.termEntries = PR_VehicleFinanceDialog.MONTH_TERMS
    self.termIdx = 4 -- 36 MONTHS
    self.downIdx = 3 -- 10% down

    self:rebuildSelectors()
    self:refreshDialog()
end

-- Safely sets the selected index state on a MultiTextOption control.
local function setOptionStateSafe(ctrl, idx)
    if ctrl == nil then return end
    if ctrl.setState ~= nil then
        pcall(ctrl.setState, ctrl, idx, false)
    else
        ctrl.state = idx
    end
end

-- Rebuilds the Down Payment and Term MultiTextOption lists for the current item price.
function PR_VehicleFinanceDialog:rebuildSelectors()
    local fmt = PR_FinanceUI.formatMoney

    if self.optDeposit ~= nil and self.optDeposit.setTexts ~= nil then
        local depositTexts = {}
        for _, pct in ipairs(self.downSteps) do
            local amt = math.floor(self.itemPrice * pct)
            table.insert(depositTexts, string.format("%d%%  (%s)", math.floor(pct * 100 + 0.5), fmt(amt)))
        end
        pcall(self.optDeposit.setTexts, self.optDeposit, depositTexts)
        setOptionStateSafe(self.optDeposit, self.downIdx)
    end

    if self.optTerm ~= nil and self.optTerm.setTexts ~= nil then
        local termTexts = {}
        for _, entry in ipairs(self.termEntries) do
            table.insert(termTexts, entry.label)
        end
        pcall(self.optTerm.setTexts, self.optTerm, termTexts)
        setOptionStateSafe(self.optTerm, self.termIdx)
    end
end

-- Synchronizes internal down payment and term indices from the UI option controls.
function PR_VehicleFinanceDialog:syncIndicesFromControls()
    if self.optDeposit ~= nil then
        local idx = (self.optDeposit.getState ~= nil and self.optDeposit:getState()) or self.optDeposit.state
        if type(idx) == "number" and idx >= 1 and idx <= #self.downSteps then
            self.downIdx = idx
        end
    end
    if self.optTerm ~= nil then
        local idx = (self.optTerm.getState ~= nil and self.optTerm:getState()) or self.optTerm.state
        if type(idx) == "number" and idx >= 1 and idx <= #self.termEntries then
            self.termIdx = idx
        end
    end
end

-- Computes down payment, origination fee, financed principal, term-scaled APR, and monthly payment.
function PR_VehicleFinanceDialog:getCurrentSelection()
    self:syncIndicesFromControls()
    local entry = self.termEntries[self.termIdx] or { months = 36, label = "36 MONTHS" }
    local termMonths = entry.months
    local downPct = self.downSteps[self.downIdx] or 0.10
    local downPayment = math.floor(self.itemPrice * downPct + 0.5)
    local loanAmount = math.max(0, self.itemPrice - downPayment)

    local feePct = (PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02
    local feeAmt = math.floor(loanAmount * feePct + 0.5)

    local state = PR_FinanceCore.getOrCreateFarmState(self.farmId)
    local creditScore = (state and state.creditScore) or 680
    local apr = (PR_LoanEngine and PR_LoanEngine.getAnnualRateForCategory and PR_LoanEngine.getAnnualRateForCategory(creditScore, self.category, termMonths, self.isUsed)) or 0.075
    local monthlyPayment = (PR_LoanEngine and PR_LoanEngine.calculateMonthlyPayment and PR_LoanEngine.calculateMonthlyPayment(loanAmount, apr, termMonths)) or 0

    return entry, termMonths, downPct, downPayment, feePct, feeAmt, loanAmount, apr, monthlyPayment
end

-- Safely updates the text label of a GUI Text element.
local function setTextSafe(ctrl, text)
    if ctrl ~= nil and ctrl.setText ~= nil then
        ctrl:setText(text)
    end
end

-- Refreshes all summary values displayed inside the vehicle/equipment financing dialog.
function PR_VehicleFinanceDialog:refreshDialog()
    local fmt = PR_FinanceUI.formatMoney
    local _, _, _, downPayment, feePct, feeAmt, loanAmount, apr, monthlyPayment = self:getCurrentSelection()
    local amountDueToday = downPayment + feeAmt

    local headerTitle = self.isUsed and "FINANCE USED EQUIPMENT" or "FINANCE NEW EQUIPMENT"
    if self.category == "vehicle" then
        headerTitle = self.isUsed and "FINANCE USED VEHICLE" or "FINANCE NEW VEHICLE"
    end

    setTextSafe(self.txtDialogTitle, headerTitle)
    setTextSafe(self.txtItemTitle, self.itemTitle)
    setTextSafe(self.txtItemValue, fmt(self.itemPrice))
    setTextSafe(self.txtDownValue, fmt(downPayment))
    setTextSafe(self.lblOriginationFee, string.format("Origination Fee (%.1f%%)", feePct * 100))
    setTextSafe(self.txtOriginationFee, fmt(feeAmt))
    setTextSafe(self.txtLoanAmount, fmt(loanAmount))
    setTextSafe(self.txtAprValue, string.format("%.2f%%", apr * 100))
    setTextSafe(self.txtMonthlyPayment, string.format("%s  (Due Today: %s)", fmt(monthlyPayment), fmt(amountDueToday)))
end

-- Recalculates offer numbers when the user changes the Down Payment dropdown.
function PR_VehicleFinanceDialog:onChangeDeposit()
    self:refreshDialog()
end

-- Recalculates offer numbers and term-adjusted APR when the user changes the Term dropdown.
function PR_VehicleFinanceDialog:onChangeTerm()
    self:refreshDialog()
end

-- Closes the vehicle/equipment financing dialog without purchasing.
function PR_VehicleFinanceDialog:onClickCancel()
    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRVehicleFinanceDialog")
    end
end

-- Validates cash and borrowing capacity, then prompts final confirmation to finance and purchase the item.
function PR_VehicleFinanceDialog:onClickApplyLoan()
    local _, termMonths, downPct, downPayment, feePct, feeAmt, loanAmount, apr, monthlyPayment = self:getCurrentSelection()
    local farm = g_farmManager and g_farmManager:getFarmById(self.farmId)
    local availableCash = (farm and farm.money) or 0
    local totalCashRequired = downPayment + feeAmt

    if availableCash < totalCashRequired then
        InfoDialog.show(string.format("Loan Denied, need %s cash (down payment + origination fee)!", PR_FinanceUI.formatMoney(totalCashRequired)))
        return
    end

    local state = PR_FinanceCore and PR_FinanceCore.getOrCreateFarmState and PR_FinanceCore.getOrCreateFarmState(self.farmId) or nil
    if state ~= nil and PR_LoanEngine ~= nil and PR_LoanEngine.getBorrowingCapacity ~= nil and loanAmount > 0 then
        if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
            PR_NetWorthCalc.recalculate(self.farmId)
        end
        local maxBorrow = PR_LoanEngine.getBorrowingCapacity(state, self.category, self.itemPrice)
        if loanAmount > maxBorrow then
            InfoDialog.show(string.format("Loan Denied, exceeds borrowing limit (%s)!", PR_FinanceUI.formatMoney(maxBorrow)))
            return
        end
    end

    local fmt = PR_FinanceUI.formatMoney
    self._pendingApplication = {
        farmId = self.farmId,
        category = self.category,
        isUsed = self.isUsed,
        itemTitle = self.itemTitle,
        itemPrice = self.itemPrice,
        termMonths = termMonths,
        downPct = downPct,
        downPayment = downPayment,
        feePct = feePct,
        feeAmt = feeAmt,
        loanAmount = loanAmount,
        apr = apr,
        monthlyPayment = monthlyPayment,
        onConfirmBuyCallback = self.onConfirmBuyCallback
    }

    local confirmText = string.format(
        "Confirm %s Financing\n\nItem: %s\nPurchase Price: %s\nDown Payment (%d%%): %s\nOrigination Fee (%.1f%%): %s\nFinanced Principal: %s\nAPR: %.2f%%\nMonthly Payment: %s (%d mos)\n\nAmount Due Today: %s",
        self.isUsed and "Used" or "New",
        self.itemTitle,
        fmt(self.itemPrice),
        math.floor(downPct * 100 + 0.5),
        fmt(downPayment),
        feePct * 100,
        fmt(feeAmt),
        fmt(loanAmount),
        apr * 100,
        fmt(monthlyPayment),
        termMonths,
        fmt(totalCashRequired)
    )

    if YesNoDialog ~= nil and YesNoDialog.show ~= nil then
        YesNoDialog.show(self.onConfirmLoanApplication, self, confirmText, "Loan Approved")
    else
        self:onConfirmLoanApplication(true)
    end
end

-- Submits the vehicle/equipment loan request to the server and completes the store purchase.
function PR_VehicleFinanceDialog:onConfirmLoanApplication(accepted)
    local pending = self._pendingApplication
    self._pendingApplication = nil

    if not accepted or pending == nil then
        print("[PR_Finance DEALER] Vehicle/equipment financing cancelled")
        return
    end

    local farm = g_farmManager and g_farmManager:getFarmById(pending.farmId)
    local availableCash = (farm and farm.money) or 0
    local totalCashRequired = pending.downPayment + pending.feeAmt
    if availableCash < totalCashRequired then
        InfoDialog.show("Loan Denied, insufficient funds!")
        return
    end

    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRVehicleFinanceDialog")
    end

    print(string.format("[PR_Finance DEALER] Submitting loan: farmId=%s cat=%s used=%s price=%d loan=%d down=%d fee=%d term=%d",
        tostring(pending.farmId), tostring(pending.category), tostring(pending.isUsed), pending.itemPrice, pending.loanAmount, pending.downPayment, pending.feeAmt, pending.termMonths))

    if pending.loanAmount > 0 then
        PR_FinanceUI.requestShopLoan(
            pending.farmId,
            pending.category,
            pending.isUsed,
            pending.loanAmount,
            pending.downPayment,
            pending.termMonths,
            pending.itemTitle
        )
    elseif pending.downPayment > 0 then
        -- 100% cash purchase path if down payment covers entire price
        g_currentMission:addMoney(-pending.downPayment, pending.farmId, MoneyType.SHOP_VEHICLE_BUY, true)
    end

    if pending.onConfirmBuyCallback ~= nil then
        pending.onConfirmBuyCallback(pending.loanAmount, pending.downPayment)
    end

    if PR_FinanceUI.menuFrame ~= nil and PR_FinanceUI.menuFrame.refreshDisplay ~= nil then
        PR_FinanceUI.menuFrame:refreshDisplay()
    end
end
