PR_LoanEngine = {}

PR_LoanEngine.MIN_CREDIT_SCORE = 300
PR_LoanEngine.MAX_CREDIT_SCORE = 850
PR_LoanEngine.DEFAULT_CREDIT_SCORE = 680

PR_LoanEngine.ORIGINATION_POINTS_PCT = 0.02       -- Fallback 2% upfront origination fee
PR_LoanEngine.EARLY_SALE_PENALTY_MONTHS = 12      -- 12-month sliding penalty window
PR_LoanEngine.EARLY_SALE_PENALTY_START_PCT = 0.12 -- Starts at 12% in month 0 and drops 1% per month elapsed

PR_LoanEngine.LATE_FEE_AMOUNT = 35
PR_LoanEngine.PERMANENT_DAMAGE_STREAK = 2
PR_LoanEngine.PERMANENT_DAMAGE_SCORE_CAP = 620
PR_LoanEngine.REPAIR_ON_TIME_MONTHS_REQUIRED = 6

-- Credit tiers: minScore -> rateOffset relative to Fair (640-699), maxDebtToAssetRatio, personalLoanCap
PR_LoanEngine.CREDIT_TIERS = {
    { minScore = 760, label = "Excellent", rateOffset = -0.020, maxLeverage = 0.85, personalCap = 500000 },
    { minScore = 700, label = "Good",      rateOffset = -0.010, maxLeverage = 0.75, personalCap = 300000 },
    { minScore = 640, label = "Fair",      rateOffset =  0.000, maxLeverage = 0.65, personalCap = 175000 },
    { minScore = 580, label = "Subprime",  rateOffset =  0.020, maxLeverage = 0.50, personalCap = 85000  },
    { minScore = 300, label = "Poor",      rateOffset =  0.045, maxLeverage = 0.35, personalCap = 35000  }
}

-- Allowed term lengths (in months) per category
PR_LoanEngine.ALLOWED_TERMS = {
    personal  = { 6, 12, 24, 36, 48, 60 },
    vehicle   = { 6, 12, 24, 36, 48, 60, 72 },
    equipment = { 6, 12, 24, 36, 48, 60, 72 },
    land      = { 12, 24, 36, 48, 60, 120, 180, 240, 300, 360 }
}

-- Computes healthy vs. delinquent loan ratios across a farm's active loans.
local function getLoanStandingRatios(state)
    local loans = (state and state.loans) or {}
    local total = #loans
    if total <= 0 then
        return 1.0, 0.0, 0, 0
    end

    local goodCount = 0
    local badCount = 0
    for _, l in ipairs(loans) do
        local missed = tonumber(l and l.consecutiveMissedPayments) or 0
        if missed == 0 then
            goodCount = goodCount + 1
        elseif missed >= 2 then
            badCount = badCount + 1
        end
    end

    return goodCount / total, badCount / total, goodCount, badCount
end

-- Returns the catch-up amount needed to bring a past-due loan current.
function PR_LoanEngine.getCatchUpAmount(loan)
    if loan == nil then
        return 0
    end
    local pastDueAmt = math.max(0, math.floor(tonumber(loan.pastDueAmount or 0) or 0))
    local balance = math.max(0, math.floor(tonumber(loan.balance or 0) or 0))
    if pastDueAmt > 0 then
        return math.min(balance, pastDueAmt)
    end
    if loan.isPastDue == true then
        return math.min(balance, math.max(0, math.floor(tonumber(loan.monthlyPayment or 0) or 0)))
    end
    return 0
end

-- Records per-loan on-time payment progress (at most once per period) and repairs overall credit proportionally to loan standing.
function PR_LoanEngine.recordOnTimeCreditProgress(state, loan, wasOnTime, isPayoff, currentPeriod)
    if state == nil then
        return
    end

    local period = tonumber(currentPeriod) or ((g_currentMission and g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1)
    local streakIncrementedThisCycle = false

    if loan ~= nil then
        loan.consecutiveMissedPayments = 0
        if wasOnTime and loan.lastOnTimeStreakPeriod ~= period then
            loan.lastOnTimeStreakPeriod = period
            loan.onTimeStreak = (loan.onTimeStreak or 0) + 1
            streakIncrementedThisCycle = true
        end
    end

    local score = state.creditScore or PR_LoanEngine.DEFAULT_CREDIT_SCORE or 680
    local goodRatio = select(1, getLoanStandingRatios(state))
    local loanStreak = (loan and loan.onTimeStreak) or (state.onTimeStreak or 0)
    local delta = 0

    if wasOnTime and streakIncrementedThisCycle then
        if loanStreak >= (PR_LoanEngine.REPAIR_ON_TIME_MONTHS_REQUIRED or 6) then
            local baseGain = isPayoff and 8 or 4
            delta = math.max(1, math.floor((baseGain * math.max(0.25, goodRatio)) + 0.5))
        elseif isPayoff then
            delta = math.max(1, math.floor((2 * math.max(0.25, goodRatio)) + 0.5))
        end
    elseif isPayoff then
        delta = 1
    end

    state.creditScore = PR_LoanEngine.clampCreditScore(score + delta, state)
end

-- Returns the configured origination fee percentage from PR_FinanceSettings.xml (default 2%).
function PR_LoanEngine.getOriginationFeePct()
    local s = PR_FinanceCore and PR_FinanceCore.settings
    if s ~= nil and type(s.originationFeePct) == "number" and s.originationFeePct >= 0 then
        return s.originationFeePct
    end
    return PR_LoanEngine.ORIGINATION_POINTS_PCT or 0.02
end

-- Clamps a credit score within the valid [300, 850] range.
function PR_LoanEngine.clampCreditScore(score, state)
    local clamped = math.max(PR_LoanEngine.MIN_CREDIT_SCORE, math.min(PR_LoanEngine.MAX_CREDIT_SCORE, math.floor(score or PR_LoanEngine.DEFAULT_CREDIT_SCORE)))
    if state ~= nil and state.permanentCreditDamage == true then
        local cap = PR_LoanEngine.PERMANENT_DAMAGE_SCORE_CAP or 620
        clamped = math.min(clamped, cap)
    end
    return clamped
end

-- Resolves the credit tier table matching the given credit score.
function PR_LoanEngine.getCreditTier(creditScore)
    local score = PR_LoanEngine.clampCreditScore(creditScore)
    for _, tier in ipairs(PR_LoanEngine.CREDIT_TIERS) do
        if score >= tier.minScore then
            return tier
        end
    end
    return PR_LoanEngine.CREDIT_TIERS[#PR_LoanEngine.CREDIT_TIERS]
end

-- Returns the term-length APR adjustment (shorter terms earn rate discounts; longer terms carry a modest spread).
function PR_LoanEngine.getTermRateAdjustment(termMonths)
    local m = math.floor(tonumber(termMonths) or 24)
    local s = (PR_FinanceCore and PR_FinanceCore.settings) or {}

    if m <= 6 then
        return s.termMod6 ~= nil and s.termMod6 or -0.015
    elseif m <= 12 then
        return s.termMod12 ~= nil and s.termMod12 or -0.0075
    elseif m <= 24 then
        return s.termMod24 ~= nil and s.termMod24 or 0.000
    elseif m <= 36 then
        return s.termMod36 ~= nil and s.termMod36 or 0.0075
    elseif m <= 48 then
        return s.termMod48 ~= nil and s.termMod48 or 0.010
    elseif m <= 60 then
        return s.termMod60 ~= nil and s.termMod60 or 0.015
    elseif m <= 72 then
        return s.termMod72 ~= nil and s.termMod72 or 0.020
    else
        return s.termModLong ~= nil and s.termModLong or 0.025
    end
end

-- Computes the effective annual interest rate using category base rate (New vs. Used), credit tier offset, and term modifier.
function PR_LoanEngine.getAnnualRateForCategory(creditScore, category, termMonths, isUsed)
    local s = (PR_FinanceCore and PR_FinanceCore.settings) or {}
    local tier = PR_LoanEngine.getCreditTier(creditScore)
    local baseRate = s.baseInterestRate or 0.06

    if category == "land" then
        baseRate = s.landBaseRate or 0.055
    elseif category == "vehicle" or category == "equipment" then
        if isUsed == true then
            baseRate = s.usedVehicleBaseRate or 0.085
        else
            baseRate = s.newVehicleBaseRate or 0.065
        end
    elseif category == "personal" then
        baseRate = s.personalBaseRate or 0.110
    end

    local termAdj = PR_LoanEngine.getTermRateAdjustment(termMonths or 24)
    local creditAdj = tier.rateOffset or 0
    return math.max(0.01, baseRate + termAdj + creditAdj)
end

-- Checks whether the requested term length (in months) is allowed for the loan category.
function PR_LoanEngine.isTermValid(category, termMonths)
    local terms = PR_LoanEngine.ALLOWED_TERMS[category]
    if terms == nil then
        return false
    end
    for _, allowed in ipairs(terms) do
        if allowed == termMonths then
            return true
        end
    end
    return false
end

-- Calculates the standard fixed monthly amortization payment for a given principal, annual rate, and term.
function PR_LoanEngine.calculateMonthlyPayment(principal, annualRate, termMonths)
    if principal <= 0 or termMonths <= 0 then
        return 0
    end

    local monthlyRate = (annualRate or 0) / 12
    if monthlyRate <= 0 then
        return math.ceil(principal / termMonths)
    end

    local factor = math.pow(1 + monthlyRate, termMonths)
    local payment = principal * (monthlyRate * factor) / (factor - 1)
    return math.ceil(payment)
end

-- Sums the remaining principal balance across all active loans for a farm.
function PR_LoanEngine.getTotalLiabilities(state)
    if state == nil or state.loans == nil then
        return 0
    end

    local total = 0
    for _, loan in ipairs(state.loans) do
        total = total + (loan.balance or 0)
    end
    return total
end

-- Sums remaining principal balance for a specific loan category (e.g. "personal").
function PR_LoanEngine.getCategoryLiabilities(state, category)
    if state == nil or state.loans == nil then
        return 0
    end

    local total = 0
    for _, loan in ipairs(state.loans) do
        if loan.category == category then
            total = total + (loan.balance or 0)
        end
    end
    return total
end

-- Returns the maximum additional principal a farm can borrow for a category given its net worth, LTV limits, and credit tier.
function PR_LoanEngine.getBorrowingCapacity(state, category, collateralValue)
    if state == nil then
        return 0
    end

    local s = (PR_FinanceCore and PR_FinanceCore.settings) or {}
    local tier = PR_LoanEngine.getCreditTier(state.creditScore)
    local currentDebt = PR_LoanEngine.getTotalLiabilities(state)

    if category == "personal" then
        local cap = math.min(tier.personalCap or 500000, s.maxPersonalLoan or 500000)
        local personalDebt = 0
        for _, loan in ipairs(state.loans or {}) do
            if loan.category == "personal" and loan.label ~= "Starting Farm Loan" then
                personalDebt = personalDebt + (loan.balance or 0)
            end
        end
        local netWorthRoom = math.max(0, ((state.netWorth and state.netWorth.netWorth) or 0) * 0.25)
        local effectiveCap = math.max(cap, math.min(s.maxPersonalLoan or 500000, netWorthRoom))
        return math.max(0, effectiveCap - personalDebt)
    end

    local totalAssets = (state.netWorth and state.netWorth.totalAssets or 0) + (collateralValue or 0)
    local maxTotalDebt = totalAssets * tier.maxLeverage
    local leverageRoom = math.max(0, maxTotalDebt - currentDebt)

    if collateralValue ~= nil and collateralValue > 0 then
        local ltvCap = collateralValue
        if category == "land" and type(s.maxLandLTV) == "number" then
            ltvCap = math.floor(collateralValue * s.maxLandLTV)
        elseif (category == "vehicle" or category == "equipment") and type(s.maxEquipmentLTV) == "number" then
            ltvCap = math.floor(collateralValue * s.maxEquipmentLTV)
        end
        return math.min(collateralValue, math.max(ltvCap, leverageRoom))
    end

    return leverageRoom
end

-- Validates and creates a new loan on the server, deducting origination points and recording ledger entries.
function PR_LoanEngine.createLoan(farmId, category, principal, termMonths, label, collateralValue, creditCash, farmlandId, downPayment, isUsed)
    if not g_currentMission:getIsServer() then
        return nil, "server_only"
    end

    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    local farm = g_farmManager:getFarmById(farmId)
    if state == nil or farm == nil then
        return nil, "invalid_farm"
    end

    principal = math.floor(principal or 0)
    if principal <= 0 then
        return nil, "invalid_amount"
    end

    if not PR_LoanEngine.isTermValid(category, termMonths) then
        return nil, "invalid_term"
    end

    local capacity = PR_LoanEngine.getBorrowingCapacity(state, category, collateralValue)
    if principal > capacity then
        return nil, "exceeds_capacity"
    end

    local feePct = PR_LoanEngine.getOriginationFeePct()
    local pointsFee = math.floor(principal * feePct + 0.5)
    if not creditCash and (farm.money or 0) < pointsFee then
        return nil, "insufficient_funds_for_points"
    end

    local annualRate = PR_LoanEngine.getAnnualRateForCategory(state.creditScore, category, termMonths, isUsed)
    local monthlyPayment = PR_LoanEngine.calculateMonthlyPayment(principal, annualRate, termMonths)
    local currentPeriod = (g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1

    local loanId = state.nextLoanId
    state.nextLoanId = loanId + 1

    local loan = PR_FinanceCore.createLoanRecord(
        loanId,
        category,
        principal,
        annualRate,
        termMonths,
        termMonths,
        principal,
        monthlyPayment,
        currentPeriod + 1,
        label,
        farmlandId,
        nil,
        downPayment or 0,
        pointsFee
    )

    table.insert(state.loans, loan)

    if creditCash then
        local netDisbursement = math.max(0, principal - pointsFee)
        if netDisbursement > 0 then
            g_currentMission:addMoney(netDisbursement, farmId, MoneyType.LOAN, true)
        end
    elseif pointsFee > 0 then
        g_currentMission:addMoney(-pointsFee, farmId, MoneyType.LOAN, true)
    end

    state.netWorth.totalLiabilities = PR_LoanEngine.getTotalLiabilities(state)
    return loan, nil
end

-- Converts any existing vanilla farm.loan into a tracked personal loan once per farm.
function PR_LoanEngine.migrateStartingLoanIfNeeded(farmId)
    if not g_currentMission:getIsServer() then
        return false
    end

    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    local farm = g_farmManager:getFarmById(farmId)
    if state == nil or farm == nil or state.migratedStartingLoan then
        return false
    end

    local vanillaLoan = math.floor(farm.loan or 0)
    if vanillaLoan > 0 then
        local defaultTerm = 36
        local annualRate = PR_LoanEngine.getAnnualRateForCategory(state.creditScore, "personal", defaultTerm, false)
        local monthlyPayment = PR_LoanEngine.calculateMonthlyPayment(vanillaLoan, annualRate, defaultTerm)
        local currentPeriod = (g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1

        local loanId = state.nextLoanId
        state.nextLoanId = loanId + 1

        local migratedLoan = PR_FinanceCore.createLoanRecord(
            loanId,
            "personal",
            vanillaLoan,
            annualRate,
            defaultTerm,
            defaultTerm,
            vanillaLoan,
            monthlyPayment,
            currentPeriod + 1,
            "Starting Farm Loan"
        )

        table.insert(state.loans, migratedLoan)
        farm.loan = 0
        state.netWorth.totalLiabilities = PR_LoanEngine.getTotalLiabilities(state)
    end

    state.migratedStartingLoan = true
    return true
end

-- Finds the array index and loan table for a given loan ID in a farm's active loan list.
function PR_LoanEngine.findLoanIndex(state, loanId)
    if state == nil or state.loans == nil then
        return nil, nil
    end

    for i, loan in ipairs(state.loans) do
        if loan.id == loanId then
            return i, loan
        end
    end
    return nil, nil
end

-- Processes a scheduled installment, early/on-time manual installment, catch-up, or extra principal payment on the server.
function PR_LoanEngine.makePayment(farmId, loanId, amount, isScheduledInstallment, isManualInstallment, isCatchUpPayment)
    if not g_currentMission:getIsServer() then
        return false, "server_only"
    end

    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    local farm = g_farmManager:getFarmById(farmId)
    if state == nil or farm == nil then
        return false, "invalid_farm"
    end

    local idx, loan = PR_LoanEngine.findLoanIndex(state, loanId)
    if loan == nil then
        return false, "loan_not_found"
    end

    local currentPeriod = (g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1
    local currentDuePeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or (currentPeriod + 1)
    local cycleAlreadyPaid = (tonumber(loan.lastPaidDuePeriod) == currentDuePeriod)
    local wasPastDue = (loan.isPastDue == true) or ((tonumber(loan.pastDueAmount or 0) or 0) > 0)
    local catchUpAmt = PR_LoanEngine.getCatchUpAmount(loan)

    if wasPastDue and isCatchUpPayment ~= true then
        return false, "account_past_due"
    end

    local isInstallmentPayment = (isScheduledInstallment == true or isManualInstallment == true) and (not cycleAlreadyPaid)
    local monthlyInterest = math.floor((loan.balance * ((loan.annualRate or 0) / 12)) + 0.5)

    local totalPayoff
    if isCatchUpPayment == true and catchUpAmt > 0 then
        totalPayoff = catchUpAmt
    else
        totalPayoff = loan.balance + (isInstallmentPayment and monthlyInterest or 0)
    end

    local payment
    if isCatchUpPayment == true and catchUpAmt > 0 then
        payment = catchUpAmt
    elseif amount ~= nil then
        payment = math.floor(amount)
    else
        payment = math.min(loan.monthlyPayment or 0, totalPayoff)
    end

    if payment <= 0 then
        return false, "invalid_amount"
    end

    payment = math.min(payment, totalPayoff)
    if (farm.money or 0) < payment then
        return false, "insufficient_funds"
    end

    g_currentMission:addMoney(-payment, farmId, MoneyType.LOAN, true)

    local interestPaid = isInstallmentPayment and math.min(payment, monthlyInterest) or 0
    local principalPaid = math.max(0, payment - interestPaid)
    loan.balance = math.max(0, loan.balance - principalPaid)

    local entryKind = "principal"
    local entryNote = "Principal payment"
    if isCatchUpPayment == true then
        entryKind = "catchup"
        entryNote = "Past-due catch-up payment"
    elseif isInstallmentPayment then
        if isScheduledInstallment then
            entryKind = "autopay"
            entryNote = "Installment payment (auto)"
        else
            entryKind = "installment_manual"
            entryNote = "Installment Payment (manual)"
        end
        loan.lastInstallmentPeriod = currentPeriod
        loan.lastPaidDuePeriod = currentDuePeriod
    end

    loan.ledger = loan.ledger or {}
    table.insert(loan.ledger, {
        period = currentPeriod,
        kind = entryKind,
        amount = -payment,
        note = entryNote
    })

    local clearedPastDue = false
    if isCatchUpPayment == true or payment >= catchUpAmt then
        loan.pastDueAmount = math.max(0, (loan.pastDueAmount or 0) - payment)
        if loan.pastDueAmount <= 0 or loan.balance <= 0 then
            loan.pastDueAmount = 0
            loan.isPastDue = false
            loan.lastMissedPeriod = nil
            loan.lastPastDueWarningPeriod = nil
            clearedPastDue = wasPastDue
        end
    else
        loan.pastDueAmount = math.max(0, (loan.pastDueAmount or 0) - payment)
    end

    if clearedPastDue then
        local nextCycle = math.max(currentPeriod + 1, currentDuePeriod + 1)
        loan.nextDuePeriod = nextCycle
        loan.nextDueDay = nextCycle
    else
        local coversInstallment = (loan.balance == 0) or (isInstallmentPayment and payment >= (loan.monthlyPayment or 0))
        if coversInstallment then
            loan.remainingMonths = math.max(0, (loan.remainingMonths or 1) - 1)
            local advancedDue = math.max(currentPeriod + 1, currentDuePeriod + 1)
            loan.nextDuePeriod = advancedDue
            loan.nextDueDay = advancedDue
        end
    end

    local stillPastDue = (loan.isPastDue == true) or ((loan.pastDueAmount or 0) > 0)
    if not stillPastDue then
        local onTime = (not wasPastDue) or (isScheduledInstallment == true) or (isManualInstallment == true)
        PR_LoanEngine.recordOnTimeCreditProgress(state, loan, onTime, loan.balance <= 0, currentPeriod)
    end

    if loan.balance <= 0 then
        table.remove(state.loans, idx)
    end

    state.netWorth.totalLiabilities = PR_LoanEngine.getTotalLiabilities(state)
    return true, nil
end

-- Evaluates due installments once the due date has passed (next day after due date = late) and stacks each missed period.
function PR_LoanEngine.processPeriodTick(farmId, currentPeriod)
    if g_currentMission == nil or g_currentMission.getIsServer == nil or not g_currentMission:getIsServer() then
        return
    end

    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil or state.loans == nil or #state.loans == 0 then
        return
    end

    local period = math.floor(tonumber(currentPeriod) or 0)
    if period <= 0 then
        return
    end

    state.lastProcessedPeriod = period

    local env = g_currentMission.environment
    local daysPerPeriod = math.max(1, (env and env.daysPerPeriod) or 1)
    local currentDayInPeriod = math.max(1, math.floor((env and env.currentDayInPeriod) or 1))
    local totalDay = ((period - 1) * daysPerPeriod) + currentDayInPeriod
    local lateFee = PR_LoanEngine.LATE_FEE_AMOUNT or 35

    for i = #state.loans, 1, -1 do
        local loan = state.loans[i]
        if loan ~= nil then
            local duePeriod = tonumber(loan.nextDuePeriod or loan.nextDueDay) or (period + 1)
            local dueTotalDay = ((duePeriod - 1) * daysPerPeriod) + 1
            local lastMissed = tonumber(loan.lastMissedPeriod)
            local alreadyCountedThisPeriod = (lastMissed == period)
            local isPastDueNow = (totalDay > dueTotalDay) or (loan.isPastDue == true and not alreadyCountedThisPeriod)

            if isPastDueNow and not alreadyCountedThisPeriod then
                local paid = false
                if state.autoPayEnabled and loan.isPastDue ~= true then
                    paid = PR_LoanEngine.makePayment(farmId, loan.id, nil, true, false, false)
                end

                if paid then
                    loan.nextDuePeriod = period + 1
                    loan.nextDueDay = period + 1
                    loan.isPastDue = false
                    loan.pastDueAmount = 0
                    loan.lastMissedPeriod = nil
                    loan.lastPastDueWarningPeriod = nil
                else
                    local dueAmt = math.min(math.max(0, loan.balance or 0), math.max(0, loan.monthlyPayment or 0))
                    local interest = math.floor(((loan.balance or 0) * ((loan.annualRate or 0) / 12)) + 0.5)
                    local penaltyTotal = interest + lateFee

                    loan.isPastDue = true
                    loan.lastMissedPeriod = period
                    loan.lastOnTimeStreakPeriod = nil
                    loan.balance = (loan.balance or 0) + penaltyTotal
                    loan.pastDueAmount = math.min(loan.balance, (loan.pastDueAmount or 0) + dueAmt + penaltyTotal)

                    loan.onTimeStreak = 0
                    loan.consecutiveMissedPayments = (loan.consecutiveMissedPayments or 0) + 1
                    local loanMissedCount = loan.consecutiveMissedPayments
                    local affectsCredit = (loanMissedCount >= 2)

                    if affectsCredit then
                        if loanMissedCount >= (PR_LoanEngine.PERMANENT_DAMAGE_STREAK or 2) then
                            state.permanentCreditDamage = true
                        end

                        local badRatio = select(2, getLoanStandingRatios(state))
                        local rawPenalty = 8 + (4 * math.max(1, loanMissedCount))
                        local scaledPenalty = math.max(2, math.floor((rawPenalty * math.max(0.25, badRatio)) + 0.5))
                        state.creditScore = PR_LoanEngine.clampCreditScore((state.creditScore or 680) - scaledPenalty, state)
                    end

                    local ledgerNote = affectsCredit
                        and string.format("Late interest + $%d fee (credit score affected)", lateFee)
                        or string.format("Late interest + $%d fee", lateFee)

                    loan.ledger = loan.ledger or {}
                    table.insert(loan.ledger, {
                        period = period,
                        kind = "late_fee",
                        amount = -penaltyTotal,
                        note = ledgerNote
                    })

                    if loan.lastPastDueWarningPeriod ~= period then
                        loan.lastPastDueWarningPeriod = period
                        table.insert(loan.ledger, {
                            period = period,
                            kind = "past_due_warning",
                            amount = -(loan.pastDueAmount or 0),
                            note = "Past Due Warning: Account is past due and could negatively affect your credit score. Please make a payment today."
                        })
                    end

                    if loan.nextDuePeriod == nil or loan.nextDuePeriod <= 0 then
                        loan.nextDuePeriod = duePeriod
                        loan.nextDueDay = duePeriod
                    end
                end
            end
        end
    end

    state.netWorth.totalLiabilities = PR_LoanEngine.getTotalLiabilities(state)
end

-- Pays off any active land loan and applies the sliding 12-month early-sale penalty when farmland is sold.
function PR_LoanEngine.onFarmlandSold(farmlandId, oldFarmId, sellPrice)
    if g_currentMission == nil or g_currentMission.getIsServer == nil or not g_currentMission:getIsServer() then
        return
    end

    local landId = tonumber(farmlandId)
    print(string.format("[PR_Finance LAND] onFarmlandSold called: landId=%s oldFarmId=%s sellPrice=%s", tostring(farmlandId), tostring(oldFarmId), tostring(sellPrice)))

    if landId == nil or landId <= 0 then
        return
    end

    for farmId, state in pairs(PR_FinanceCore.farmStates or {}) do
        if state ~= nil and state.loans ~= nil then
            local removedAny = false
            for i = #state.loans, 1, -1 do
                local loan = state.loans[i]
                if loan ~= nil and tonumber(loan.farmlandId) == landId then
                    local payoffAmt = math.max(0, math.floor(loan.balance or 0))
                    local monthsElapsed = math.max(0, (loan.termMonths or 0) - (loan.remainingMonths or 0))
                    local penaltyWindow = PR_LoanEngine.EARLY_SALE_PENALTY_MONTHS or 12
                    local penaltyPct = 0

                    if monthsElapsed < penaltyWindow then
                        penaltyPct = math.max(0, (penaltyWindow - monthsElapsed) * 0.01)
                    end

                    local penaltyAmt = math.floor(payoffAmt * penaltyPct)
                    local totalDeduction = payoffAmt + penaltyAmt
                    local creditFarmId = (oldFarmId and tonumber(oldFarmId) and tonumber(oldFarmId) > 0) and tonumber(oldFarmId) or farmId

                    print(string.format("[PR_Finance LAND] Settling loan #%s for landId=%d: payoff=%d penaltyPct=%.2f penalty=%d totalDeduct=%d",
                        tostring(loan.id), landId, payoffAmt, penaltyPct * 100, penaltyAmt, totalDeduction))

                    if totalDeduction > 0 and g_currentMission and g_currentMission.addMoney then
                        g_currentMission:addMoney(-totalDeduction, creditFarmId, MoneyType.LOAN, true)
                    end

                    if penaltyAmt > 0 and g_currentMission and g_currentMission.addIngameNotification then
                        g_currentMission:addIngameNotification(
                            FSBaseMission.INGAME_NOTIFICATION_INFO,
                            string.format("Early land sale penalty (%d%%): -%s", math.floor(penaltyPct * 100 + 0.5), PR_FinanceUI.formatMoney(penaltyAmt))
                        )
                    end

                    table.remove(state.loans, i)
                    removedAny = true
                end
            end

            if removedAny then
                state.netWorth.totalLiabilities = PR_LoanEngine.getTotalLiabilities(state)
                if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
                    PR_NetWorthCalc.recalculate(farmId)
                end
                if PR_FinanceNet ~= nil and PR_FinanceNet.broadcastFarmState ~= nil then
                    PR_FinanceNet.broadcastFarmState(farmId)
                end
            end
        end
    end
end