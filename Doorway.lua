local byte, yield = string.byte, coroutine.yield

local CUT_SHORT_MESSAGE = "the packed gate data is not complete, or does not agree with its check sum"
local DAMAGED_MESSAGE = "the packed gate data has a value that the writer cannot make"
local OTHER_FORMAT_MESSAGE = "the packed gate data has a different form: the data and the addon are not from one build"
local FORM = 1099511627784
local RECORDS_PER_PART, SUM_BYTES_PER_PART = 128, 2048

local GateReader = {FORM = FORM}

local function decode(data, noFallDamage, routeGraphOnly)
    local payloadSize = #data - 4
    if payloadSize < 1 then
        error(CUT_SHORT_MESSAGE, 0)
    end
    if not routeGraphOnly then
        local sumLow, sumHigh = 1, 0
        for first = 1, payloadSize, SUM_BYTES_PER_PART do
            for i = first, math.min(first + SUM_BYTES_PER_PART - 1, payloadSize) do
                sumLow = (sumLow + byte(data, i)) % 65521
                sumHigh = (sumHigh + sumLow) % 65521
            end
            yield()
        end
        local check1, check2, check3, check4 = byte(data, payloadSize + 1, payloadSize + 4)
        if check1 * 256 + check2 ~= sumHigh or check3 * 256 + check4 ~= sumLow then
            error(CUT_SHORT_MESSAGE, 0)
        end
    end

    local offset = 1
    local function readVarint()
        local value, scale = 0, 1
        while true do
            if offset > payloadSize or scale >= 562949953421312 then
                error(DAMAGED_MESSAGE, 0)
            end
            local byteValue = byte(data, offset)
            offset = offset + 1
            if byteValue < 128 then
                return value + byteValue * scale
            end
            value = value + (byteValue - 128) * scale
            scale = scale * 128
        end
    end

    local recordsInPart = 0
    local function endRecord()
        recordsInPart = recordsInPart + 1
        if recordsInPart >= RECORDS_PER_PART then
            recordsInPart = 0
            yield()
        end
    end

    if readVarint() ~= FORM then
        error(OTHER_FORMAT_MESSAGE, 0)
    end
    local rowCount = readVarint()
    local rowSide, rowJump, rowGroup, rowOtherGroup, rowFrom, rowTo, rowGround = {}, {}, {}, {}, {}, {}, {}
    for i = 1, rowCount do
        local flags = readVarint()
        if flags > 7 then
            error(DAMAGED_MESSAGE, 0)
        end
        rowJump[i] = flags % 2 == 1
        rowSide[i] = (flags - flags % 2) / 2
        rowGroup[i] = readVarint()
        rowOtherGroup[i] = readVarint()
        rowFrom[i] = readVarint()
        rowTo[i] = rowFrom[i] + readVarint()
        rowGround[i] = readVarint()
        endRecord()
    end

    local pointCount = readVarint()
    local pointX, pointY, lastX = {}, {}, 0
    for k = 1, pointCount do
        lastX = lastX + readVarint()
        pointX[k] = lastX
        pointY[k] = readVarint()
        endRecord()
    end

    local nodeCount = rowCount + pointCount
    local edgeLowNode, edgeHighNode, edgeCount = {}, {}, 0
    for node = 1, nodeCount do
        local toNode = node
        for _ = 1, readVarint() do
            local step = readVarint()
            toNode = toNode + step
            if step < 1 or toNode > nodeCount then
                error(DAMAGED_MESSAGE, 0)
            end
            edgeCount = edgeCount + 1
            edgeLowNode[edgeCount], edgeHighNode[edgeCount] = node, toNode
            endRecord()
        end
    end

    local edgeFootLength, footEdge = {}, 0
    for _ = 1, readVarint() do
        local step = readVarint()
        footEdge = footEdge + step
        local footLength = readVarint()
        if step < 1 or footEdge > edgeCount or footLength < 1 then
            error(DAMAGED_MESSAGE, 0)
        end
        edgeFootLength[footEdge] = footLength
        endRecord()
    end

    local function readNumbersInLava(count)
        local inLava, number = {}, 0
        for _ = 1, readVarint() do
            local step = readVarint()
            number = number + step
            if step < 1 or number > count then
                error(DAMAGED_MESSAGE, 0)
            end
            inLava[number] = true
            endRecord()
        end
        return inLava
    end
    local edgeInLava = readNumbersInLava(edgeCount)

    local jumpCount, jumpLowNode, jumpHighNode, lowerNode = readVarint(), {}, {}, rowCount + 1
    for j = 1, jumpCount do
        lowerNode = lowerNode + readVarint()
        local step = readVarint()
        local higherNode = lowerNode + step
        if step < 1 or higherNode > nodeCount
            or pointX[lowerNode - rowCount] ~= pointX[higherNode - rowCount]
                    or pointY[lowerNode - rowCount] ~= pointY[higherNode - rowCount] then
            error(DAMAGED_MESSAGE, 0)
        end
        jumpLowNode[j], jumpHighNode[j] = lowerNode, higherNode
        endRecord()
    end

    local swimCount, swimLowNode, swimHighNode = readVarint(), {}, {}
    lowerNode = 1
    for e = 1, swimCount do
        lowerNode = lowerNode + readVarint()
        local step = readVarint()
        if step < 1 or lowerNode + step > nodeCount then
            error(DAMAGED_MESSAGE, 0)
        end
        swimLowNode[e], swimHighNode[e] = lowerNode, lowerNode + step
        endRecord()
    end
    local swimInLava = readNumbersInLava(swimCount)

    local function checkMark(costWithMark)
        local mark = costWithMark % 64
        local kind = mark % 8
        if kind > 6 or mark % 32 >= 24 or (mark >= 32 and kind ~= 0 and kind ~= 3) then
            error(DAMAGED_MESSAGE, 0)
        end
    end
    local function recordMarks(d, costWithMark, lift, steep, out, deepWaterMarks, needsNoFallDamageMarks, dive, tallMarks,
            steepRoom)
        local mark = costWithMark % 64
        local kind = mark % 8
        if kind == 1 then
            lift[d] = true
        elseif kind == 2 then
            steep[d] = true
        elseif kind == 3 then
            out[d] = true
        elseif kind == 4 then
            dive[d] = true
        elseif kind == 5 then
            steepRoom[d] = true
        end
        if mark % 16 >= 8 then
            deepWaterMarks[d] = true
        end
        local needsNoFallDamage = mark % 32 >= 16
        if needsNoFallDamage then
            needsNoFallDamageMarks[d] = true
        end
        if mark >= 32 or (kind == 6 and needsNoFallDamage) then
            tallMarks[d] = true
        end
        return (costWithMark - mark) / 64
    end
    local graphDropCount, graphDropFrom, graphDropTo, graphDropCost, graphDropLift, graphDropSteep, graphDropJump,
        graphDropDeepWater, graphDropNeedsNoFallDamage, graphDropDive, graphDropTall, graphDropSteepRoom =
        0, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
    lowerNode = 1
    for _ = 1, readVarint() do
        lowerNode = lowerNode + readVarint()
        local toNode = readVarint() + 1
        if lowerNode > nodeCount or toNode > nodeCount or lowerNode == toNode then
            error(DAMAGED_MESSAGE, 0)
        end
        local costWithMark = readVarint()
        checkMark(costWithMark)
        if noFallDamage or costWithMark % 32 < 16 then
            graphDropCount = graphDropCount + 1
            graphDropFrom[graphDropCount], graphDropTo[graphDropCount], graphDropCost[graphDropCount] =
                lowerNode, toNode, recordMarks(graphDropCount, costWithMark, graphDropLift, graphDropSteep, graphDropJump,
                graphDropDeepWater, graphDropNeedsNoFallDamage, graphDropDive, graphDropTall, graphDropSteepRoom)
        end
        endRecord()
    end
    if routeGraphOnly then
        return {rows = rowCount, side = rowSide, jump = rowJump, group = rowGroup, other = rowOtherGroup, from = rowFrom, to = rowTo,
                ground = rowGround,
                points = pointCount, x = pointX, y = pointY, edges = edgeCount, a = edgeLowNode, b = edgeHighNode, ef = edgeFootLength,
                eh = edgeInLava,
                jumps = jumpCount, ja = jumpLowNode, jb = jumpHighNode,
                swims = swimCount, sa = swimLowNode, sb = swimHighNode, sh = swimInLava,
                falls = graphDropCount, fa = graphDropFrom, fb = graphDropTo,
                fc = graphDropCost,
                fl = graphDropLift, fs = graphDropSteep, fj = graphDropJump,
                fw = graphDropDeepWater, fh = graphDropNeedsNoFallDamage, fd = graphDropDive, fz = graphDropTall, fr = graphDropSteepRoom,
                far = true}
    end

    local dropCount, dropStartTriangle, dropStartX, dropStartY, dropEndTriangle, dropEndX, dropEndY, dropCost,
        dropLift, dropSteep, dropJump, dropDeepWater, dropNeedsNoFallDamage, dropDive, divePoints, dropTall =
        0, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
    local startTriangle = 1
    for _ = 1, readVarint() do
        startTriangle = startTriangle + readVarint()
        local startX, startY, endTriangle = readVarint(), readVarint(), readVarint() + 1
        local endStepX, endStepY = readVarint(), readVarint()
        local costWithMark = readVarint()
        checkMark(costWithMark)

        local divePath
        if costWithMark % 8 == 4 or costWithMark % 8 == 6 then
            divePath = {}
            local pathX, pathY = startX, startY
            for n = 1, readVarint() do
                local stepX, stepY = readVarint(), readVarint()
                pathX = pathX + (stepX % 2 == 0 and stepX / 2 or -(stepX + 1) / 2)
                pathY = pathY + (stepY % 2 == 0 and stepY / 2 or -(stepY + 1) / 2)
                divePath[2 * n - 1], divePath[2 * n] = pathX, pathY
            end
        end
        if noFallDamage or costWithMark % 32 < 16 then
            dropCount = dropCount + 1
            local drop = dropCount
            dropStartTriangle[drop], dropStartX[drop], dropStartY[drop], dropEndTriangle[drop] = startTriangle, startX, startY, endTriangle
            dropEndX[drop] = startX + (endStepX % 2 == 0 and endStepX / 2 or -(endStepX + 1) / 2)
            dropEndY[drop] = startY + (endStepY % 2 == 0 and endStepY / 2 or -(endStepY + 1) / 2)
            dropCost[drop] = recordMarks(drop, costWithMark, dropLift, dropSteep, dropJump, dropDeepWater, dropNeedsNoFallDamage, dropDive,
                    dropTall, dropSteep)
            dropLift[drop] = dropLift[drop] or false
            divePoints[drop] = divePath
        end
        endRecord()
    end
    if offset ~= payloadSize + 1 then
        error(DAMAGED_MESSAGE, 0)
    end
    return {rows = rowCount, side = rowSide, jump = rowJump, group = rowGroup, other = rowOtherGroup, from = rowFrom, to = rowTo,
            ground = rowGround,
            points = pointCount, x = pointX, y = pointY, edges = edgeCount, a = edgeLowNode, b = edgeHighNode, ef = edgeFootLength,
            eh = edgeInLava,
            jumps = jumpCount, ja = jumpLowNode, jb = jumpHighNode,
            swims = swimCount, sa = swimLowNode, sb = swimHighNode, sh = swimInLava,
            falls = graphDropCount, fa = graphDropFrom, fb = graphDropTo,
            fc = graphDropCost,
            fl = graphDropLift, fs = graphDropSteep, fj = graphDropJump,
            fw = graphDropDeepWater, fh = graphDropNeedsNoFallDamage, fd = graphDropDive, fz = graphDropTall, fr = graphDropSteepRoom,
            drops = dropCount, dt = dropStartTriangle, dx = dropStartX, dy = dropStartY, et = dropEndTriangle, ex = dropEndX,
            ey = dropEndY, dc = dropCost,
            dl = dropLift, ds = dropSteep, dj = dropJump, dw = dropDeepWater, dh = dropNeedsNoFallDamage, dd = dropDive, dp = divePoints,
            dz = dropTall}
end

function GateReader.start(data, noFallDamage, routeGraphOnly)
    local decoder = coroutine.create(decode)
    return function()
        local ok, result = coroutine.resume(decoder, data, noFallDamage, routeGraphOnly)
        if not ok then
            error(result, 0)
        end
        return result
    end
end

function GateReader.read(data, noFallDamage, routeGraphOnly)
    local readStep = GateReader.start(data, noFallDamage, routeGraphOnly)
    local gates
    repeat
        gates = readStep()
    until gates
    return gates
end

local _, addon = ...
if type(addon) == "table" then
    addon.Doorway = GateReader
end
return GateReader
