local byte, sqrt, huge = string.byte, math.sqrt, math.huge

local SIZE = 32000
local STEP = 15

local FarReader = {FORM = 2}

function FarReader.head(data)
    local rowCount = byte(data, 1) * 256 + byte(data, 2)
    local offset = 6 * rowCount + 3
    local side, jump, ground, x, y, twin, firstOffset = {}, {}, {}, {}, {}, {}, {}
    for i = 1, rowCount do
        local flags, twinLowByte, middleHigh, middleLow, sizeHigh, sizeLow = byte(data, 6 * i - 3, 6 * i + 2)
        local sideCode = flags % 4
        local lineCoordinate, middle = sideCode % 2 == 1 and SIZE or 0, (middleHigh * 256 + middleLow) / 2
        if sideCode < 2 then
            x[i], y[i] = lineCoordinate, middle
        else
            x[i], y[i] = middle, lineCoordinate
        end
        side[i], jump[i], ground[i] = sideCode, flags % 8 >= 4, (flags % 32 - flags % 8) / 8
        twin[i] = (flags - flags % 32) / 32 * 256 + twinLowByte + 1
        firstOffset[i] = offset
        offset = offset + sizeHigh * 256 + sizeLow
    end
    firstOffset[rowCount + 1] = offset
    if offset ~= #data - 3 then
        error("the gate graph of a tile is not complete", 0)
    end
    return {rows = rowCount, side = side, jump = jump, ground = ground, x = x, y = y, twin = twin, first = firstOffset, data = data}
end

local function readVarint(data, offset)
    local byteValue = byte(data, offset)
    if byteValue < 128 then
        return byteValue, offset + 1
    end
    local value, scale = byteValue - 128, 128
    while true do
        offset = offset + 1
        byteValue = byte(data, offset)
        if byteValue < 128 then
            return value + byteValue * scale, offset + 1
        end
        value = value + (byteValue - 128) * scale
        scale = scale * 128
    end
end

local function readThreeVarints(data, offset)
    local first, second, third = byte(data, offset, offset + 2)
    if first < 128 and second < 128 and third < 128 then
        return first, second, third, offset + 3
    end
    first, offset = readVarint(data, offset)
    second, offset = readVarint(data, offset)
    third, offset = readVarint(data, offset)
    return first, second, third, offset
end

function FarReader.pairs(head, row, rates, otherRows, costs)
    local swimExtra, jumpCost, paceRate, mountCost = (rates.swim - 1) * STEP, rates.jump, rates.pace, rates.mount
    local keepsMountOnWater, skipsHigh, skipsDeep = rates.wet, not rates.high, rates.dry
    local waterMountCost = keepsMountOnWater and 0 or mountCost
    local data, x, y = head.data, head.x, head.y
    local offset, endOffset = head.first[row], head.first[row + 1]
    local gateX, gateY = x[row], y[row]
    local pairCount, otherRow = 0, 0
    while offset < endOffset do
        local value = byte(data, offset)
        offset = offset + 1
        if value >= 128 then
            value, offset = readVarint(data, offset - 1)
        end
        local pairKind = value % 8
        otherRow = otherRow + (value - pairKind) / 8 + 1
        if pairKind == 0 then
            value, offset = readVarint(data, offset)
            for k = otherRow, otherRow + value do
                local dx, dy = x[k] - gateX, y[k] - gateY
                pairCount = pairCount + 1
                otherRows[pairCount], costs[pairCount] = k, sqrt(dx * dx + dy * dy)
            end
            otherRow = otherRow + value
        else
            local dx, dy = x[otherRow] - gateX, y[otherRow] - gateY
            local lowestExtra = huge
            if pairKind == 1 then
                value, offset = readVarint(data, offset)
                lowestExtra = value * STEP
            elseif pairKind <= 4 then
                for _ = 2, pairKind do
                    local waterNumber
                    value, offset = readVarint(data, offset)
                    waterNumber, offset = readVarint(data, offset)
                    local mounts = waterNumber % 4
                    local extra = value * STEP + swimExtra * (waterNumber - mounts) / 4 + waterMountCost * mounts
                    if extra < lowestExtra then
                        lowestExtra = extra
                    end
                end
            elseif pairKind == 5 then
                local wayCount
                wayCount, offset = readVarint(data, offset)
                for _ = 1, wayCount do
                    local extraLength, waterLength, flags
                    extraLength, waterLength, flags, offset = readThreeVarints(data, offset)
                    local extra = (extraLength % 2 == 0 and extraLength / 2 or -(extraLength + 1) / 2) * STEP + swimExtra * waterLength
                    local jumpsAndDrops = flags - flags % 4
                    if flags % 2 == 1 then
                        value, offset = readVarint(data, offset)
                        extra = extra + paceRate * value
                    end
                    if flags % 4 >= 2 then
                        value, offset = readVarint(data, offset)
                        local mounts = value % 8
                        if mounts == 7 then
                            local more
                            more, offset = readVarint(data, offset)
                            mounts = 7 + more
                        end
                        extra = extra + mountCost * (keepsMountOnWater and mounts or (value - value % 8) / 8)
                    end
                    if jumpsAndDrops > 0 then
                        local drops = jumpsAndDrops % 16
                        extra = extra + jumpCost * (jumpsAndDrops - drops) / 16
                        if skipsHigh and drops % 8 == 4 or skipsDeep and drops >= 8 then
                            extra = huge
                        end
                    end
                    if extra < lowestExtra then
                        lowestExtra = extra
                    end
                end
            else
                error("the gate graph of a tile has a value that the writer cannot make", 0)
            end
            if lowestExtra < huge then
                pairCount = pairCount + 1
                otherRows[pairCount], costs[pairCount] = otherRow, sqrt(dx * dx + dy * dy) + lowestExtra
            end
        end
    end
    return pairCount
end

local _, addon = ...
if type(addon) == "table" then
    addon.Distant = FarReader
end
return FarReader
