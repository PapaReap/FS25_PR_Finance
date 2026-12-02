PR_LandFinanceDialog = {}
local PR_LandFinanceDialog_mt = Class(PR_LandFinanceDialog, MessageDialog)

PR_LandFinanceDialog.CONTROLS = {
    "optDeposit",
    "optTerm",
    "txtLandValue",
    "txtDownValue",
    "txtOriginationFee",
    "txtLoanAmount",
    "txtAprValue",
    "txtMonthlyPayment",
    "btnApplyLoan",
    "btnCancel"
}

PR_LandFinanceDialog.YEAR_TERMS = {
    { years = 1,  months = 12,  label = "1 YEAR" },
    { years = 2,  months = 24,  label = "2 YEARS" },
    { years = 3,  months = 36,  label = "3 YEARS" },
    { years = 4,  months = 48,  label = "4 YEARS" },
    { years = 5,  months = 60,  label = "5 YEARS" },
    { years = 10, months = 120, label = "10 YEARS" },
    { years = 15, months = 180, label = "15 YEARS" },
    { years = 20, months = 240, label = "20 YEARS" },
    { years = 25, months = 300, label = "25 YEARS" },
    { years = 30, months = 360, label = "30 YEARS" }
}

-- Constructs a new PR_LandFinanceDialog instance with default down payment and term selections.
function PR_LandFinanceDialog.new(target, custom_mt)
    local self = MessageDialog.new(target, custom_mt or PR_LandFinanceDialog_mt)
    self.farmland = nil
    self.farmId = 1
    self.landValue = 0
    self.termEntries = PR_LandFinanceDialog.YEAR_TERMS
    self.downSteps = {}
    for pct = 5, 90, 5 do
        table.insert(self.downSteps, pct / 100)
    end
    self.termIdx = 5 -- Default 5 YEARS
    self.downIdx = 2 -- Default 10% (5% steps)
    return self
end

-- Registers named XML GUI controls on dialog creation.
function PR_LandFinanceDialog:onCreate()
    if self.registerControls ~= nil then
        self:registerControls(PR_LandFinanceDialog.CONTROLS)
    end
end

-- Initializes layout, populates dropdown options, and sets initial focus when opened.
function PR_LandFinanceDialog:onOpen()
    PR_LandFinanceDialog:superClass().onOpen(self)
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
function PR_LandFinanceDialog:onClose()
    PR_LandFinanceDialog:superClass().onClose(self)
    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(true)
    end
end

-- Populates the dialog with the selected farmland parcel, farm ID, and appraised land price.
function PR_LandFinanceDialog:setFarmlandData(farmland, farmId, landValue)
    self.farmland = farmland
    self.farmId = farmId or PR_FinanceUI.getActiveFarmId()
    self.landValue = math.floor(landValue or 0)
    self.termEntries = PR_LandFinanceDialog.YEAR_TERMS
    self.termIdx = math.min(5, #self.termEntries)
    self.downIdx = 2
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

-- Rebuilds the Down Payment and Term MultiTextOption lists for the current land price.
function PR_LandFinanceDialog:rebuildSelectors()
    local fmt = PR_FinanceUI.formatMoney

    if self.optDeposit ~= nil and self.optDeposit.setTexts ~= nil then
        local depositTexts = {}
        for _, pct in ipairs(self.downSteps) do
            local amt = math.floor(self.landValue * pct)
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
function PR_LandFinanceDialog:syncIndicesFromControls()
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

-- Computes down payment, origination fee, loan amount, term-scaled APR, and monthly payment.
function PR_LandFinanceDialog:getCurrentSelection()
    self:syncIndicesFromControls()
    local entry = self.termEntries[self.termIdx] or { years = 5, months = 60, label = "5 YEARS" }
    local termMonths = entry.months
    local downPct = self.downSteps[self.downIdx] or 0.10
    local downPayment = math.floor(self.landValue * downPct)
    local loanAmount = math.max(0, self.landValue - downPayment)

    local pointsPct = (PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02
    local pointsFee = math.floor(loanAmount * pointsPct)

    local state = PR_FinanceCore.getOrCreateFarmState(self.farmId)
    local creditScore = (state and state.creditScore) or 680
    local apr = (PR_LoanEngine and PR_LoanEngine.getAnnualRateForCategory and PR_LoanEngine.getAnnualRateForCategory(creditScore, "land", termMonths, false)) or 0.075
    local monthlyPayment = (PR_LoanEngine and PR_LoanEngine.calculateMonthlyPayment and PR_LoanEngine.calculateMonthlyPayment(loanAmount, apr, termMonths)) or 0

    return entry, termMonths, downPct, downPayment, pointsPct, pointsFee, loanAmount, apr, monthlyPayment
end

-- Safely updates the text label of a GUI Text element.
local function setTextSafe(ctrl, text)
    if ctrl ~= nil and ctrl.setText ~= nil then
        ctrl:setText(text)
    end
end

-- Refreshes all summary values displayed inside the property financing dialog.
function PR_LandFinanceDialog:refreshDialog()
    local fmt = PR_FinanceUI.formatMoney
    local _, _, _, downPayment, _, pointsFee, loanAmount, apr, monthlyPayment = self:getCurrentSelection()
    local amountDueToday = downPayment + pointsFee

    setTextSafe(self.txtLandValue, fmt(self.landValue))
    setTextSafe(self.txtDownValue, fmt(downPayment))
    setTextSafe(self.txtOriginationFee, fmt(pointsFee))
    setTextSafe(self.txtLoanAmount, fmt(loanAmount))
    setTextSafe(self.txtAprValue, string.format("%.2f%%", apr * 100))
    setTextSafe(self.txtMonthlyPayment, string.format("%s  (Due Today: %s)", fmt(monthlyPayment), fmt(amountDueToday)))
end

-- Recalculates offer numbers when the user changes the Down Payment dropdown.
function PR_LandFinanceDialog:onChangeDeposit()
    self:refreshDialog()
end

-- Recalculates offer numbers and term-adjusted APR when the user changes the Term dropdown.
function PR_LandFinanceDialog:onChangeTerm()
    self:refreshDialog()
end

-- Closes the property financing dialog without purchasing.
function PR_LandFinanceDialog:onClickCancel()
    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRLandFinanceDialog")
    end
end

-- Validates cash and borrowing capacity, then prompts final confirmation to finance the farmland parcel.
function PR_LandFinanceDialog:onClickApplyLoan()
    local _, termMonths, downPct, downPayment, pointsPct, pointsFee, loanAmount, apr, monthlyPayment = self:getCurrentSelection()
    local farm = g_farmManager and g_farmManager:getFarmById(self.farmId)
    local availableCash = (farm and farm.money) or 0
    local totalCashRequired = downPayment + pointsFee

    if availableCash < totalCashRequired then
        InfoDialog.show(string.format("Loan Denied, need %s cash (down payment + origination fee)!", PR_FinanceUI.formatMoney(totalCashRequired)))
        return
    end

    local state = PR_FinanceCore and PR_FinanceCore.getOrCreateFarmState and PR_FinanceCore.getOrCreateFarmState(self.farmId) or nil
    if state ~= nil and PR_LoanEngine ~= nil and PR_LoanEngine.getBorrowingCapacity ~= nil and loanAmount > 0 then
        if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
            PR_NetWorthCalc.recalculate(self.farmId)
        end
        local maxBorrow = PR_LoanEngine.getBorrowingCapacity(state, "land", self.landValue)
        if loanAmount > maxBorrow then
            InfoDialog.show(string.format("Loan Denied, exceeds borrowing limit (%s)!", PR_FinanceUI.formatMoney(maxBorrow)))
            return
        end
    end

    local landId = self.farmland and self.farmland.id or nil
    local fmt = PR_FinanceUI.formatMoney

    self._pendingLoanApplication = {
        farmland = self.farmland,
        farmlandId = landId,
        farmId = self.farmId,
        landValue = self.landValue,
        termMonths = termMonths,
        downPct = downPct,
        downPayment = downPayment,
        pointsPct = pointsPct,
        pointsFee = pointsFee,
        loanAmount = loanAmount,
        apr = apr,
        monthlyPayment = monthlyPayment
    }

    local landText = landId ~= nil and string.format("Farmland #%s", tostring(landId)) or "Farmland"
    local confirmText = string.format(
        "Confirm Property Loan\n\nAccept loan for %s?\n\nLand Value: %s\nDown Payment (%d%%): %s\nOrigination Fee (%.1f%%): %s\nLoan Amount: %s\nAPR: %.2f%%\nMonthly Payment: %s (%d mos)\n\nAmount Due Today: %s\nNote: Selling within 12 months incurs a 12%% early payoff penalty\n(dropping 1%% per month held).",
        landText,
        fmt(self.landValue),
        math.floor(downPct * 100 + 0.5),
        fmt(downPayment),
        pointsPct * 100,
        fmt(pointsFee),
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

-- Submits the land loan request to the server after confirmation.
function PR_LandFinanceDialog:onConfirmLoanApplication(accepted)
    local pending = self._pendingLoanApplication
    self._pendingLoanApplication = nil

    if not accepted or pending == nil then
        print("[PR_Finance LAND] Loan confirmation cancelled or missing pending data")
        return
    end

    local farm = g_farmManager and g_farmManager:getFarmById(pending.farmId)
    local availableCash = (farm and farm.money) or 0
    local totalCashRequired = pending.downPayment + (pending.pointsFee or 0)
    if availableCash < totalCashRequired then
        print(string.format("[PR_Finance LAND] Client blocked: cash=%d < required=%d (farmId=%s)", availableCash, totalCashRequired, tostring(pending.farmId)))
        InfoDialog.show("Loan Denied, insufficient funds!")
        return
    end

    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRLandFinanceDialog")
    end

    print(string.format("[PR_Finance LAND] Client sending land loan request: farmId=%s landId=%s loan=%d down=%d fee=%d term=%d",
        tostring(pending.farmId), tostring(pending.farmlandId), pending.loanAmount or 0, pending.downPayment or 0, pending.pointsFee or 0, pending.termMonths or 0))

    PR_FinanceUI.requestLandLoan(
        pending.farmId,
        pending.farmlandId,
        pending.loanAmount,
        pending.downPayment,
        pending.termMonths
    )

    if PR_FinanceUI.menuFrame and PR_FinanceUI.menuFrame.refreshDisplay then
        PR_FinanceUI.menuFrame:refreshDisplay()
    end
end
