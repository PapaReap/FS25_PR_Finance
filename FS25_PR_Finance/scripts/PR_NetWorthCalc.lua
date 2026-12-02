PR_NetWorthCalc = {}

local function safeNumber(val)
    if type(val) == "number" and val == val and math.abs(val) ~= math.huge then
        return val
    end
    return 0
end

-- 1. Cash
function PR_NetWorthCalc.getCash(farmId)
    local farm = g_farmManager and g_farmManager:getFarmById(farmId)
    if farm == nil then
        return 0
    end
    return math.floor(safeNumber(farm.money))
end

-- 2. Farmland (owned farmland fields/parcels)
function PR_NetWorthCalc.getFarmlandValue(farmId)
    if g_farmlandManager == nil or g_farmlandManager.farmlands == nil then
        return 0
    end

    local total = 0
    for _, farmland in pairs(g_farmlandManager.farmlands) do
        if farmland ~= nil and farmland.farmId == farmId then
            local val = 0
            if type(farmland.getPrice) == "function" then
                local ok, p = pcall(farmland.getPrice, farmland)
                if ok and type(p) == "number" and p > 0 then
                    val = p
                end
            end
            if val <= 0 then
                val = safeNumber(farmland.price or farmland.fieldPrice or 0)
            end
            total = total + safeNumber(val)
        end
    end

    return math.floor(total)
end

-- 3. Buildings / Placeables (owned placeables excluding pure fences/decor)
function PR_NetWorthCalc.getBuildingsValue(farmId)
    if g_currentMission == nil or g_currentMission.placeableSystem == nil then
        return 0
    end

    local placeables = g_currentMission.placeableSystem.placeables
    if placeables == nil then
        return 0
    end

    local total = 0
    for _, placeable in ipairs(placeables) do
        if placeable ~= nil and placeable:getOwnerFarmId() == farmId then
            local isFence = placeable.spec_fence ~= nil
            if not isFence then
                local price = placeable.price or (placeable.storeItem and placeable.storeItem.price) or 0
                total = total + safeNumber(price) * 0.75
            end
        end
    end

    return math.floor(total)
end

-- 4. Equipment & Vehicles (owned vehicles, excluding leased ones from asset ownership)
function PR_NetWorthCalc.getEquipmentValue(farmId)
    local vehicles = (g_currentMission and g_currentMission.vehicleSystem and g_currentMission.vehicleSystem.vehicles)
        or (g_currentMission and g_currentMission.vehicles)
    if vehicles == nil then
        return 0
    end

    local total = 0
    for _, vehicle in ipairs(vehicles) do
        if vehicle ~= nil and vehicle:getOwnerFarmId() == farmId then
            if vehicle.propertyState ~= VehiclePropertyState.LEASED and not vehicle.isReincarnation then
                local sellPrice = 0
                if type(vehicle.getSellPrice) == "function" then
                    local ok, p = pcall(vehicle.getSellPrice, vehicle)
                    if ok and type(p) == "number" and p > 0 then
                        sellPrice = p
                    end
                end
                if sellPrice <= 0 and type(vehicle.getPrice) == "function" then
                    local ok, p = pcall(vehicle.getPrice, vehicle)
                    if ok and type(p) == "number" and p > 0 then
                        sellPrice = p * 0.65
                    end
                end
                if sellPrice <= 0 and vehicle.storeItem ~= nil then
                    sellPrice = safeNumber(vehicle.storeItem.price) * 0.65
                end
                total = total + safeNumber(sellPrice)
            end
        end
    end

    return math.floor(total)
end

-- 5. Livestock (husbandry animals owned by the farm, including Realistic Livestock animals)
function PR_NetWorthCalc.getLivestockValue(farmId)
    if g_currentMission == nil or g_currentMission.placeableSystem == nil or g_currentMission.placeableSystem.placeables == nil then
        return 0
    end

    local total = 0

    local function evalAnimal(animal, cluster)
        if type(animal) ~= "table" then
            return 0
        end
        for _, fnName in ipairs({ "getSellPrice", "getPrice", "getValue" }) do
            if type(animal[fnName]) == "function" then
                local ok, val = pcall(animal[fnName], animal, cluster)
                if ok and type(val) == "number" and val > 0 then
                    return val
                end
            end
        end
        for _, key in ipairs({ "sellPrice", "price", "value", "currentValue" }) do
            if type(animal[key]) == "number" and animal[key] > 0 then
                return animal[key]
            end
        end
        local subTypeIdx = animal.subTypeIndex or (cluster and cluster.subTypeIndex)
        if subTypeIdx ~= nil and g_currentMission.animalSystem ~= nil and g_currentMission.animalSystem.getSubTypeByIndex ~= nil then
            local subType = g_currentMission.animalSystem:getSubTypeByIndex(subTypeIdx)
            if subType ~= nil and type(subType.sellPrice) == "number" and subType.sellPrice > 0 then
                return subType.sellPrice
            end
        end
        return 0
    end

    for _, placeable in ipairs(g_currentMission.placeableSystem.placeables) do
        if placeable ~= nil then
            local ownerFarmId = (placeable.getOwnerFarmId ~= nil and placeable:getOwnerFarmId()) or placeable.ownerFarmId
            local specHusb = placeable.spec_husbandryAnimals or placeable.spec_husbandry
            if ownerFarmId == farmId and specHusb ~= nil then
                local clusterSystem = specHusb.clusterSystem
                if clusterSystem ~= nil then
                    -- Realistic Livestock clusterSystem:getAnimals() support
                    if type(clusterSystem.getAnimals) == "function" then
                        local ok, animals = pcall(clusterSystem.getAnimals, clusterSystem)
                        if ok and type(animals) == "table" and #animals > 0 then
                            for _, animal in ipairs(animals) do
                                total = total + safeNumber(evalAnimal(animal, nil))
                            end
                        end
                    end

                    -- Cluster iteration fallback
                    if total <= 0 and type(clusterSystem.clusters) == "table" then
                        for _, cluster in ipairs(clusterSystem.clusters) do
                            local clusterVal = 0
                            local animalList = cluster.animals or cluster.animalList
                            if type(animalList) == "table" and #animalList > 0 then
                                for _, animal in ipairs(animalList) do
                                    clusterVal = clusterVal + safeNumber(evalAnimal(animal, cluster))
                                end
                            end

                            if clusterVal <= 0 then
                                local count = safeNumber(cluster.numAnimals or (type(animalList) == "table" and #animalList) or 0)
                                if count > 0 then
                                    for _, fnName in ipairs({ "getSellPrice", "getValue", "getPrice" }) do
                                        if type(cluster[fnName]) == "function" then
                                            local ok, val = pcall(cluster[fnName], cluster)
                                            if ok and type(val) == "number" and val > 0 then
                                                clusterVal = val
                                                break
                                            end
                                        end
                                    end
                                    if clusterVal <= 0 and g_currentMission.animalSystem ~= nil and g_currentMission.animalSystem.getSubTypeByIndex ~= nil then
                                        local subType = g_currentMission.animalSystem:getSubTypeByIndex(cluster.subTypeIndex)
                                        if subType ~= nil and type(subType.sellPrice) == "number" and subType.sellPrice > 0 then
                                            clusterVal = subType.sellPrice * count
                                        end
                                    end
                                end
                            end

                            total = total + safeNumber(clusterVal)
                        end
                    end
                end
            end
        end
    end

    return math.floor(total)
end

-- 6. Inventory (stored fillTypes in silos/storage)
function PR_NetWorthCalc.getInventoryValue(farmId)
    local total = 0

    local function getFillPrice(fillTypeIndex)
        if fillTypeIndex == nil or g_fillTypeManager == nil then
            return 0.25
        end
        local ft = g_fillTypeManager:getFillTypeByIndex(fillTypeIndex)
        if ft == nil then
            return 0.25
        end
        if type(ft.pricePerLiter) == "number" and ft.pricePerLiter > 0 then
            return ft.pricePerLiter
        end
        local storeItem = g_storeManager and g_storeManager:getItemByXMLFilename(ft.palletFilename or "")
        if storeItem and type(storeItem.price) == "number" and storeItem.price > 0 and type(storeItem.capacity) == "number" and storeItem.capacity > 0 then
            return storeItem.price / storeItem.capacity
        end
        return 0.25
    end

    -- 1. Silos + Production Chains on owned placeables
    if g_currentMission ~= nil and g_currentMission.placeableSystem ~= nil and g_currentMission.placeableSystem.placeables ~= nil then
        for _, placeable in ipairs(g_currentMission.placeableSystem.placeables) do
            if placeable ~= nil and placeable:getOwnerFarmId() == farmId then
                if placeable.spec_silo ~= nil and placeable.spec_silo.storages ~= nil then
                    for _, storage in ipairs(placeable.spec_silo.storages) do
                        if storage ~= nil and storage.fillLevels ~= nil then
                            for fillTypeIndex, liters in pairs(storage.fillLevels) do
                                local amt = safeNumber(liters)
                                if amt > 0 then
                                    total = total + (amt * getFillPrice(fillTypeIndex))
                                end
                            end
                        end
                    end
                end

                local prod = placeable.spec_productionPoint
                if prod ~= nil and prod.productionChainManager ~= nil then
                    local fillLevels = prod.productionChainManager.fillLevels
                    if type(fillLevels) == "table" then
                        for fillTypeIndex, liters in pairs(fillLevels) do
                            local amt = safeNumber(liters)
                            if amt > 0 then
                                total = total + (amt * getFillPrice(fillTypeIndex))
                            end
                        end
                    end
                end
            end
        end
    end

    -- 2. Owned pallets in the world
    local vehicles = (g_currentMission and g_currentMission.vehicleSystem and g_currentMission.vehicleSystem.vehicles)
        or (g_currentMission and g_currentMission.vehicles)
    if type(vehicles) == "table" then
        for _, obj in ipairs(vehicles) do
            if obj ~= nil and obj:getOwnerFarmId() == farmId and (obj.spec_pallet ~= nil or obj.isPallet == true) then
                local counted = false
                if obj.spec_fillUnit ~= nil and type(obj.spec_fillUnit.fillUnits) == "table" then
                    for _, fu in ipairs(obj.spec_fillUnit.fillUnits) do
                        local lvl = safeNumber(fu.fillLevel or 0)
                        if lvl > 0 and fu.fillType ~= nil then
                            total = total + (lvl * getFillPrice(fu.fillType))
                            counted = true
                        end
                    end
                end
                if not counted then
                    if type(obj.getSellPrice) == "function" then
                        local ok, sp = pcall(obj.getSellPrice, obj)
                        if ok and type(sp) == "number" and sp > 0 then
                            total = total + sp
                        end
                    elseif obj.storeItem and type(obj.storeItem.price) == "number" then
                        total = total + safeNumber(obj.storeItem.price)
                    end
                end
            end
        end
    end

    return math.floor(total)
end

-- Recomputes and caches the full net worth breakdown on the farm state
function PR_NetWorthCalc.recalculate(farmId)
    local state = PR_FinanceCore.getOrCreateFarmState(farmId)
    if state == nil then
        return nil
    end

    local nw = state.netWorth or {}
    nw.cash = PR_NetWorthCalc.getCash(farmId)
    nw.farmland = PR_NetWorthCalc.getFarmlandValue(farmId)
    nw.buildings = PR_NetWorthCalc.getBuildingsValue(farmId)
    nw.equipment = PR_NetWorthCalc.getEquipmentValue(farmId)
    nw.livestock = PR_NetWorthCalc.getLivestockValue(farmId)
    nw.inventory = PR_NetWorthCalc.getInventoryValue(farmId)

    nw.totalAssets = nw.cash + nw.farmland + nw.buildings + nw.equipment + nw.livestock + nw.inventory
    nw.totalLiabilities = PR_LoanEngine and PR_LoanEngine.getTotalLiabilities(state) or 0
    nw.netWorth = nw.totalAssets - nw.totalLiabilities
    nw.lastUpdatedDay = (g_currentMission and g_currentMission.environment and g_currentMission.environment.currentDay) or 0

    state.netWorth = nw
    return nw
end