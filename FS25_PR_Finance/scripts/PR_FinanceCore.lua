PR_Finance = {}
PR_Finance.MOD_NAME = g_currentModName or "FS25_PR_Finance"
PR_Finance.MOD_DIR = g_currentModDirectory or ""
PR_Finance.STATE_VERSION = 1

PR_FinanceCore = {}
PR_FinanceCore.farmStates = {}
PR_FinanceCore.settings = {
    autoPayDefault = false,
    originationFeePct = 0.02,
    baseInterestRate = 0.06,
    landBaseRate = 0.055,
    newVehicleBaseRate = 0.065,
    usedVehicleBaseRate = 0.085,
    personalBaseRate = 0.110,
    termMod6 = -0.015,
    termMod12 = -0.0075,
    termMod24 = 0.000,
    termMod36 = 0.0075,
    termMod48 = 0.010,
    termMod60 = 0.015,
    termMod72 = 0.020,
    termModLong = 0.025,
    defaultCreditScore = 680,
    maxPersonalLoan = 500000,
    maxLandLTV = 0.80,
    maxEquipmentLTV = 0.85
}
PR_FinanceCore.isInitialized = false

-- Creates a default in-memory financial state structure for a newly registered farm.
function PR_FinanceCore.createEmptyFarmState(farmId)
    return {
        farmId = farmId,
        migratedStartingLoan = false,
        creditScore = PR_FinanceCore.settings.defaultCreditScore or 680,
        autoPayEnabled = PR_FinanceCore.settings.autoPayDefault == true,
        consecutiveMissedPayments = 0,
        onTimeStreak = 0,
        permanentCreditDamage = false,
        nextLoanId = 1,
        loans = {},
        netWorth = {
            cash = 0,
            farmland = 0,
            buildings = 0,
            equipment = 0,
            livestock = 0,
            inventory = 0,
            totalAssets = 0,
            totalLiabilities = 0,
            netWorth = 0,
            lastUpdatedDay = 0
        }
    }
end

-- Builds a normalized loan table with opening loan documentation ledger entries.
function PR_FinanceCore.createLoanRecord(id, category, principal, annualRate, termMonths, remainingMonths, balance, monthlyPayment, dueDay, label, farmlandId, ledger, downPayment, originationFee, lastInstallmentPeriod, isPastDue, pastDueAmount, lastPaidDuePeriod, consecutiveMissedPayments, onTimeStreak)
    local entries = {}
    if type(ledger) == "table" then
        for _, entry in ipairs(ledger) do
            table.insert(entries, entry)
        end
    else
        local currentPeriod = (g_currentMission and g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1
        local principalAmt = math.floor(tonumber(principal) or 0)
        local ratePct = (tonumber(annualRate) or 0) * 100
        local termMos = math.floor(tonumber(termMonths) or 0)
        local downAmt = math.floor(tonumber(downPayment) or 0)
        local feeAmt = math.floor(tonumber(originationFee) or 0)
        local feePctDisplay = ((PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02) * 100

        table.insert(entries, {
            period = currentPeriod,
            kind = "loan_opened",
            amount = principalAmt,
            note = string.format("Loan Originated (%d mos @ %.2f%% APR)", termMos, ratePct)
        })

        if downAmt > 0 then
            table.insert(entries, {
                period = currentPeriod,
                kind = "down_payment",
                amount = -downAmt,
                note = "Down Payment"
            })
        end

        if feeAmt > 0 then
            table.insert(entries, {
                period = currentPeriod,
                kind = "origination_fee",
                amount = -feeAmt,
                note = string.format("Origination Fee (%.1f%%)", feePctDisplay)
            })
        end
    end

    return {
        id = id,
        category = category,
        principal = principal,
        annualRate = annualRate,
        termMonths = termMonths,
        remainingMonths = remainingMonths,
        balance = balance,
        monthlyPayment = monthlyPayment or 0,
        nextDueDay = dueDay or 0,
        nextDuePeriod = dueDay or 0,
        lastInstallmentPeriod = lastInstallmentPeriod,
        lastPaidDuePeriod = lastPaidDuePeriod,
        isPastDue = isPastDue == true,
        pastDueAmount = math.max(0, math.floor(tonumber(pastDueAmount or 0) or 0)),
        consecutiveMissedPayments = math.max(0, math.floor(tonumber(consecutiveMissedPayments or 0) or 0)),
        onTimeStreak = math.max(0, math.floor(tonumber(onTimeStreak or 0) or 0)),
        label = label or "",
        farmlandId = farmlandId ~= nil and tonumber(farmlandId) or nil,
        ledger = entries
    }
end

-- Retrieves or initializes the active financial state table for a valid playable farm ID.
function PR_FinanceCore.getOrCreateFarmState(farmId)
    if farmId == nil or farmId == FarmManager.SPECTATOR_FARM_ID or farmId <= 0 then
        return nil
    end

    local state = PR_FinanceCore.farmStates[farmId]
    if state == nil then
        state = PR_FinanceCore.createEmptyFarmState(farmId)
        PR_FinanceCore.farmStates[farmId] = state
    end
    return state
end

-- =========================================================================
-- Per-Save Settings & Savegame XML Persistence
-- =========================================================================

-- Returns the full file path to PR_FinanceSettings.xml inside the active savegame folder.
function PR_FinanceCore.getSettingsPath()
    if g_currentMission == nil or g_currentMission.missionInfo == nil or g_currentMission.missionInfo.savegameDirectory == nil then
        return nil
    end
    return g_currentMission.missionInfo.savegameDirectory .. "/PR_FinanceSettings.xml"
end

-- Loads per-save interest rates, origination fee, and limits from PR_FinanceSettings.xml, creating defaults if missing.
function PR_FinanceCore.loadOrCreateSettingsFile()
    if g_currentMission == nil or not g_currentMission:getIsServer() then
        return
    end

    local path = PR_FinanceCore.getSettingsPath()
    if path == nil then
        return
    end

    if fileExists(path) then
        local xmlFile = XMLFile.load("prFinanceSettingsLoad", path, "PR_FinanceSettings")
        if xmlFile ~= nil then
            PR_FinanceCore.settings.autoPayDefault = xmlFile:getBool("PR_FinanceSettings.autoPay#defaultEnabled", false)
            PR_FinanceCore.settings.originationFeePct = xmlFile:getFloat("PR_FinanceSettings.fees#originationFeePct", 0.02)
            PR_FinanceCore.settings.baseInterestRate = xmlFile:getFloat("PR_FinanceSettings.rates#baseInterestRate", 0.06)
            PR_FinanceCore.settings.landBaseRate = xmlFile:getFloat("PR_FinanceSettings.rates#landBaseRate", 0.055)
            PR_FinanceCore.settings.newVehicleBaseRate = xmlFile:getFloat("PR_FinanceSettings.rates#newVehicleBaseRate", 0.065)
            PR_FinanceCore.settings.usedVehicleBaseRate = xmlFile:getFloat("PR_FinanceSettings.rates#usedVehicleBaseRate", 0.085)
            PR_FinanceCore.settings.personalBaseRate = xmlFile:getFloat("PR_FinanceSettings.rates#personalBaseRate", 0.110)

            PR_FinanceCore.settings.termMod6 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months6", -0.015)
            PR_FinanceCore.settings.termMod12 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months12", -0.0075)
            PR_FinanceCore.settings.termMod24 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months24", 0.000)
            PR_FinanceCore.settings.termMod36 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months36", 0.0075)
            PR_FinanceCore.settings.termMod48 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months48", 0.010)
            PR_FinanceCore.settings.termMod60 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months60", 0.015)
            PR_FinanceCore.settings.termMod72 = xmlFile:getFloat("PR_FinanceSettings.termModifiers#months72", 0.020)
            PR_FinanceCore.settings.termModLong = xmlFile:getFloat("PR_FinanceSettings.termModifiers#monthsLong", 0.025)

            PR_FinanceCore.settings.defaultCreditScore = xmlFile:getInt("PR_FinanceSettings.credit#defaultScore", 680)
            PR_FinanceCore.settings.maxPersonalLoan = xmlFile:getFloat("PR_FinanceSettings.limits#maxPersonalLoan", 500000)
            PR_FinanceCore.settings.maxLandLTV = xmlFile:getFloat("PR_FinanceSettings.limits#maxLandLTV", 0.80)
            PR_FinanceCore.settings.maxEquipmentLTV = xmlFile:getFloat("PR_FinanceSettings.limits#maxEquipmentLTV", 0.85)
            xmlFile:delete()
        end
    else
        local xmlFile = XMLFile.create("prFinanceSettingsCreate", path, "PR_FinanceSettings")
        if xmlFile ~= nil then
            xmlFile:setInt("PR_FinanceSettings#version", PR_Finance.STATE_VERSION)
            xmlFile:setBool("PR_FinanceSettings.autoPay#defaultEnabled", PR_FinanceCore.settings.autoPayDefault)
            xmlFile:setFloat("PR_FinanceSettings.fees#originationFeePct", PR_FinanceCore.settings.originationFeePct)
            xmlFile:setFloat("PR_FinanceSettings.rates#baseInterestRate", PR_FinanceCore.settings.baseInterestRate)
            xmlFile:setFloat("PR_FinanceSettings.rates#landBaseRate", PR_FinanceCore.settings.landBaseRate)
            xmlFile:setFloat("PR_FinanceSettings.rates#newVehicleBaseRate", PR_FinanceCore.settings.newVehicleBaseRate)
            xmlFile:setFloat("PR_FinanceSettings.rates#usedVehicleBaseRate", PR_FinanceCore.settings.usedVehicleBaseRate)
            xmlFile:setFloat("PR_FinanceSettings.rates#personalBaseRate", PR_FinanceCore.settings.personalBaseRate)

            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months6", PR_FinanceCore.settings.termMod6)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months12", PR_FinanceCore.settings.termMod12)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months24", PR_FinanceCore.settings.termMod24)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months36", PR_FinanceCore.settings.termMod36)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months48", PR_FinanceCore.settings.termMod48)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months60", PR_FinanceCore.settings.termMod60)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#months72", PR_FinanceCore.settings.termMod72)
            xmlFile:setFloat("PR_FinanceSettings.termModifiers#monthsLong", PR_FinanceCore.settings.termModLong)

            xmlFile:setInt("PR_FinanceSettings.credit#defaultScore", PR_FinanceCore.settings.defaultCreditScore)
            xmlFile:setFloat("PR_FinanceSettings.limits#maxPersonalLoan", PR_FinanceCore.settings.maxPersonalLoan)
            xmlFile:setFloat("PR_FinanceSettings.limits#maxLandLTV", PR_FinanceCore.settings.maxLandLTV)
            xmlFile:setFloat("PR_FinanceSettings.limits#maxEquipmentLTV", PR_FinanceCore.settings.maxEquipmentLTV)
            xmlFile:save()
            xmlFile:delete()
        end
    end
end

-- Returns the full file path to PR_Finance.xml inside the active savegame folder.
function PR_FinanceCore.getSavegamePath()
    if g_currentMission == nil or g_currentMission.missionInfo == nil or g_currentMission.missionInfo.savegameDirectory == nil then
        return nil
    end
    return g_currentMission.missionInfo.savegameDirectory .. "/PR_Finance.xml"
end

-- Saves all farms' credit scores, auto-pay settings, and active loans to PR_Finance.xml on the server.
function PR_FinanceCore.saveToXML()
    if not g_currentMission:getIsServer() then
        return
    end

    PR_FinanceCore.loadOrCreateSettingsFile()

    local path = PR_FinanceCore.getSavegamePath()
    if path == nil then
        return
    end

    local xmlFile = XMLFile.create("prFinanceSave", path, "PR_Finance")
    if xmlFile == nil then
        return
    end

    xmlFile:setInt("PR_Finance#version", PR_Finance.STATE_VERSION)

    local farmIndex = 0
    for farmId, state in pairs(PR_FinanceCore.farmStates) do
        if state ~= nil then
            local farmKey = string.format("PR_Finance.farms.farm(%d)", farmIndex)
            xmlFile:setInt(farmKey .. "#farmId", farmId)
            xmlFile:setBool(farmKey .. "#migratedStartingLoan", state.migratedStartingLoan == true)
            xmlFile:setInt(farmKey .. "#creditScore", state.creditScore or 680)
            xmlFile:setBool(farmKey .. "#autoPayEnabled", state.autoPayEnabled == true)
            xmlFile:setInt(farmKey .. "#consecutiveMissedPayments", state.consecutiveMissedPayments or 0)
            xmlFile:setInt(farmKey .. "#onTimeStreak", state.onTimeStreak or 0)
            xmlFile:setBool(farmKey .. "#permanentCreditDamage", state.permanentCreditDamage == true)
            xmlFile:setInt(farmKey .. "#nextLoanId", state.nextLoanId or 1)

            local loans = state.loans or {}
            for loanIdx, loan in ipairs(loans) do
                local loanKey = string.format("%s.loans.loan(%d)", farmKey, loanIdx - 1)
                local savedDue = tonumber(loan.nextDuePeriod or loan.nextDueDay) or 0
                xmlFile:setInt(loanKey .. "#id", loan.id or 0)
                xmlFile:setString(loanKey .. "#category", loan.category or "personal")
                xmlFile:setFloat(loanKey .. "#principal", loan.principal or 0)
                xmlFile:setFloat(loanKey .. "#annualRate", loan.annualRate or 0)
                xmlFile:setInt(loanKey .. "#termMonths", loan.termMonths or 0)
                xmlFile:setInt(loanKey .. "#remainingMonths", loan.remainingMonths or 0)
                xmlFile:setFloat(loanKey .. "#balance", loan.balance or 0)
                xmlFile:setFloat(loanKey .. "#monthlyPayment", loan.monthlyPayment or 0)
                xmlFile:setInt(loanKey .. "#nextDueDay", savedDue)
                xmlFile:setInt(loanKey .. "#lastInstallmentPeriod", loan.lastInstallmentPeriod or 0)
                xmlFile:setInt(loanKey .. "#lastPaidDuePeriod", loan.lastPaidDuePeriod or 0)
                xmlFile:setBool(loanKey .. "#isPastDue", loan.isPastDue == true)
                xmlFile:setFloat(loanKey .. "#pastDueAmount", loan.pastDueAmount or 0)
                xmlFile:setInt(loanKey .. "#consecutiveMissedPayments", loan.consecutiveMissedPayments or 0)
                xmlFile:setInt(loanKey .. "#onTimeStreak", loan.onTimeStreak or 0)
                xmlFile:setString(loanKey .. "#label", loan.label or "")
                xmlFile:setInt(loanKey .. "#farmlandId", loan.farmlandId or 0)

                local ledger = loan.ledger or {}
                for entryIdx, entry in ipairs(ledger) do
                    if entry ~= nil then
                        local entryKey = string.format("%s.ledger.entry(%d)", loanKey, entryIdx - 1)
                        xmlFile:setInt(entryKey .. "#period", entry.period or 1)
                        xmlFile:setString(entryKey .. "#kind", entry.kind or "entry")
                        xmlFile:setFloat(entryKey .. "#amount", entry.amount or 0)
                        xmlFile:setString(entryKey .. "#note", entry.note or "")
                    end
                end
            end

            farmIndex = farmIndex + 1
        end
    end

    xmlFile:save()
    xmlFile:delete()
end

-- Loads saved farm finance states and active loans from PR_Finance.xml on server startup.
function PR_FinanceCore.loadFromXML()
    if not g_currentMission:getIsServer() then
        return
    end

    local path = PR_FinanceCore.getSavegamePath()
    if path == nil or not fileExists(path) then
        return
    end

    local xmlFile = XMLFile.load("prFinanceLoad", path, "PR_Finance")
    if xmlFile == nil then
        return
    end

    PR_FinanceCore.farmStates = {}

    xmlFile:iterate("PR_Finance.farms.farm", function(_, farmKey)
        local farmId = xmlFile:getInt(farmKey .. "#farmId")
        if farmId ~= nil then
            local state = PR_FinanceCore.createEmptyFarmState(farmId)
            state.migratedStartingLoan = xmlFile:getBool(farmKey .. "#migratedStartingLoan") == true
            state.creditScore = xmlFile:getInt(farmKey .. "#creditScore") or 680
            state.autoPayEnabled = xmlFile:getBool(farmKey .. "#autoPayEnabled") == true
            state.consecutiveMissedPayments = xmlFile:getInt(farmKey .. "#consecutiveMissedPayments") or 0
            state.onTimeStreak = xmlFile:getInt(farmKey .. "#onTimeStreak") or 0
            state.permanentCreditDamage = xmlFile:getBool(farmKey .. "#permanentCreditDamage") == true
            state.nextLoanId = xmlFile:getInt(farmKey .. "#nextLoanId") or 1

            xmlFile:iterate(farmKey .. ".loans.loan", function(_, loanKey)
                local loadedLandId = xmlFile:getInt(loanKey .. "#farmlandId") or 0
                if loadedLandId <= 0 then
                    loadedLandId = nil
                end

                local loadedLastPeriod = xmlFile:getInt(loanKey .. "#lastInstallmentPeriod") or 0
                if loadedLastPeriod <= 0 then
                    loadedLastPeriod = nil
                end

                local loadedLastPaidDue = xmlFile:getInt(loanKey .. "#lastPaidDuePeriod") or 0
                if loadedLastPaidDue <= 0 then
                    loadedLastPaidDue = nil
                end

                local loadedDueDay = xmlFile:getInt(loanKey .. "#nextDueDay") or 0
                -- Backfill older save XML where installment was paid for loadedDueDay before lastPaidDuePeriod existed
                if loadedLastPaidDue == nil and loadedLastPeriod ~= nil and loadedDueDay > 0 and loadedLastPeriod >= loadedDueDay then
                    loadedLastPaidDue = loadedDueDay
                    loadedDueDay = loadedDueDay + 1
                end

                local loadedMissed = xmlFile:getInt(loanKey .. "#consecutiveMissedPayments") or 0
                local loadedOnTime = xmlFile:getInt(loanKey .. "#onTimeStreak") or 0

                local loadedLedger = {}
                xmlFile:iterate(loanKey .. ".ledger.entry", function(_, entryKey)
                    table.insert(loadedLedger, {
                        period = xmlFile:getInt(entryKey .. "#period") or 1,
                        kind = xmlFile:getString(entryKey .. "#kind") or "entry",
                        amount = xmlFile:getFloat(entryKey .. "#amount") or 0,
                        note = xmlFile:getString(entryKey .. "#note") or ""
                    })
                end)

                local loan = PR_FinanceCore.createLoanRecord(
                    xmlFile:getInt(loanKey .. "#id") or 0,
                    xmlFile:getString(loanKey .. "#category") or "personal",
                    xmlFile:getFloat(loanKey .. "#principal") or 0,
                    xmlFile:getFloat(loanKey .. "#annualRate") or 0,
                    xmlFile:getInt(loanKey .. "#termMonths") or 0,
                    xmlFile:getInt(loanKey .. "#remainingMonths") or 0,
                    xmlFile:getFloat(loanKey .. "#balance") or 0,
                    xmlFile:getFloat(loanKey .. "#monthlyPayment") or 0,
                    loadedDueDay,
                    xmlFile:getString(loanKey .. "#label") or "",
                    loadedLandId,
                    loadedLedger,
                    nil,
                    nil,
                    loadedLastPeriod,
                    xmlFile:getBool(loanKey .. "#isPastDue") == true,
                    xmlFile:getFloat(loanKey .. "#pastDueAmount") or 0,
                    loadedLastPaidDue,
                    loadedMissed,
                    loadedOnTime
                )
                table.insert(state.loans, loan)
            end)

            PR_FinanceCore.farmStates[farmId] = state
        end
    end)

    xmlFile:delete()
end

-- =========================================================================
-- Mission Lifecycle & Period Hooks
-- =========================================================================

-- Clears cached farm states when unloading or resetting a mission.
function PR_FinanceCore.reset()
    PR_FinanceCore.farmStates = {}
    PR_FinanceCore.isInitialized = false
end

-- Initializes mod state when a map begins loading.
function PR_FinanceCore:loadMap(name)
    PR_FinanceCore.reset()
    PR_FinanceCore.isInitialized = true
end

-- Unsubscribes message listeners and clears state on map unload.
function PR_FinanceCore:deleteMap()
    if g_messageCenter ~= nil then
        g_messageCenter:unsubscribeAll(PR_FinanceCore)
    end
    PR_FinanceCore.reset()
end

-- Returns all active farms from g_farmManager across single-player and multiplayer sessions.
function PR_FinanceCore.getAllFarms()
    if g_farmManager == nil then
        return {}
    end
    if g_farmManager.getFarms ~= nil then
        return g_farmManager:getFarms() or {}
    end
    return g_farmManager.farms or {}
end

-- Installs UI hooks on all peers and loads settings, savegame XML, and period listeners on the server.
function PR_FinanceCore.onMissionLoaded()
    if PR_FinanceCore.loadOrCreateSettingsFile ~= nil then
        PR_FinanceCore.loadOrCreateSettingsFile()
    end

    if PR_FinanceUI ~= nil and PR_FinanceUI.installShopAndLoanHooks ~= nil then
        PR_FinanceUI.installShopAndLoanHooks()
    end

    if g_currentMission ~= nil and g_currentMission:getIsServer() then
        PR_FinanceCore.loadFromXML()

        for _, farm in pairs(PR_FinanceCore.getAllFarms()) do
            if farm ~= nil and farm.farmId ~= FarmManager.SPECTATOR_FARM_ID and farm.farmId > 0 then
                local state = PR_FinanceCore.getOrCreateFarmState(farm.farmId)
                if state ~= nil and not state.migratedStartingLoan and PR_FinanceCore.migrateStartingLoanIfNeeded ~= nil then
                    PR_FinanceCore.migrateStartingLoanIfNeeded(farm.farmId)
                end
                if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
                    PR_NetWorthCalc.recalculate(farm.farmId)
                end
            end
        end

        if g_messageCenter ~= nil and MessageType ~= nil then
            if MessageType.PERIOD_CHANGED ~= nil then
                g_messageCenter:subscribe(MessageType.PERIOD_CHANGED, PR_FinanceCore.onPeriodChanged, PR_FinanceCore)
            end
        end
    end
end

-- Processes monthly loan installments, recalculates net worth, and broadcasts state on period rollover.
function PR_FinanceCore.onPeriodChanged()
    if not g_currentMission:getIsServer() then
        return
    end

    local currentPeriod = (g_currentMission.environment and g_currentMission.environment.currentPeriod) or 1
    for _, farm in pairs(PR_FinanceCore.getAllFarms()) do
        if farm ~= nil and farm.farmId ~= FarmManager.SPECTATOR_FARM_ID and farm.farmId > 0 then
            if PR_LoanEngine ~= nil and PR_LoanEngine.processPeriodTick ~= nil then
                PR_LoanEngine.processPeriodTick(farm.farmId, currentPeriod)
            end
            if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
                PR_NetWorthCalc.recalculate(farm.farmId)
            end
            if PR_FinanceNet ~= nil and PR_FinanceNet.broadcastFarmState ~= nil then
                PR_FinanceNet.broadcastFarmState(farm.farmId)
            end
        end
    end
end

-- Migrates any vanilla starting farm loans into PapaReap Finance personal loans once per farm.
function PR_FinanceCore.migrateAllStartingLoans()
    if g_currentMission == nil or not g_currentMission:getIsServer() then
        return
    end

    for _, farm in pairs(PR_FinanceCore.getAllFarms()) do
        if farm ~= nil and farm.farmId ~= FarmManager.SPECTATOR_FARM_ID and farm.farmId > 0 then
            PR_FinanceCore.getOrCreateFarmState(farm.farmId)
            if PR_LoanEngine ~= nil and PR_LoanEngine.migrateStartingLoanIfNeeded ~= nil then
                PR_LoanEngine.migrateStartingLoanIfNeeded(farm.farmId)
            end
            if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
                PR_NetWorthCalc.recalculate(farm.farmId)
            end
        end
    end
end

-- Detects farmland resale (ownership reverting to 0/spectator) and settles active land loans.
function PR_FinanceCore.onFarmlandStateChanged(landId, farmId)
    if g_currentMission == nil or g_currentMission.getIsServer == nil or not g_currentMission:getIsServer() then
        return
    end

    local numericLandId = tonumber(landId)
    print(string.format("[PR_Finance LAND] onFarmlandStateChanged: landId=%s newFarmId=%s", tostring(landId), tostring(farmId)))

    if numericLandId == nil or numericLandId <= 0 then
        return
    end

    local specId = (FarmManager and FarmManager.SPECTATOR_FARM_ID) or 0
    local isUnownedNow = (farmId == nil or farmId == 0 or farmId == specId)

    if isUnownedNow and PR_LoanEngine ~= nil and PR_LoanEngine.onFarmlandSold ~= nil then
        local sellPrice = 0
        if g_farmlandManager ~= nil and g_farmlandManager.farmlands ~= nil then
            local landObj = g_farmlandManager.farmlands[numericLandId]
            if landObj ~= nil then
                if type(landObj.getPrice) == "function" then
                    local ok, p = pcall(landObj.getPrice, landObj)
                    if ok and type(p) == "number" then
                        sellPrice = p
                    end
                end
                if sellPrice <= 0 then
                    sellPrice = landObj.price or landObj.fieldPrice or 0
                end
            end
        end
        PR_LoanEngine.onFarmlandSold(numericLandId, nil, sellPrice)
    end
end

if FarmlandManager ~= nil and FarmlandManager.setLandOwnership ~= nil then
    FarmlandManager.setLandOwnership = Utils.appendedFunction(FarmlandManager.setLandOwnership, function(self, landId, farmId)
        PR_FinanceCore.onFarmlandStateChanged(landId, farmId)
    end)
end

BaseMission.loadMapFinished = Utils.appendedFunction(BaseMission.loadMapFinished, PR_FinanceCore.onMissionLoaded)
Mission00.onStartMission = Utils.appendedFunction(Mission00.onStartMission, PR_FinanceCore.migrateAllStartingLoans)
FSBaseMission.saveSavegame = Utils.appendedFunction(FSBaseMission.saveSavegame, PR_FinanceCore.saveToXML)
addModEventListener(PR_FinanceCore)