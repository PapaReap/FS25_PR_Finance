PR_PersonalFinanceDialog = {}
local PR_PersonalFinanceDialog_mt = Class(PR_PersonalFinanceDialog, MessageDialog)

PR_PersonalFinanceDialog.CONTROLS = {
    "txtDialogTitle",
    "txtCreditCapacity",
    "optAmount",
    "optTerm",
    "txtPrincipalValue",
    "lblOriginationFee",
    "txtOriginationFee",
    "txtNetDisbursed",
    "txtRemainingCap",
    "txtAprValue",
    "txtMonthlyPayment",
    "btnApplyLoan",
    "btnCancel"
}

PR_PersonalFinanceDialog.MONTH_TERMS = {
    { months = 6,  label = "6 MONTHS" },
    { months = 12, label = "12 MONTHS" },
    { months = 24, label = "24 MONTHS" },
    { months = 36, label = "36 MONTHS" },
    { months = 48, label = "48 MONTHS" },
    { months = 60, label = "60 MONTHS" }
}

PR_PersonalFinanceDialog.AMOUNT_PRESETS = {
    5000, 10000, 15000, 25000, 50000, 75000,
    100000, 150000, 200000, 250000, 300000, 400000, 500000
}

-- Constructs a new PR_PersonalFinanceDialog instance with default loan amount and term selections.
function PR_PersonalFinanceDialog.new(target, custom_mt)
    local self = MessageDialog.new(target, custom_mt or PR_PersonalFinanceDialog_mt)
    self.farmId = 1
    self.maxCapacity = 0
    self.amountSteps = {}
    self.termEntries = PR_PersonalFinanceDialog.MONTH_TERMS
    self.amountIdx = 1
    self.termIdx = 4 -- Default 36 MONTHS
    return self
end

-- Registers named XML GUI controls on dialog creation.
function PR_PersonalFinanceDialog:onCreate()
    if self.registerControls ~= nil then
        self:registerControls(PR_PersonalFinanceDialog.CONTROLS)
    end
end

-- Initializes layout, refreshes credit capacity and dropdowns, and sets initial focus when opened.
function PR_PersonalFinanceDialog:onOpen()
    PR_PersonalFinanceDialog:superClass().onOpen(self)
    if self.updateAbsolutePosition ~= nil then
        self:updateAbsolutePosition()
    end
    self:setFarmData(self.farmId)
    if FocusManager ~= nil then
        local target = self.optAmount or self.btnApplyLoan
        if target ~= nil then
            FocusManager:setFocus(target)
        end
    end
end

-- Ensures the mouse cursor remains visible when closing the dialog.
function PR_PersonalFinanceDialog:onClose()
    PR_PersonalFinanceDialog:superClass().onClose(self)
    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(true)
    end
end

-- Populates available personal credit capacity and builds valid loan amount steps for the farm.
function PR_PersonalFinanceDialog:setFarmData(farmId)
    self.farmId = farmId or PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore and PR_FinanceCore.getOrCreateFarmState and PR_FinanceCore.getOrCreateFarmState(self.farmId) or nil

    if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
        PR_NetWorthCalc.recalculate(self.farmId)
    end

    local cap = 0
    if state ~= nil and PR_LoanEngine ~= nil and PR_LoanEngine.getBorrowingCapacity ~= nil then
        cap = math.floor(PR_LoanEngine.getBorrowingCapacity(state, "personal", 0) or 0)
    end
    self.maxCapacity = math.max(0, cap)

    self.amountSteps = {}
    for _, preset in ipairs(PR_PersonalFinanceDialog.AMOUNT_PRESETS) do
        if preset <= self.maxCapacity then
            table.insert(self.amountSteps, preset)
        end
    end

    if self.maxCapacity > 0 and (#self.amountSteps == 0 or self.amountSteps[#self.amountSteps] ~= self.maxCapacity) then
        table.insert(self.amountSteps, self.maxCapacity)
    end

    if #self.amountSteps == 0 then
        table.insert(self.amountSteps, 0)
    end

    self.termEntries = PR_PersonalFinanceDialog.MONTH_TERMS
    self.termIdx = 4 -- 36 MONTHS
    self.amountIdx = 1
    for i, amt in ipairs(self.amountSteps) do
        if amt <= 50000 and amt > 0 then
            self.amountIdx = i
        end
    end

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

-- Rebuilds the Loan Amount and Term MultiTextOption lists based on the farm's credit limit.
function PR_PersonalFinanceDialog:rebuildSelectors()
    local fmt = PR_FinanceUI.formatMoney

    if self.optAmount ~= nil and self.optAmount.setTexts ~= nil then
        local amountTexts = {}
        for _, amt in ipairs(self.amountSteps) do
            if amt == self.maxCapacity and amt > 0 then
                table.insert(amountTexts, string.format("%s (Max)", fmt(amt)))
            else
                table.insert(amountTexts, fmt(amt))
            end
        end
        pcall(self.optAmount.setTexts, self.optAmount, amountTexts)
        setOptionStateSafe(self.optAmount, self.amountIdx)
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

-- Synchronizes internal amount and term indices from the UI option controls.
function PR_PersonalFinanceDialog:syncIndicesFromControls()
    if self.optAmount ~= nil then
        local idx = (self.optAmount.getState ~= nil and self.optAmount:getState()) or self.optAmount.state
        if type(idx) == "number" and idx >= 1 and idx <= #self.amountSteps then
            self.amountIdx = idx
        end
    end
    if self.optTerm ~= nil then
        local idx = (self.optTerm.getState ~= nil and self.optTerm:getState()) or self.optTerm.state
        if type(idx) == "number" and idx >= 1 and idx <= #self.termEntries then
            self.termIdx = idx
        end
    end
end

-- Computes principal, origination fee, net cash disbursed, remaining credit, term-scaled APR, and monthly payment.
function PR_PersonalFinanceDialog:getCurrentSelection()
    self:syncIndicesFromControls()
    local entry = self.termEntries[self.termIdx] or { months = 36, label = "36 MONTHS" }
    local termMonths = entry.months
    local principal = math.max(0, math.floor(self.amountSteps[self.amountIdx] or 0))

    local feePct = (PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02
    local feeAmt = math.floor(principal * feePct + 0.5)
    local netDisbursed = math.max(0, principal - feeAmt)
    local remainingCap = math.max(0, self.maxCapacity - principal)

    local state = PR_FinanceCore.getOrCreateFarmState(self.farmId)
    local creditScore = (state and state.creditScore) or 680
    local apr = (PR_LoanEngine and PR_LoanEngine.getAnnualRateForCategory and PR_LoanEngine.getAnnualRateForCategory(creditScore, "personal", termMonths, false)) or 0.11
    local monthlyPayment = (PR_LoanEngine and PR_LoanEngine.calculateMonthlyPayment and PR_LoanEngine.calculateMonthlyPayment(principal, apr, termMonths)) or 0

    return entry, termMonths, principal, feePct, feeAmt, netDisbursed, remainingCap, apr, monthlyPayment
end

-- Safely updates the text label of a GUI Text element.
local function setTextSafe(ctrl, text)
    if ctrl ~= nil and ctrl.setText ~= nil then
        ctrl:setText(text)
    end
end

-- Refreshes all summary values displayed inside the personal loan dialog.
function PR_PersonalFinanceDialog:refreshDialog()
    local fmt = PR_FinanceUI.formatMoney
    local _, _, principal, feePct, feeAmt, netDisbursed, remainingCap, apr, monthlyPayment = self:getCurrentSelection()

    local state = PR_FinanceCore.getOrCreateFarmState(self.farmId)
    local score = (state and state.creditScore) or 680
    local tier = (PR_LoanEngine and PR_LoanEngine.getCreditTier and PR_LoanEngine.getCreditTier(score)) or { label = "Fair" }

    setTextSafe(self.txtCreditCapacity, string.format("Credit Score: %d (%s)  |  Available Limit: %s", score, tier.label, fmt(self.maxCapacity)))
    setTextSafe(self.txtPrincipalValue, fmt(principal))
    setTextSafe(self.lblOriginationFee, string.format("Origination Fee (%.1f%% Deducted)", feePct * 100))
    setTextSafe(self.txtOriginationFee, fmt(feeAmt))
    setTextSafe(self.txtNetDisbursed, fmt(netDisbursed))
    setTextSafe(self.txtRemainingCap, fmt(remainingCap))
    setTextSafe(self.txtAprValue, string.format("%.2f%%", apr * 100))
    setTextSafe(self.txtMonthlyPayment, fmt(monthlyPayment))
end

-- Recalculates loan offer figures when the user changes the Loan Amount dropdown.
function PR_PersonalFinanceDialog:onChangeAmount()
    self:refreshDialog()
end

-- Recalculates loan offer figures and term-adjusted APR when the user changes the Term dropdown.
function PR_PersonalFinanceDialog:onChangeTerm()
    self:refreshDialog()
end

-- Closes the personal loan dialog without borrowing.
function PR_PersonalFinanceDialog:onClickCancel()
    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRPersonalFinanceDialog")
    end
end

-- Validates personal credit capacity and prompts final confirmation before disbursing cash.
function PR_PersonalFinanceDialog:onClickApplyLoan()
    local _, termMonths, principal, feePct, feeAmt, netDisbursed, _, apr, monthlyPayment = self:getCurrentSelection()

    if self.maxCapacity <= 0 or principal <= 0 then
        InfoDialog.show("Loan Denied, no personal borrowing capacity available!")
        return
    end

    if principal > self.maxCapacity then
        InfoDialog.show(string.format("Loan Denied, exceeds personal borrowing limit (%s)!", PR_FinanceUI.formatMoney(self.maxCapacity)))
        return
    end

    local fmt = PR_FinanceUI.formatMoney
    self._pendingApplication = {
        farmId = self.farmId,
        principal = principal,
        termMonths = termMonths,
        feePct = feePct,
        feeAmt = feeAmt,
        netDisbursed = netDisbursed,
        apr = apr,
        monthlyPayment = monthlyPayment
    }

    local confirmText = string.format(
        "Confirm Personal Loan\n\nRequested Principal: %s\nOrigination Fee (%.1f%%): %s\nNet Cash Disbursed Today: %s\nAPR: %.2f%%\nMonthly Payment: %s (%d mos)\n\nUpfront Cash Required: $0 (fee deducted from loan proceeds)",
        fmt(principal),
        feePct * 100,
        fmt(feeAmt),
        fmt(netDisbursed),
        apr * 100,
        fmt(monthlyPayment),
        termMonths
    )

    if YesNoDialog ~= nil and YesNoDialog.show ~= nil then
        YesNoDialog.show(self.onConfirmLoanApplication, self, confirmText, "Loan Approved")
    else
        self:onConfirmLoanApplication(true)
    end
end

-- Submits the approved personal loan request to the server and refreshes the finance frame.
function PR_PersonalFinanceDialog:onConfirmLoanApplication(accepted)
    local pending = self._pendingApplication
    self._pendingApplication = nil

    if not accepted or pending == nil then
        print("[PR_Finance PERSONAL] Personal loan cancelled")
        return
    end

    if self.close ~= nil then
        self:close()
    elseif g_gui ~= nil then
        g_gui:closeDialogByName("PRPersonalFinanceDialog")
    end

    print(string.format("[PR_Finance PERSONAL] Submitting personal loan: farmId=%s principal=%d net=%d fee=%d term=%d",
        tostring(pending.farmId), pending.principal, pending.netDisbursed, pending.feeAmt, pending.termMonths))

    PR_FinanceUI.requestLoan(
        "personal",
        pending.principal,
        pending.termMonths,
        pending.principal,
        pending.farmId
    )

    if PR_FinanceUI.menuFrame ~= nil and PR_FinanceUI.menuFrame.refreshDisplay ~= nil then
        PR_FinanceUI.menuFrame:refreshDisplay()
    end
end
