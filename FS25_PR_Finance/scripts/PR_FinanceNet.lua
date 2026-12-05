PR_FinanceNet = {}

PR_FinanceNet.ACTION_REQUEST_LOAN = 1
PR_FinanceNet.ACTION_MAKE_PAYMENT = 2
PR_FinanceNet.ACTION_SET_AUTOPAY = 3
PR_FinanceNet.ACTION_REFRESH_NET_WORTH = 4

-- Client -> Server action event
PR_FinanceActionEvent = {}
local PR_FinanceActionEvent_mt = Class(PR_FinanceActionEvent, Event)

InitEventClass(PR_FinanceActionEvent, "PR_FinanceActionEvent")

-- Creates an uninitialized PR_FinanceActionEvent instance for deserialization.
function PR_FinanceActionEvent.emptyNew()
    return Event.new(PR_FinanceActionEvent_mt)
end

-- Constructs a new client-to-server action event with payload parameters.
function PR_FinanceActionEvent.new(actionType, farmId, paramA, paramB, paramC, label)
    local self = PR_FinanceActionEvent.emptyNew()
    self.actionType = actionType or 0
    self.farmId = farmId or 1
    self.paramA = paramA or 0
    self.paramB = paramB or 0
    self.paramC = paramC or 0
    self.label = label or ""
    return self
end

-- Deserializes action parameters from the network stream and executes the action handler.
function PR_FinanceActionEvent:readStream(streamId, connection)
    self.actionType = streamReadUInt8(streamId)
    self.farmId = streamReadInt32(streamId)
    self.paramA = streamReadFloat32(streamId)
    self.paramB = streamReadInt32(streamId)
    self.paramC = streamReadFloat32(streamId)
    self.label = streamReadString(streamId) or ""
    self:run(connection)
end

-- Serializes action parameters onto the network stream.
function PR_FinanceActionEvent:writeStream(streamId, connection)
    streamWriteUInt8(streamId, self.actionType)
    streamWriteInt32(streamId, self.farmId)
    streamWriteFloat32(streamId, self.paramA)
    streamWriteInt32(streamId, self.paramB)
    streamWriteFloat32(streamId, self.paramC)
    streamWriteString(streamId, self.label or "")
end

-- Executes authoritative server-side loan creation, down-payment/fee deductions, land transfer, and state sync.
function PR_FinanceActionEvent:run(connection)
    if not g_currentMission:getIsServer() then
        return
    end

    local state = PR_FinanceCore.getOrCreateFarmState(self.farmId)
    if state == nil then
        print(string.format("[PR_Finance LAND] Server aborted: no farm state for farmId=%s", tostring(self.farmId)))
        return
    end

    if self.actionType == PR_FinanceNet.ACTION_REQUEST_LOAN then
        local rawLabel = self.label or ""
        local category = rawLabel ~= "" and rawLabel or "personal"
        local farmlandId = nil
        local downPayment = 0
        local collateralValue = self.paramC or 0
        local isUsed = false
        local customTitle = ""

        local prefix, landStr, downStr = string.match(rawLabel, "^(land):(%d+):(%d+)$")
        if prefix == "land" and landStr ~= nil then
            category = "land"
            farmlandId = tonumber(landStr)
            downPayment = tonumber(downStr) or 0
            collateralValue = (self.paramA or 0) + downPayment
        else
            local p2, l2 = string.match(rawLabel, "^(land):(%d+)$")
            if p2 == "land" and l2 ~= nil then
                category = "land"
                farmlandId = tonumber(l2)
            else
                -- Format for vehicle/equipment: "shop:vehicle:0:4250:Landini REX 4 GT"
                local sp, shopCat, usedFlag, shopDown, itemTitle = string.match(rawLabel, "^(shop):([^:]+):(%d+):(%d+):(.*)$")
                if sp == "shop" and shopCat ~= nil then
                    category = shopCat
                    isUsed = (tonumber(usedFlag) == 1)
                    downPayment = tonumber(shopDown) or 0
                    collateralValue = (self.paramA or 0) + downPayment
                    customTitle = itemTitle or ""
                end
            end
        end

        print(string.format("[PR_Finance LAND] Server received loan request: action=%s farmId=%s cat=%s landId=%s principal=%s down=%s term=%s used=%s",
            tostring(self.actionType), tostring(self.farmId), tostring(category), tostring(farmlandId), tostring(self.paramA), tostring(downPayment), tostring(self.paramB), tostring(isUsed)))

        if category == "land" and farmlandId ~= nil and farmlandId > 0 then
            local farm = g_farmManager and g_farmManager:getFarmById(self.farmId)
            local pointsPct = (PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02
            local pointsFee = math.floor((self.paramA or 0) * pointsPct + 0.5)
            local totalCashNeeded = downPayment + pointsFee

            if farm == nil or (farm.money or 0) < totalCashNeeded then
                print(string.format("[PR_Finance LAND] Server denied land purchase: farm=%s money=%s needed=%d",
                    tostring(farm), tostring(farm and farm.money), totalCashNeeded))
                return
            end

            local createdLoan = nil
            if (self.paramA or 0) > 0 then
                createdLoan = PR_LoanEngine.createLoan(self.farmId, "land", self.paramA, self.paramB, "", collateralValue, false, farmlandId, downPayment, false)
                if createdLoan == nil then
                    print(string.format("[PR_Finance LAND] Server createLoan returned nil for farmId=%s landId=%d", tostring(self.farmId), farmlandId))
                    return
                end
            end

            if downPayment > 0 and g_currentMission and g_currentMission.addMoney then
                g_currentMission:addMoney(-downPayment, self.farmId, MoneyType.PROPERTY_INCOME, true)
            end

            if g_farmlandManager ~= nil and g_farmlandManager.setLandOwnership ~= nil then
                g_farmlandManager:setLandOwnership(farmlandId, self.farmId)

                local landObj = g_farmlandManager.farmlands and g_farmlandManager.farmlands[farmlandId]
                print(string.format("[PR_Finance LAND] Server setLandOwnership called: landId=%d targetFarmId=%s newOwnerFarmId=%s",
                    farmlandId, tostring(self.farmId), tostring(landObj and landObj.farmId)))
            else
                print("[PR_Finance LAND] Server ERROR: g_farmlandManager or setLandOwnership missing")
            end
        else
            local creditCash = (category == "personal")
            local pointsPct = (PR_LoanEngine and PR_LoanEngine.getOriginationFeePct and PR_LoanEngine.getOriginationFeePct()) or 0.02
            local pointsFee = math.floor((self.paramA or 0) * pointsPct + 0.5)
            local farm = g_farmManager and g_farmManager:getFarmById(self.farmId)

            if not creditCash and farm ~= nil and (farm.money or 0) < (downPayment + pointsFee) then
                print(string.format("[PR_Finance DEALER] Server denied shop finance: farmId=%s cash=%s needed=%d",
                    tostring(self.farmId), tostring(farm.money), downPayment + pointsFee))
                return
            end

            -- Deduct the agreed down payment once on the server for financed vehicles/equipment
            if not creditCash and downPayment > 0 and g_currentMission and g_currentMission.addMoney then
                g_currentMission:addMoney(-downPayment, self.farmId, MoneyType.SHOP_VEHICLE_BUY, true)
            end

            local createdLoan, err = PR_LoanEngine.createLoan(
                self.farmId,
                category,
                self.paramA,
                self.paramB,
                customTitle,
                collateralValue,
                creditCash,
                farmlandId,
                downPayment,
                isUsed
            )
            print(string.format("[PR_Finance DEALER] Server loan result: farmId=%s cat=%s principal=%s down=%s term=%s used=%s created=%s err=%s",
                tostring(self.farmId), tostring(category), tostring(self.paramA), tostring(downPayment), tostring(self.paramB),
                tostring(isUsed), tostring(createdLoan ~= nil), tostring(err)))
        end

        PR_NetWorthCalc.recalculate(self.farmId)
        PR_FinanceNet.broadcastFarmState(self.farmId)

	elseif self.actionType == PR_FinanceNet.ACTION_MAKE_PAYMENT then
        local amount = self.paramA > 0 and self.paramA or nil
        local isManualInstallment = (self.paramC == 1 or self.paramC == 3)
        local isCatchUpPayment = (self.paramC == 2 or self.paramC == 3)
        PR_LoanEngine.makePayment(self.farmId, self.paramB, amount, false, isManualInstallment, isCatchUpPayment)
        PR_NetWorthCalc.recalculate(self.farmId)
        PR_FinanceNet.broadcastFarmState(self.farmId)

    elseif self.actionType == PR_FinanceNet.ACTION_SET_AUTOPAY then
        state.autoPayEnabled = (self.paramB == 1)
        PR_FinanceNet.broadcastFarmState(self.farmId)

    elseif self.actionType == PR_FinanceNet.ACTION_REFRESH_NET_WORTH then
        PR_NetWorthCalc.recalculate(self.farmId)
        PR_FinanceNet.sendFarmStateToClient(self.farmId, connection)
    end
end

-- Server -> Client compact state sync event
PR_FinanceStateEvent = {}
local PR_FinanceStateEvent_mt = Class(PR_FinanceStateEvent, Event)

InitEventClass(PR_FinanceStateEvent, "PR_FinanceStateEvent")

-- Creates an uninitialized PR_FinanceStateEvent instance for deserialization.
function PR_FinanceStateEvent.emptyNew()
    return Event.new(PR_FinanceStateEvent_mt)
end

-- Constructs a new server-to-client farm financial state sync event.
function PR_FinanceStateEvent.new(state)
    local self = PR_FinanceStateEvent.emptyNew()
    self.state = state
    return self
end

-- Deserializes a farm's net worth, loans, and ledger entries from the server and applies client updates.
function PR_FinanceStateEvent:readStream(streamId, connection)
    local farmId = streamReadInt32(streamId)
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil then
        return
    end

    state.migratedStartingLoan = streamReadBool(streamId)
    state.creditScore = streamReadInt16(streamId)
    state.autoPayEnabled = streamReadBool(streamId)
    state.consecutiveMissedPayments = streamReadInt16(streamId)
    state.onTimeStreak = streamReadInt16(streamId)
    state.permanentCreditDamage = streamReadBool(streamId)
    state.nextLoanId = streamReadInt32(streamId)

    local nw = state.netWorth or {}
    nw.cash = streamReadFloat32(streamId)
    nw.farmland = streamReadFloat32(streamId)
    nw.buildings = streamReadFloat32(streamId)
    nw.equipment = streamReadFloat32(streamId)
    nw.livestock = streamReadFloat32(streamId)
    nw.inventory = streamReadFloat32(streamId)
    nw.totalAssets = streamReadFloat32(streamId)
    nw.totalLiabilities = streamReadFloat32(streamId)
    nw.netWorth = streamReadFloat32(streamId)
    nw.lastUpdatedDay = streamReadInt32(streamId)
    state.netWorth = nw

    local loanCount = streamReadUInt16(streamId)
    state.loans = {}
    for i = 1, loanCount do
        local id = streamReadInt32(streamId)
        local category = streamReadString(streamId) or "personal"
        local principal = streamReadFloat32(streamId)
        local annualRate = streamReadFloat32(streamId)
        local termMonths = streamReadInt16(streamId)
        local remainingMonths = streamReadInt16(streamId)
        local balance = streamReadFloat32(streamId)
        local monthlyPayment = streamReadFloat32(streamId)
        local dueDay = streamReadInt32(streamId)
        local rawLastPeriod = streamReadInt32(streamId)
        local lastInstallmentPeriod = (rawLastPeriod and rawLastPeriod > 0) and rawLastPeriod or nil
        local rawLastPaidDue = streamReadInt32(streamId)
        local lastPaidDuePeriod = (rawLastPaidDue and rawLastPaidDue > 0) and rawLastPaidDue or nil
        local isPastDue = streamReadBool(streamId)
        local pastDueAmount = streamReadFloat32(streamId)
        local label = streamReadString(streamId) or ""
        local rawLandId = streamReadInt32(streamId)
        local farmlandId = (rawLandId and rawLandId > 0) and rawLandId or nil

        local ledgerCount = streamReadUInt16(streamId)
        local entries = {}
        for j = 1, ledgerCount do
            table.insert(entries, {
                period = streamReadInt32(streamId),
                kind = streamReadString(streamId) or "entry",
                amount = streamReadFloat32(streamId),
                note = streamReadString(streamId) or ""
            })
        end

        table.insert(state.loans, PR_FinanceCore.createLoanRecord(
            id, category, principal, annualRate, termMonths, remainingMonths, balance, monthlyPayment, dueDay, label, farmlandId, entries,
            nil, nil, lastInstallmentPeriod, isPastDue, pastDueAmount, nil, lastPaidDuePeriod
        ))
    end

    self.state = state
    self:run(connection)
end

-- Serializes a farm's net worth, loans, and ledger entries onto the network stream.
function PR_FinanceStateEvent:writeStream(streamId, connection)
    local state = self.state
    streamWriteInt32(streamId, state.farmId)
    streamWriteBool(streamId, state.migratedStartingLoan == true)
    streamWriteInt16(streamId, state.creditScore or 680)
    streamWriteBool(streamId, state.autoPayEnabled == true)
    streamWriteInt16(streamId, state.consecutiveMissedPayments or 0)
    streamWriteInt16(streamId, state.onTimeStreak or 0)
    streamWriteBool(streamId, state.permanentCreditDamage == true)
    streamWriteInt32(streamId, state.nextLoanId or 1)

    local nw = state.netWorth or {}
    streamWriteFloat32(streamId, nw.cash or 0)
    streamWriteFloat32(streamId, nw.farmland or 0)
    streamWriteFloat32(streamId, nw.buildings or 0)
    streamWriteFloat32(streamId, nw.equipment or 0)
    streamWriteFloat32(streamId, nw.livestock or 0)
    streamWriteFloat32(streamId, nw.inventory or 0)
    streamWriteFloat32(streamId, nw.totalAssets or 0)
    streamWriteFloat32(streamId, nw.totalLiabilities or 0)
    streamWriteFloat32(streamId, nw.netWorth or 0)
    streamWriteInt32(streamId, nw.lastUpdatedDay or 0)

    local loans = state.loans or {}
    streamWriteUInt16(streamId, #loans)
    for _, loan in ipairs(loans) do
        streamWriteInt32(streamId, loan.id or 0)
        streamWriteString(streamId, loan.category or "personal")
        streamWriteFloat32(streamId, loan.principal or 0)
        streamWriteFloat32(streamId, loan.annualRate or 0)
        streamWriteInt16(streamId, loan.termMonths or 0)
        streamWriteInt16(streamId, loan.remainingMonths or 0)
        streamWriteFloat32(streamId, loan.balance or 0)
        streamWriteFloat32(streamId, loan.monthlyPayment or 0)
        streamWriteInt32(streamId, loan.nextDuePeriod or loan.nextDueDay or 0)
        streamWriteInt32(streamId, loan.lastInstallmentPeriod or 0)
        streamWriteInt32(streamId, loan.lastPaidDuePeriod or 0)
        streamWriteBool(streamId, loan.isPastDue == true)
        streamWriteFloat32(streamId, loan.pastDueAmount or 0)
        streamWriteString(streamId, loan.label or "")
        streamWriteInt32(streamId, loan.farmlandId or 0)

        local entries = loan.ledger or {}
        streamWriteUInt16(streamId, #entries)
        for _, entry in ipairs(entries) do
            streamWriteInt32(streamId, entry.period or 0)
            streamWriteString(streamId, entry.kind or "entry")
            streamWriteFloat32(streamId, entry.amount or 0)
            streamWriteString(streamId, entry.note or "")
        end
    end
end

-- Applies client-side farmland ownership sync and refreshes the PapaReap Finance UI screen.
function PR_FinanceStateEvent:run(connection)
    local activeFarmId = PR_FinanceUI and PR_FinanceUI.getActiveFarmId and PR_FinanceUI.getActiveFarmId() or nil
    local state = self.state
    if state ~= nil and state.farmId ~= nil then
        local localState = PR_FinanceCore.getOrCreateFarmState(state.farmId)
        if localState ~= nil and g_farmlandManager ~= nil and g_farmlandManager.setLandOwnership ~= nil then
            for _, loan in ipairs(localState.loans or {}) do
                local landId = tonumber(loan.farmlandId)
                if landId ~= nil and landId > 0 then
                    local landObj = g_farmlandManager.farmlands and g_farmlandManager.farmlands[landId]
                    if landObj ~= nil and landObj.farmId ~= state.farmId then
                        g_farmlandManager:setLandOwnership(landId, state.farmId)
                    end
                end
            end
        end

        if activeFarmId == state.farmId then
            print(string.format("[PR_Finance LAND] Client received farm state sync: farmId=%s loans=%d", tostring(state.farmId), #(localState and localState.loans or {})))
            if PR_FinanceUI ~= nil and PR_FinanceUI.menuFrame ~= nil and PR_FinanceUI.menuFrame.refreshDisplay ~= nil then
                PR_FinanceUI.menuFrame:refreshDisplay()
            end
        end
    end
end

-- Sends a client action event to the server (or executes directly in single-player/host).
function PR_FinanceNet.sendAction(actionType, farmId, paramA, paramB, paramC, label)
    local event = PR_FinanceActionEvent.new(actionType, farmId, paramA, paramB, paramC, label)
    if g_currentMission:getIsServer() then
        event:run(nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(event)
    end
end

-- Sends the current farm financial state to a specific client connection.
function PR_FinanceNet.sendFarmStateToClient(farmId, connection)
    if not g_currentMission:getIsServer() or connection == nil then
        return
    end
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state ~= nil then
        connection:sendEvent(PR_FinanceStateEvent.new(state))
    end
end

-- Broadcasts the current farm financial state to all connected multiplayer clients.
function PR_FinanceNet.broadcastFarmState(farmId)
    if not g_currentMission:getIsServer() or g_server == nil then
        return
    end
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state ~= nil then
        print(string.format("[PR_Finance LAND] Server broadcasting farm state: farmId=%s loans=%d", tostring(farmId), #(state.loans or {})))
        g_server:broadcastEvent(PR_FinanceStateEvent.new(state))
    end
end
