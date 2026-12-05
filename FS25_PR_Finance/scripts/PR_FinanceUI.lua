PR_FinanceUI = {}

PR_FinanceUI.selectedTermMonths = {
    personal  = 36,
    vehicle   = 48,
    equipment = 48,
    land      = 120
}

-- =========================================================================
-- Core Helpers & Network Action Wrappers
-- =========================================================================

-- Formats a numeric dollar amount using the game's localized currency formatter with a plain fallback.
function PR_FinanceUI.formatMoney(amount)
    if g_i18n ~= nil and g_i18n.formatMoney ~= nil then
        return g_i18n:formatMoney(amount or 0, 0, true, true)
    end
    return string.format("$%d", math.floor(amount or 0))
end

-- Resolves the local player's active farm ID (defaults to 1 if unavailable).
function PR_FinanceUI.getActiveFarmId()
    if g_currentMission ~= nil and g_currentMission.player ~= nil and g_currentMission.player.farmId ~= nil then
        return g_currentMission.player.farmId
    end
    if g_farmManager ~= nil and g_farmManager.getFarmByUserId ~= nil and g_currentMission ~= nil and g_currentMission.playerUserId ~= nil then
        local farm = g_farmManager:getFarmByUserId(g_currentMission.playerUserId)
        if farm ~= nil then
            return farm.farmId
        end
    end
    return 1
end

-- Recalculates and returns a consolidated financial snapshot (credit score, assets, liabilities, loans) for the UI.
function PR_FinanceUI.getFinancialSummary(farmId)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore.getOrCreateFarmState(id)
    if state == nil then
        return nil
    end

    if PR_NetWorthCalc ~= nil and PR_NetWorthCalc.recalculate ~= nil then
        PR_NetWorthCalc.recalculate(id)
    end

    local nw = state.netWorth or {}
    local tier = PR_LoanEngine and PR_LoanEngine.getCreditTier(state.creditScore) or { label = "Good" }

    return {
        farmId = id,
        creditScore = state.creditScore,
        creditTierLabel = tier.label,
        autoPayEnabled = state.autoPayEnabled == true,
        activeLoanCount = #(state.loans or {}),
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
end

-- Sends a generic loan creation request (personal, vehicle, or equipment) to the server.
function PR_FinanceUI.requestLoan(category, principal, termMonths, collateralValue, farmId)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local cat = category or "personal"

    PR_FinanceNet.sendAction(
        PR_FinanceNet.ACTION_REQUEST_LOAN,
        id,
        principal or 0,
        termMonths or 36,
        collateralValue or principal or 0,
        cat
    )
end

-- Sends a farmland financing request with encoded landId and down payment to the server.
function PR_FinanceUI.requestLandLoan(farmId, farmlandId, loanAmount, downPayment, termMonths)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local landId = tonumber(farmlandId) or 0
    local encodedLabel = string.format("land:%d:%d", landId, math.floor(downPayment or 0))

    PR_FinanceNet.sendAction(
        PR_FinanceNet.ACTION_REQUEST_LOAN,
        id,
        loanAmount or 0,
        termMonths or 60,
        downPayment or 0,
        encodedLabel
    )
end


-- Sends a shop vehicle/equipment loan request formatted for PR_FinanceActionEvent.
function PR_FinanceUI.requestShopLoan(farmId, category, isUsed, loanAmount, downPayment, termMonths, itemTitle)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local cat = category or "vehicle"
    local usedNum = (isUsed == true) and 1 or 0
    local downNum = math.max(0, math.floor(tonumber(downPayment) or 0))
    local principalNum = math.max(0, math.floor(tonumber(loanAmount) or 0))
    local cleanTitle = tostring(itemTitle or ""):gsub(":", " ")
    local encodedLabel = string.format("shop:%s:%d:%d:%s", cat, usedNum, downNum, cleanTitle)

    PR_FinanceNet.sendAction(
        PR_FinanceNet.ACTION_REQUEST_LOAN,
        id,
        principalNum,
        termMonths or 36,
        principalNum + downNum,
        encodedLabel
    )
end

-- Sends a scheduled or extra principal payment request for a specific loan ID to the server.
function PR_FinanceUI.payLoan(loanId, amount, farmId, isManualInstallment, isCatchUpPayment)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local flag = 0
    if isManualInstallment == true and isCatchUpPayment == true then
        flag = 3
    elseif isCatchUpPayment == true then
        flag = 2
    elseif isManualInstallment == true then
        flag = 1
    end

    PR_FinanceNet.sendAction(
        PR_FinanceNet.ACTION_MAKE_PAYMENT,
        id,
        amount or 0,
        loanId or 0,
        flag,
        ""
    )
end

-- Sends a toggle request to enable or disable automatic monthly loan payments on the server.
function PR_FinanceUI.setAutoPay(enabled, farmId)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    PR_FinanceNet.sendAction(
        PR_FinanceNet.ACTION_SET_AUTOPAY,
        id,
        0,
        enabled and 1 or 0,
        0,
        ""
    )
end

-- Determines whether a store or dealer item should be categorized as a "vehicle" or "equipment".
local function resolveVehicleOrEquipmentCategory(item)
    if item == nil then
        return "equipment"
    end
    local catName = string.lower(tostring(item.categoryName or item.category or ""))
    local storeCat = item.storeItem and string.lower(tostring(item.storeItem.categoryName or "")) or ""
    local combined = catName .. " " .. storeCat

    if string.find(combined, "vehicle") ~= nil
        or string.find(combined, "tractor") ~= nil
        or string.find(combined, "harvester") ~= nil
        or string.find(combined, "truck") ~= nil
        or string.find(combined, "forklift") ~= nil
        or string.find(combined, "wheel") ~= nil then
        return "vehicle"
    end
    return "equipment"
end

-- =========================================================================
-- 1. Left-Rail InGameMenu Tab Registration
-- =========================================================================

-- Loads PR_FinanceFrame.xml and registers the PapaReap Finance tab in the InGameMenu left rail.
function PR_FinanceUI.registerInGameMenuPage()
    if PR_FinanceUI._menuPageRegistered or g_gui == nil then
        return
    end

    if PR_FinanceFrame == nil or type(PR_FinanceFrame.new) ~= "function" then
        return
    end

    local inGameMenu = g_gui.screenControllers[InGameMenu] or g_inGameMenu
    if inGameMenu == nil or inGameMenu.pagingElement == nil or inGameMenu.pageFrames == nil then
        return
    end

    local xmlPath = PR_Finance.MOD_DIR .. "gui/PR_FinanceFrame.xml"
    local frame = PR_FinanceFrame.new()
    if frame == nil then
        return
    end
    g_gui:loadGui(xmlPath, "PRFinanceFrame", frame, true)

    local pageName = "prFinanceFrame"
    if inGameMenu.controlIDs ~= nil then
        inGameMenu.controlIDs[pageName] = nil
    end

    inGameMenu[pageName] = frame
    inGameMenu.pagingElement:addElement(frame)
    if inGameMenu.exposeControlsAsFields ~= nil then
        inGameMenu:exposeControlsAsFields(pageName)
    end

    local position = math.max(1, #inGameMenu.pagingElement.elements - 1)

    for i = 1, #inGameMenu.pagingElement.elements do
        if inGameMenu.pagingElement.elements[i] == frame then
            table.remove(inGameMenu.pagingElement.elements, i)
            table.insert(inGameMenu.pagingElement.elements, position, frame)
            break
        end
    end

    if inGameMenu.pagingElement.pages ~= nil then
        for i = 1, #inGameMenu.pagingElement.pages do
            local page = inGameMenu.pagingElement.pages[i]
            if page ~= nil and page.element == frame then
                table.remove(inGameMenu.pagingElement.pages, i)
                table.insert(inGameMenu.pagingElement.pages, position, page)
                break
            end
        end
    end

    inGameMenu.pagingElement:updateAbsolutePosition()
    inGameMenu.pagingElement:updatePageMapping()
    inGameMenu:registerPage(frame, position, nil)

    local iconPath = Utils.getFilename("icon_prFinance.dds", PR_Finance.MOD_DIR)
    inGameMenu:addPageTab(frame, iconPath, GuiUtils.getUVs({ 0, 0, 1024, 1024 }))

    for i = 1, #inGameMenu.pageFrames do
        if inGameMenu.pageFrames[i] == frame then
            table.remove(inGameMenu.pageFrames, i)
            table.insert(inGameMenu.pageFrames, position, frame)
            break
        end
    end

    inGameMenu:rebuildTabList()

    PR_FinanceUI.menuFrame = frame
    PR_FinanceUI._menuPageRegistered = true
end

-- =========================================================================
-- 2. Loan Term & Amount Dialogs (Tab Screen, New Shop & Dealer Used Sales)
-- =========================================================================

-- Loads and displays the custom PRPersonalFinanceDialog for unsecured personal loans.
function PR_FinanceUI.showPersonalFinanceDialog(farmId)
    local id = farmId or PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore.getOrCreateFarmState(id)
    if state == nil or PR_LoanEngine == nil then
        return
    end

    if PR_FinanceUI._personalFinanceDialog == nil and g_gui ~= nil and PR_PersonalFinanceDialog ~= nil then
        local dialog = PR_PersonalFinanceDialog.new()
        g_gui:loadGui(PR_Finance.MOD_DIR .. "gui/PR_PersonalFinanceDialog.xml", "PRPersonalFinanceDialog", dialog)
        PR_FinanceUI._personalFinanceDialog = dialog
    end

    if PR_FinanceUI._personalFinanceDialog ~= nil and g_gui ~= nil then
        PR_FinanceUI._personalFinanceDialog:setFarmData(id)
        g_gui:showDialog("PRPersonalFinanceDialog")
    end
end

-- Opens the custom personal loan dialog (or legacy option dialog fallback).
function PR_FinanceUI.openLoanDialog(category, presetPrice, onConfirmPurchase)
    if category == "personal" and (presetPrice == nil or presetPrice <= 0) and PR_PersonalFinanceDialog ~= nil then
        PR_FinanceUI.showPersonalFinanceDialog(PR_FinanceUI.getActiveFarmId())
        return
    end

    local farmId = PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil or PR_LoanEngine == nil then
        return
    end

    local terms = PR_LoanEngine.ALLOWED_TERMS[category] or { 6, 12, 24, 36, 48, 60 }
    local termOptions = {}

    for _, m in ipairs(terms) do
        local annualRate = PR_LoanEngine.getAnnualRateForCategory(state.creditScore, category, m, false)
        local estPay = presetPrice > 0 and PR_LoanEngine.calculateMonthlyPayment(presetPrice, annualRate, m) or 0
        if presetPrice > 0 then
            table.insert(termOptions, string.format("%d Months (%.2f%% APR — %s/mo)", m, annualRate * 100, PR_FinanceUI.formatMoney(estPay)))
        else
            table.insert(termOptions, string.format("%d Months (%.2f%% APR)", m, annualRate * 100))
        end
    end

    OptionDialog.show(
        function(selectedIdx)
            if selectedIdx == nil or selectedIdx < 1 then
                return
            end
            local chosenTerm = terms[selectedIdx]
            PR_FinanceUI.selectedTermMonths[category] = chosenTerm

            if presetPrice > 0 then
                PR_FinanceUI.requestLoan(category, presetPrice, chosenTerm, presetPrice, farmId)
                if onConfirmPurchase ~= nil then
                    onConfirmPurchase(chosenTerm)
                end
            else
                local maxCap = PR_LoanEngine.getBorrowingCapacity(state, category, 0)
                TextInputDialog.show(
                    function(inputText, clickOk)
                        if not clickOk then
                            return
                        end
                        local amt = math.floor(tonumber(inputText) or 0)
                        if amt > 0 and amt <= maxCap then
                            PR_FinanceUI.requestLoan(category, amt, chosenTerm, amt, farmId)
                            if PR_FinanceUI.menuFrame ~= nil then
                                PR_FinanceUI.menuFrame:refreshDisplay()
                            end
                        end
                    end,
                    nil,
                    tostring(math.min(50000, maxCap)),
                    string.format("Enter %s loan amount (Max: %s)", category, PR_FinanceUI.formatMoney(maxCap)),
                    "BORROW",
                    12
                )
            end
        end,
        nil,
        string.format("Select %s Financing Term", string.upper(category)),
        termOptions
    )
end

-- Opens the loan term selector for dealer/used sales with monthly payment and 2% origination fee estimates.
function PR_FinanceUI.openDealerFinanceDialog(category, salePrice, onConfirmDealerBuy)
    local farmId = PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil or PR_LoanEngine == nil then
        return
    end

    local price = math.floor(tonumber(salePrice) or 0)
    if price <= 0 then
        return
    end

    local terms = PR_LoanEngine.ALLOWED_TERMS[category] or { 12, 24, 36, 48, 60, 72 }
    local termOptions = {}
    local annualRate = PR_LoanEngine.getAnnualRateForCategory(state.creditScore, category)
    local feeEstimate = math.floor(price * (PR_LoanEngine.ORIGINATION_POINTS_PCT or 0.02))

    for _, m in ipairs(terms) do
        local estPay = PR_LoanEngine.calculateMonthlyPayment(price, annualRate, m)
        table.insert(termOptions, string.format(
            "%d Mos (%.2f%% APR — %s/mo | Fee: %s)",
            m,
            annualRate * 100,
            PR_FinanceUI.formatMoney(estPay),
            PR_FinanceUI.formatMoney(feeEstimate)
        ))
    end

    OptionDialog.show(
        function(selectedIdx)
            if selectedIdx == nil or selectedIdx < 1 then
                return
            end

            local chosenTerm = terms[selectedIdx]
            PR_FinanceUI.selectedTermMonths[category] = chosenTerm

            PR_FinanceUI.requestLoan(category, price, chosenTerm, price, farmId)

            if onConfirmDealerBuy ~= nil then
                onConfirmDealerBuy(chosenTerm, price, farmId)
            end

            if PR_FinanceUI.menuFrame ~= nil and PR_FinanceUI.menuFrame.refreshDisplay ~= nil then
                PR_FinanceUI.menuFrame:refreshDisplay()
            end
        end,
        nil,
        string.format("Finance %s ($%s)", string.upper(category), tostring(price)),
        termOptions
    )
end

-- =========================================================================
-- 3. ShopConfigScreen (New & Used Dealer) + Vanilla Loan Lock
-- =========================================================================

-- Injects a visible FINANCE button into ShopConfigScreen's buttonBar/buttonBox alongside BUY/LEASE.
local function injectShopFinanceButton(screen, labelText, onFinancePress)
    if screen == nil then
        return false
    end

    local container = screen.buttonBox or screen.buttonsPanel or screen.bottomBar
    if container == nil or container.elements == nil then
        return false
    end

    if screen.prFinanceButton ~= nil then
        if screen.prFinanceButton.setText ~= nil then
            screen.prFinanceButton:setText(labelText)
        end
        if screen.prFinanceButton.setVisible ~= nil then
            screen.prFinanceButton:setVisible(true)
        end
        screen.prFinanceButton.onClickCallback = onFinancePress
        return true
    end

    local templateBtn = screen.buyButton or screen.leaseButton
    if templateBtn == nil then
        for _, el in ipairs(container.elements) do
            if el ~= nil and el.clone ~= nil and el.setText ~= nil then
                templateBtn = el
                break
            end
        end
    end

    if templateBtn == nil or templateBtn.clone == nil then
        return false
    end

    local clonedBtn = templateBtn:clone(container)
    if clonedBtn == nil then
        return false
    end

    clonedBtn.id = "prFinanceButton"
    clonedBtn.onClickCallback = onFinancePress
    if clonedBtn.setText ~= nil then
        clonedBtn:setText(labelText)
    end
    if clonedBtn.setVisible ~= nil then
        clonedBtn:setVisible(true)
    end
    if clonedBtn.setDisabled ~= nil then
        clonedBtn:setDisabled(false)
    end

    screen.prFinanceButton = clonedBtn
    if container.invalidateLayout ~= nil then
        container:invalidateLayout()
    end
    return true
end

-- Helper that runs the vanilla shop buy flow without double-charging money already handled via loan + down payment.
local function executeFinancedShopPurchase(screen, price)
    if screen == nil or screen.onClickBuy == nil then
        return
    end

    local farmId = PR_FinanceUI.getActiveFarmId()
    local buyPrice = math.floor(tonumber(price) or 0)
    if buyPrice <= 0 or g_currentMission == nil or g_currentMission.addMoney == nil then
        screen:onClickBuy()
        return
    end

    g_currentMission:addMoney(buyPrice, farmId, MoneyType.LOAN, true)

    local origYesNoShow = (YesNoDialog ~= nil and YesNoDialog.show) or nil
    if origYesNoShow ~= nil then
        YesNoDialog.show = function(callback, target, text, title, ...)
            YesNoDialog.show = origYesNoShow
            if type(callback) == "function" then
                if target ~= nil then
                    callback(target, true)
                else
                    callback(true)
                end
            end
        end
    end

    local ok, err = pcall(screen.onClickBuy, screen)
    if origYesNoShow ~= nil then
        YesNoDialog.show = origYesNoShow
    end

    if not ok then
        g_currentMission:addMoney(-buyPrice, farmId, MoneyType.LOAN, true)
        print("[PR_Finance SHOP] Error completing financed buy: " .. tostring(err))
    end
end

-- Registers the dealer/used-vehicle financing click handler on ShopConfigScreen.
function PR_FinanceUI.installDealerSaleHook()
    if PR_FinanceUI._dealerHookInstalled then
        return
    end
    PR_FinanceUI._dealerHookInstalled = true

    if ShopConfigScreen == nil then
        return
    end

    ShopConfigScreen.onClickPRDealerFinance = function(self)
        local saleObj = self.selectedSaleItem or self.usedVehicle or self.saleItem or self.storeItem
        local price = math.floor(tonumber(
            self.buyPrice
            or self.totalPrice
            or (saleObj and (saleObj.price or saleObj.sellPrice))
            or 0
        ) or 0)

        if price <= 0 then
            return
        end

        local category = resolveVehicleOrEquipmentCategory(saleObj or self.storeItem)
        local itemName = (saleObj and (saleObj.name or (saleObj.storeItem and saleObj.storeItem.name)))
            or (self.storeItem and self.storeItem.name)
            or (category == "vehicle" and "Vehicle" or "Equipment")

        if PR_FinanceUI._vehicleFinanceDialog == nil and g_gui ~= nil and PR_VehicleFinanceDialog ~= nil then
            local dialog = PR_VehicleFinanceDialog.new()
            g_gui:loadGui(PR_Finance.MOD_DIR .. "gui/PR_VehicleFinanceDialog.xml", "PRVehicleFinanceDialog", dialog)
            PR_FinanceUI._vehicleFinanceDialog = dialog
        end

        if PR_FinanceUI._vehicleFinanceDialog ~= nil and g_gui ~= nil then
            PR_FinanceUI._vehicleFinanceDialog:setShopItemData(category, itemName, price, true, PR_FinanceUI.getActiveFarmId(), function()
                executeFinancedShopPurchase(self, price)
            end)
            g_gui:showDialog("PRVehicleFinanceDialog")
        else
            PR_FinanceUI.openDealerFinanceDialog(category, price, function()
                executeFinancedShopPurchase(self, price)
            end)
        end
    end
end

-- Installs InGameMenu tab, unowned land finance, dealer financing, ShopConfigScreen hooks, and vanilla loan locks.
function PR_FinanceUI.installShopAndLoanHooks()
    PR_FinanceUI.registerInGameMenuPage()
    PR_FinanceUI.installMapFinanceHook()
    PR_FinanceUI.installDealerSaleHook()

    if ShopConfigScreen ~= nil and not PR_FinanceUI._shopHookInstalled then
        PR_FinanceUI._shopHookInstalled = true

        ShopConfigScreen.onClickPRFinance = function(self)
            local price = math.floor(tonumber(self.buyPrice or self.totalPrice or 0) or 0)
            if price <= 0 then
                return
            end

            local storeItem = self.storeItem
            local category = resolveVehicleOrEquipmentCategory(storeItem)
            local itemName = (storeItem and storeItem.name) or (category == "vehicle" and "Vehicle" or "Equipment")

            if PR_FinanceUI._vehicleFinanceDialog == nil and g_gui ~= nil and PR_VehicleFinanceDialog ~= nil then
                local dialog = PR_VehicleFinanceDialog.new()
                g_gui:loadGui(PR_Finance.MOD_DIR .. "gui/PR_VehicleFinanceDialog.xml", "PRVehicleFinanceDialog", dialog)
                PR_FinanceUI._vehicleFinanceDialog = dialog
            end

            if PR_FinanceUI._vehicleFinanceDialog ~= nil and g_gui ~= nil then
                PR_FinanceUI._vehicleFinanceDialog:setShopItemData(category, itemName, price, false, PR_FinanceUI.getActiveFarmId(), function()
                    executeFinancedShopPurchase(self, price)
                end)
                g_gui:showDialog("PRVehicleFinanceDialog")
            else
                PR_FinanceUI.openLoanDialog(category, price, function()
                    executeFinancedShopPurchase(self, price)
                end)
            end
        end

        ShopConfigScreen.updateButtons = Utils.appendedFunction(ShopConfigScreen.updateButtons, function(self)
            local isUsed = (self.isUsedVehicles == true)
                or (self.isDealerSale == true)
                or (self.isSale == true)
                or (self.selectedSaleItem ~= nil)
                or (self.usedVehicle ~= nil)
                or (self.saleItem ~= nil)

            local labelText = isUsed and "FINANCE USED" or "PR FINANCE"

            local onFinancePress = function()
                if isUsed and self.onClickPRDealerFinance ~= nil then
                    self:onClickPRDealerFinance()
                elseif self.onClickPRFinance ~= nil then
                    self:onClickPRFinance()
                end
            end

            injectShopFinanceButton(self, labelText, onFinancePress)
            local actionId = (InputAction and InputAction.PR_FINANCE_SHOP) or (InputAction and InputAction.MENU_EXTRA_1)

            if actionId ~= nil and self.buttonsPC ~= nil then
                local exists = false
                for _, btn in ipairs(self.buttonsPC) do
                    if btn.inputAction == actionId then
                        btn.text = labelText
                        exists = true
                        break
                    end
                end
                if not exists then
                    table.insert(self.buttonsPC, {
                        inputAction = actionId,
                        text = labelText,
                        callback = onFinancePress
                    })
                end
            end
        end)

        if ShopConfigScreen.inputEvent ~= nil then
            ShopConfigScreen.inputEvent = Utils.appendedFunction(ShopConfigScreen.inputEvent, function(self, action, value, eventUsed)
                if eventUsed then
                    return
                end
                local actionId = (InputAction and InputAction.PR_FINANCE_SHOP) or (InputAction and InputAction.MENU_EXTRA_1)
                if actionId ~= nil and action == actionId and value > 0 then
                    local isUsed = (self.isUsedVehicles == true)
                        or (self.isDealerSale == true)
                        or (self.isSale == true)
                        or (self.selectedSaleItem ~= nil)
                        or (self.usedVehicle ~= nil)
                        or (self.saleItem ~= nil)
                    if isUsed and self.onClickPRDealerFinance ~= nil then
                        self:onClickPRDealerFinance()
                    elseif self.onClickPRFinance ~= nil then
                        self:onClickPRFinance()
                    end
                end
            end)
        end
    end

    if not PR_FinanceUI._loanButtonLocked then
        PR_FinanceUI._loanButtonLocked = true

        if InGameMenuStatisticsFrame ~= nil and InGameMenuStatisticsFrame.hasPlayerLoanPermission ~= nil then
            InGameMenuStatisticsFrame.hasPlayerLoanPermission = Utils.overwrittenFunction(
                InGameMenuStatisticsFrame.hasPlayerLoanPermission,
                function()
                    return false
                end
            )
        end

        if InGameMenuFinancesFrame ~= nil and InGameMenuFinancesFrame.onClickBorrowMoney ~= nil then
            InGameMenuFinancesFrame.onClickBorrowMoney = Utils.overwrittenFunction(InGameMenuFinancesFrame.onClickBorrowMoney, function(self, superFunc, ...)
                if g_currentMission ~= nil and g_currentMission.addIngameNotification ~= nil then
                    g_currentMission:addIngameNotification(
                        FSBaseMission.INGAME_NOTIFICATION_INFO,
                        g_i18n and g_i18n:getText("pr_finance_use_custom_loans") or "Use PR Finance for loans and credit terms."
                    )
                end
            end)
        end
    end
end

-- =========================================================================
-- 4. Farmland Map Context Action & Property Financing Dialog
-- =========================================================================

-- Checks whether a farmland parcel is currently unowned and eligible for purchase/financing.
function PR_FinanceUI.isFarmlandAvailable(farmland)
    if farmland == nil then
        return false
    end
    local ownerId = farmland.farmId
    local specId = (FarmManager and FarmManager.SPECTATOR_FARM_ID) or 0
    return ownerId == nil or ownerId == 0 or ownerId == specId
end

-- Retrieves the purchase value of a farmland parcel using getPrice() with property fallbacks.
function PR_FinanceUI.getFarmlandPrice(farmland)
    if farmland == nil then
        return 0
    end
    if type(farmland.getPrice) == "function" then
        local ok, p = pcall(farmland.getPrice, farmland)
        if ok and type(p) == "number" and p > 0 then
            return math.floor(p)
        end
    end
    return math.floor(farmland.price or farmland.fieldPrice or 0)
end

-- Loads and opens PR_LandFinanceDialog populated with the selected farmland's price and farm context.
function PR_FinanceUI.showFinancePropertyDialog(farmland)
    local farmId = PR_FinanceUI.getActiveFarmId()
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil or PR_LoanEngine == nil then
        return
    end

    if farmland == nil then
        InfoDialog.show("No farmland parcel selected.")
        return
    end

    if not PR_FinanceUI.isFarmlandAvailable(farmland) then
        InfoDialog.show(string.format("Farmland #%s is already owned or unavailable.", tostring(farmland.id or "?")))
        return
    end

    local landValue = PR_FinanceUI.getFarmlandPrice(farmland)
    if landValue <= 0 then
        InfoDialog.show(string.format("Farmland #%s has a $0 value on this map.", tostring(farmland.id or "?")))
        return
    end

    if PR_FinanceUI._landFinanceDialog == nil and g_gui ~= nil then
        local dialog = PR_LandFinanceDialog.new()
        g_gui:loadGui(PR_Finance.MOD_DIR .. "gui/PR_LandFinanceDialog.xml", "PRLandFinanceDialog", dialog)
        PR_FinanceUI._landFinanceDialog = dialog
    end

    if PR_FinanceUI._landFinanceDialog ~= nil and g_gui ~= nil then
        PR_FinanceUI._landFinanceDialog:setFarmlandData(farmland, farmId, landValue)
        g_gui:showDialog("PRLandFinanceDialog")
    end
end

-- Hooks InGameMenuMapFrame.setMapInputContext so unowned farmland can open PR_LandFinanceDialog
-- without injecting extra entries into mapFrame.contextActions that shift hotspot slots.
function PR_FinanceUI.installMapFinanceHook()
    local function attachToMapFrame(mapFrame)
        if mapFrame == nil or mapFrame.contextActions == nil then
            return
        end

        if InGameMenuMapFrame.ACTIONS == nil then
            InGameMenuMapFrame.ACTIONS = {}
        end

        if InGameMenuMapFrame.ACTIONS.PR_FINANCE == nil then
            local maxId = 0
            for _, actionId in pairs(InGameMenuMapFrame.ACTIONS) do
                if type(actionId) == "number" then
                    maxId = math.max(maxId, actionId)
                end
            end
            for actionId, _ in pairs(mapFrame.contextActions) do
                if type(actionId) == "number" then
                    maxId = math.max(maxId, actionId)
                end
            end
            InGameMenuMapFrame.ACTIONS.PR_FINANCE = maxId + 1
        end

        local actionId = InGameMenuMapFrame.ACTIONS.PR_FINANCE
        if mapFrame.contextActions[actionId] == nil then
            mapFrame.contextActions[actionId] = {
                title = "Finance",
                callback = function(frame)
                    local targetFrame = frame or mapFrame
                    local ctxEntry = targetFrame and targetFrame.contextActions and targetFrame.contextActions[actionId]
                    if ctxEntry == nil or not ctxEntry.isActive then
                        return
                    end

                    local land = targetFrame.selectedFarmland
                    if land == nil or not PR_FinanceUI.isFarmlandAvailable(land) then
                        return
                    end

                    if PR_FinanceUI._financeActionLock then
                        return
                    end
                    PR_FinanceUI._financeActionLock = true

                    local function runDialogAndUnlock()
                        PR_FinanceUI.showFinancePropertyDialog(land)
                        PR_FinanceUI._financeActionLock = false
                    end

                    if g_currentMission ~= nil and g_currentMission.addUpdateable ~= nil then
                        local task = {
                            delay = 0.05,
                            update = function(t, dt)
                                t.delay = t.delay - (dt or 0) / 1000
                                if t.delay <= 0 then
                                    if g_currentMission.removeUpdateable ~= nil then
                                        g_currentMission:removeUpdateable(t)
                                    end
                                    runDialogAndUnlock()
                                end
                            end
                        }
                        g_currentMission:addUpdateable(task)
                    else
                        runDialogAndUnlock()
                    end
                end,
                isActive = false
            }
        end
    end

    local menu = (g_gui and g_gui.screenControllers and g_gui.screenControllers[InGameMenu])
        or g_inGameMenu
        or (g_currentMission and g_currentMission.inGameMenu)
    if menu ~= nil and menu.pageMap ~= nil then
        attachToMapFrame(menu.pageMap)
    end

    if PR_FinanceUI._mapHookInstalled or InGameMenuMapFrame == nil then
        return
    end
    PR_FinanceUI._mapHookInstalled = true

    if InGameMenuMapFrame.onLoadMapFinished ~= nil then
        InGameMenuMapFrame.onLoadMapFinished = Utils.appendedFunction(InGameMenuMapFrame.onLoadMapFinished, function(self)
            attachToMapFrame(self)
        end)
    end

    if InGameMenuMapFrame.setMapInputContext ~= nil then
        InGameMenuMapFrame.setMapInputContext = Utils.appendedFunction(InGameMenuMapFrame.setMapInputContext, function(self, enterVehicleActive, resetVehicleActive, sellVehicleActive, visitPlaceActive, setMarkerActive, removeMarkerActive, buyFarmlandActive, sellFarmlandActive, manageActive)
            attachToMapFrame(self)
            local actionId = InGameMenuMapFrame.ACTIONS and InGameMenuMapFrame.ACTIONS.PR_FINANCE
            if self.contextActions ~= nil and actionId ~= nil and self.contextActions[actionId] ~= nil then
                local available = (self.selectedFarmland ~= nil) and PR_FinanceUI.isFarmlandAvailable(self.selectedFarmland)
                self.contextActions[actionId].isActive = (buyFarmlandActive == true) and available
            end
        end)
    end
end