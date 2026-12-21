local byte, char, concat, min, yield = string.byte, string.char, table.concat, math.min, coroutine.yield

local COUNT, SEAM_A, SEAM_FROM, SEAM_B, SEAM_TO, WALL, WALL_AT, LAYER, POINTS, BACK, STEP_X, STEP_Y, DIRECTION, WIDTH = 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13
local LENGTHS, SEAMS, MANTISSAS, STEPS, TURNS, TREES, CONTEXTS = 0, 28, 704, 1600, 1834, 2698, 2777
local RUN, HOP, NEXT, WET, STEEP, FOOT, LAVA, ON = 2762, 2766, 2768, 2769, 2771, 2772, 2774, 2776
local TOTAL_SIZE, BUCKETS, SYMBOL_BITS, MOST_CONTEXT_LENGTH, MOST_RAW_BITS, EXACT_BELOW, FIRST_ESCAPE_LENGTH = 65536, 32, 7, 12, 16, 16, 5
local LARGEST_SIZE = 61440
local CODE_FORM = 1
local FORM = 1073741826
local BUCKET_WIDTH = TOTAL_SIZE / BUCKETS
local BIT_LENGTH = {[0] = 0, 1, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4}
local MARKS_FORM = 1
local MAX_POLYGON_TRIANGLES = 256
local MARKS_IN_MASK = {[0] = 0, 1, 1, 2, 1, 2, 2, 3}
local MARK_FLAG_WORK = 0.0625
local MARKS_PER_CHUNK = 100

local COORDINATE_SPAN, COORDINATE_LIMIT, EDGE_LINK_SCALE = 67108864, 33554432, 134217728
local SLOPE_LINK_MARK = 281474976710656

local CUT_SHORT_MESSAGE = "the packed map is not complete, or does not agree with its check sum"
local DAMAGED_MESSAGE = "the packed map has a value that the writer cannot make"
local TABLES_MESSAGE = "the tables of the code of the packed maps are not complete, or are of a different form"
local OTHER_TABLES_MESSAGE = "the packed map is of different tables of the code: the data and the addon must be of one build"
local MARKS_CUT_SHORT_MESSAGE = "the merge marks are not complete, or do not agree with their check sum"
local MARKS_STRANGE_MESSAGE = "the merge marks have a different form, or are of a different packed map"
local MARKS_NO_TREE_MESSAGE = "the merge marks make a ring of triangles, or a polygon with too many triangles"

local workPool = setmetatable({}, {__mode = "v"})
local function borrowWorkTables()
    local workTables = workPool[1]
    if workTables then
        workPool[1] = nil
        return workTables
    end
    return {seamA = {}, seamFrom = {}, seamB = {}, seamTo = {}, seamHop = {}, ids = {}, edges = {}, shared = {}, seen = {},
            found = {}, masks = {}, polygonOf = {}}
end

local loadedTables, symbolCells, contextBucket, bucketFirst

local function largestValue(context)
    if context < MANTISSAS then
        return EXACT_BELOW - FIRST_ESCAPE_LENGTH + 31
    elseif context < STEPS then
        local bitLength = (context - MANTISSAS - (context - MANTISSAS) % 2) / 2 % 32
        if bitLength < FIRST_ESCAPE_LENGTH then
            return -1
        end
        return 2 ^ min(bitLength, SYMBOL_BITS + 1) - 1
    elseif context < TURNS then
        return 2 * (EXACT_BELOW - FIRST_ESCAPE_LENGTH + 31) + 1
    elseif context < TREES then
        return 2 * (EXACT_BELOW - FIRST_ESCAPE_LENGTH + 31) + 3
    elseif context < RUN then
        return 3
    end
    return 1
end

local function smallestValue(context)
    if context >= MANTISSAS and context < STEPS then
        local bitLength = (context - MANTISSAS - (context - MANTISSAS) % 2) / 2 % 32
        return 2 ^ (min(bitLength, SYMBOL_BITS + 1) - 1)
    end
    return 0
end

local function readTables(text, budget)
    if type(text) ~= "string" or #text < 5 or byte(text, 1) ~= CODE_FORM then
        error(TABLES_MESSAGE, 0)
    end
    local size, sumLow, sumHigh = #text - 4, 1, 0
    for offset = 1, size, 4096 do
        for i = offset, min(offset + 4095, size) do
            sumLow = (sumLow + byte(text, i)) % 65521
            sumHigh = (sumHigh + sumLow) % 65521
        end
        budget = budget - 64
        if budget <= 0 then
            budget = yield()
        end
    end
    local check1, check2, check3, check4 = byte(text, size + 1, size + 4)
    if check1 * 256 + check2 ~= sumHigh or check3 * 256 + check4 ~= sumLow then
        error(TABLES_MESSAGE, 0)
    end
    local cells, bases, buckets = {}, {}, {}
    for place = 1, CONTEXTS do
        bases[place] = false
    end
    local offset, context, cellCount, bucketCount = 2, -1, 0, 0
    local function readWhole()
        local value, scale = 0, 1
        for _ = 1, 3 do
            if offset > size then
                error(TABLES_MESSAGE, 0)
            end
            local part = byte(text, offset)
            offset = offset + 1
            if part < 128 then
                return value + part * scale
            end
            value, scale = value + (part - 128) * scale, scale * 128
        end
        error(TABLES_MESSAGE, 0)
    end
    while offset <= size do
        context = context + readWhole() + 1
        local count = readWhole() + 1
        if context >= CONTEXTS or count > 256 then
            error(TABLES_MESSAGE, 0)
        end
        local smallest, largest = smallestValue(context), largestValue(context)
        cellCount = cellCount + 1
        cells[cellCount] = 0
        local first, total = cellCount + 1, 0
        for _ = 1, count do
            local value, size = readWhole(), readWhole() + 1
            total = total + size
            if value < smallest or value > largest or size > LARGEST_SIZE or total > TOTAL_SIZE then
                error(TABLES_MESSAGE, 0)
            end
            cellCount = cellCount + 1
            cells[cellCount] = total * 256 + value
        end
        if total ~= TOTAL_SIZE then
            error(TABLES_MESSAGE, 0)
        end
        local index = first
        bases[context + 1] = bucketCount + 1
        for bucket = 0, BUCKETS - 1 do
            while cells[index] < (bucket * BUCKET_WIDTH + 1) * 256 do
                index = index + 1
            end
            bucketCount = bucketCount + 1
            buckets[bucketCount] = index
        end
        budget = budget - count / 16
        if budget <= 0 then
            budget = yield()
        end
    end
    return cells, bases, buckets, budget
end

local function decodeMesh(data, budget)
    local payloadSize = #data - 4
    if payloadSize < 9 then
        error(CUT_SHORT_MESSAGE, 0)
    end

    local sumLow, sumHigh, offset = 1, 0, 1
    while offset + 7 <= payloadSize do
        local stop = offset + 4088
        if stop > payloadSize - 7 then
            stop = payloadSize - 7
        end
        for i = offset, stop, 8 do
            local b1, b2, b3, b4, b5, b6, b7, b8 = byte(data, i, i + 7)
            sumHigh = (sumHigh + 8 * (sumLow + b1) + 7 * b2 + 6 * b3 + 5 * b4 + 4 * b5 + 3 * b6 + 2 * b7 + b8) % 65521
            sumLow = (sumLow + b1 + b2 + b3 + b4 + b5 + b6 + b7 + b8) % 65521
            offset = i + 8
        end
        budget = budget - 16
        if budget <= 0 then
            budget = yield()
        end
    end
    for i = offset, payloadSize do
        sumLow = (sumLow + byte(data, i)) % 65521
        sumHigh = (sumHigh + sumLow) % 65521
    end
    local check1, check2, check3, check4 = byte(data, payloadSize + 1, payloadSize + 4)
    if check1 * 256 + check2 ~= sumHigh or check3 * 256 + check4 ~= sumLow then
        error(CUT_SHORT_MESSAGE, 0)
    end

    local tablesText = BearingsMapCode
    if tablesText ~= loadedTables then
        local cells, bases, buckets
        cells, bases, buckets, budget = readTables(tablesText, budget)
        symbolCells, contextBucket, bucketFirst, loadedTables = cells, bases, buckets, tablesText
    end
    if byte(data, 1) ~= CODE_FORM or data:sub(2, 5) ~= tablesText:sub(-4) then
        error(OTHER_TABLES_MESSAGE, 0)
    end
    local cells, bases, buckets = symbolCells, contextBucket, bucketFirst
    local workTables = borrowWorkTables()
    local c1, c2, c3, c4 = byte(data, 6, 9)
    local range, code = 4294967295, ((c1 * 256 + c2) * 256 + c3) * 256 + c4
    offset = 10

    local function readSymbol(context)
        local scale = (range - range % TOTAL_SIZE) / TOTAL_SIZE
        local slot = (code - code % scale) / scale
        local base = bases[context + 1]
        if not base or slot >= TOTAL_SIZE then
            error(DAMAGED_MESSAGE, 0)
        end
        local index = buckets[base + (slot - slot % BUCKET_WIDTH) / BUCKET_WIDTH]
        local limit, cell = (slot + 1) * 256, cells[index]
        while cell < limit do
            index = index + 1
            cell = cells[index]
        end
        local value, before = cell % 256, cells[index - 1]
        local low = (before - before % 256) / 256
        code = code - low * scale
        range = ((cell - value) / 256 - low) * scale
        while range < 16777216 do
            if offset > payloadSize then
                error(DAMAGED_MESSAGE, 0)
            end
            range = range * 256
            code = code * 256 + byte(data, offset)
            offset = offset + 1
        end
        return value
    end

    local function readRaw(bitCount)
        local power = 2 ^ bitCount
        local scale = (range - range % power) / power
        local value = (code - code % scale) / scale
        if value >= power then
            error(DAMAGED_MESSAGE, 0)
        end
        code = code - value * scale
        range = scale
        while range < 16777216 do
            if offset > payloadSize then
                error(DAMAGED_MESSAGE, 0)
            end
            range = range * 256
            code = code * 256 + byte(data, offset)
            offset = offset + 1
        end
        return value
    end

    local function readRest(found, kind, flag)
        if found < EXACT_BELOW then
            return found, BIT_LENGTH[found]
        end
        local bitLength = found - EXACT_BELOW + FIRST_ESCAPE_LENGTH
        local lowBitCount = bitLength - 1 - SYMBOL_BITS
        local value = readSymbol(MANTISSAS + 2 * (32 * kind + bitLength) + flag)
        if lowBitCount > MOST_RAW_BITS then
            value = value * 2 ^ (lowBitCount - MOST_RAW_BITS) + readRaw(lowBitCount - MOST_RAW_BITS)
            lowBitCount = MOST_RAW_BITS
        end
        if lowBitCount > 0 then
            value = value * 2 ^ lowBitCount + readRaw(lowBitCount)
        end
        return value, bitLength
    end

    local function readNumber(kind, variant)
        return (readRest(readSymbol(LENGTHS + 2 * kind + variant), kind, 0))
    end

    local seamLengths = {0, 0, 0, 0}
    local function readSeamNumber(kind)
        local index = kind - SEAM_A + 1
        local other = index > 1 and seamLengths[index - 1] or 0
        local value, bitLength = readRest(readSymbol(SEAMS
                + ((index - 1) * (MOST_CONTEXT_LENGTH + 1) + min(seamLengths[index], MOST_CONTEXT_LENGTH)) * (MOST_CONTEXT_LENGTH + 1)
                + min(other, MOST_CONTEXT_LENGTH)), kind, 0)
        seamLengths[index] = bitLength
        return value
    end

    local lastLength = 0
    local function readStep(variant, lastDirection)
        local found = readSymbol(STEPS + (9 * variant + lastDirection) * (MOST_CONTEXT_LENGTH + 1) + lastLength)
        local sign = found % 2
        local dx, xLength = readRest((found - sign) / 2, STEP_X, 0)
        if sign == 1 then
            dx = -dx
        end
        found = readSymbol(TURNS + (3 * xLength + (dx > 0 and 2 or dx < 0 and 0 or 1)) * 9 + lastDirection)
        sign = found % 2
        local dy, yLength
        if found < 2 then
            dy, yLength = dx < 0 and -dx or dx, xLength
        else
            dy, yLength = readRest((found - 2 - sign) / 2, STEP_Y, xLength > 0 and 1 or 0)
        end
        if sign == 1 then
            dy = -dy
        end
        lastLength = min(xLength > 0 and xLength or yLength, MOST_CONTEXT_LENGTH)
        return dx, dy
    end

    if readNumber(COUNT, 1) ~= FORM then
        error("the packed map is of a different form: the data and the addon must be of one build", 0)
    end
    local pieceCount = readNumber(COUNT, 0)
    local seamCount = readNumber(COUNT, 0)

    local seamPieceA, seamPlaceA, seamPieceB, seamPlaceB, seamJump =
        workTables.seamA, workTables.seamFrom, workTables.seamB, workTables.seamTo, workTables.seamHop
    local firstSeam, lastSeam, nextSeam = {}, {}, {}
    local pieceA, placeA, pieceB, placeB, jump, runs = 0, 0, 0, 0, 0, 0
    for seam = 1, seamCount do
        local isRun = readSymbol(RUN + runs)
        runs = runs * 2 % 4 + isRun
        if isRun == 1 then
            placeA, placeB = placeA + 1, placeB - 1
        else
            local piecesAhead = readSeamNumber(SEAM_A)
            local placeNumber = readSeamNumber(SEAM_FROM)
            pieceA, placeA = pieceA + piecesAhead, piecesAhead == 0 and placeNumber + placeA or placeNumber
            pieceB = pieceA + readSeamNumber(SEAM_B)
            placeB = readSeamNumber(SEAM_TO)
        end
        if pieceB >= pieceCount or placeB < 0 then
            error(DAMAGED_MESSAGE, 0)
        end
        jump = readSymbol(HOP + jump)
        seamPieceA[seam], seamPlaceA[seam], seamPieceB[seam], seamPlaceB[seam], seamJump[seam] = pieceA, placeA, pieceB, placeB, jump
        if pieceA < pieceB then
            local previousSeam = lastSeam[pieceB]
            if previousSeam then
                nextSeam[previousSeam] = seam
            else
                firstSeam[pieceB] = seam
            end
            lastSeam[pieceB] = seam
        end
        budget = budget - 1
        if budget <= 0 then
            budget = yield()
        end
    end

    local closedPlaces, wallPiece = {}, 0
    local wallCount = readNumber(COUNT, 0)
    for _ = 1, wallCount do
        wallPiece = wallPiece + readNumber(WALL, 0)
        local closedSet = closedPlaces[wallPiece]
        if not closedSet then
            closedSet = {}
            closedPlaces[wallPiece] = closedSet
        end
        closedSet[readNumber(WALL_AT, 0)] = true
        budget = budget - 1
        if budget <= 0 then
            budget = yield()
        end
    end

    local packedPoint, vertexCount = {}, 0
    local walkStart, pieceLayer, pieceSwim, coneDirection, coneWidth, pieceNoMount, pieceLava = {}, {}, {}, {}, {}, {}, {}
    local vertexAt = workTables.ids

    local sharedAt, vertexOfPoint = workTables.shared, workTables.seen
    local layer, waterBit, noMountBit, lavaBit, startX, startY, placeCount = -1, 0, 0, 0, COORDINATE_LIMIT, COORDINATE_LIMIT, 0
    for piece = 1, pieceCount do
        if readSymbol(NEXT) == 1 then
            layer = readNumber(LAYER, 0)
        else
            layer = layer + 1
        end
        pieceLayer[piece] = layer
        waterBit = readSymbol(WET + waterBit)
        pieceSwim[piece] = waterBit == 1
        if readSymbol(STEEP) == 1 then
            coneDirection[piece] = readNumber(DIRECTION, 0)
            coneWidth[piece] = readNumber(WIDTH, 0)
        else
            coneDirection[piece] = -1
        end
        if waterBit == 0 then
            noMountBit = readSymbol(FOOT + noMountBit)
        end
        pieceNoMount[piece] = waterBit == 0 and noMountBit == 1
        lavaBit = readSymbol(LAVA + lavaBit)
        pieceLava[piece] = lavaBit == 1
        local walkLength = readNumber(POINTS, 0) + 3
        walkStart[piece] = placeCount
        local seam = firstSeam[piece - 1]
        while seam do
            local otherPiece, otherPlace, place = seamPieceA[seam] + 1, seamPlaceA[seam], seamPlaceB[seam]
            local otherLength = walkStart[otherPiece + 1] - walkStart[otherPiece]
            if otherPlace >= otherLength then
                error(DAMAGED_MESSAGE, 0)
            end
            sharedAt[place] = walkStart[otherPiece] + (otherPlace + 1) % otherLength + 1
            sharedAt[(place + 1) % walkLength] = walkStart[otherPiece] + otherPlace + 1
            seam = nextSeam[seam]
        end
        local vertexCountBefore = vertexCount
        local backPlace = -1
        lastLength = 0
        local earlierX, earlierY, lastX, lastY = 0, 0, 0, 0
        for i = 0, walkLength - 1 do
            local vertex, pointX, pointY
            local sameAs = sharedAt[i]
            if sameAs then
                sameAs, backPlace = vertexAt[sameAs], -1
            elseif i == 0 then
                pointX, pointY = readStep(1, 4)
                pointX, pointY = startX + pointX, startY + pointY
            elseif backPlace >= 0 and readSymbol(ON) == 1 then
                vertex = vertexAt[placeCount + backPlace + 1]
                sameAs, backPlace = vertex, backPlace - 1
            else
                local lastDirection = 4
                if i > 1 then
                    local dx, dy = lastX - earlierX, lastY - earlierY
                    lastDirection = 3 * (dx > 0 and 2 or dx < 0 and 0 or 1) + (dy > 0 and 2 or dy < 0 and 0 or 1)
                end
                local dx, dy = readStep(0, lastDirection)
                if dx ~= 0 or dy ~= 0 then
                    pointX, pointY, backPlace = lastX + dx, lastY + dy, -1
                else
                    local stepsBack = readNumber(BACK, 0)
                    if stepsBack < 1 or stepsBack > i then
                        error(DAMAGED_MESSAGE, 0)
                    end
                    vertex = vertexAt[placeCount + i - stepsBack + 1]
                    sameAs, backPlace = vertex, i - stepsBack - 1
                end
            end
            if sameAs then
                local key = packedPoint[sameAs]
                pointY = key % COORDINATE_SPAN
                pointX = (key - pointY) / COORDINATE_SPAN
            end
            if not vertex then
                if pointX < 0 or pointX >= COORDINATE_SPAN or pointY < 0 or pointY >= COORDINATE_SPAN then
                    error("the packed map has a point outside the range of the reader", 0)
                end
                local key = pointX * COORDINATE_SPAN + pointY
                vertex = vertexOfPoint[key]
                if not vertex then
                    vertexCount = vertexCount + 1
                    vertex = vertexCount
                    vertexOfPoint[key], packedPoint[vertex] = vertex, key
                end
            end
            vertexAt[placeCount + i + 1] = vertex
            earlierX, earlierY, lastX, lastY = lastX, lastY, pointX, pointY
            budget = budget - 1
            if budget <= 0 then
                budget = yield()
            end
        end
        local key = packedPoint[vertexAt[placeCount + 1]]
        startY = key % COORDINATE_SPAN
        startX = (key - startY) / COORDINATE_SPAN
        placeCount = placeCount + walkLength

        seam = firstSeam[piece - 1]
        while seam do
            local place = seamPlaceB[seam]
            sharedAt[place], sharedAt[(place + 1) % walkLength] = nil, nil
            seam = nextSeam[seam]
        end
        for vertex = vertexCountBefore + 1, vertexCount do
            vertexOfPoint[packedPoint[vertex]] = nil
            budget = budget - 0.125
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    walkStart[pieceCount + 1] = placeCount

    if 3 * placeCount >= COORDINATE_SPAN then
        error("the packed map has more points than the reader can number", 0)
    end

    local packedEdge, firstTriangle, slopeLinks = {}, {}, {}
    local edgeAt = workTables.edges
    local edgeOfPair = workTables.found
    local waitingEdges, rightComes = {}, {}
    local triangleCount = 0
    for piece = 1, pieceCount do
        local walkBase, walkLength = walkStart[piece], walkStart[piece + 1] - walkStart[piece]
        local walkIndex = walkBase + 1
        local depth, history = 0, 0
        firstTriangle[piece] = triangleCount + 1
        for triangle = triangleCount + 1, triangleCount + walkLength - 2 do
            local baseEdge = 3 * triangle - 2
            local subtrees = readSymbol(TREES + history)
            history = history % 16 * 4 + subtrees
            local hasRight = subtrees % 2
            local hasLeft = (subtrees - hasRight) / 2
            packedEdge[baseEdge], packedEdge[baseEdge + 1], packedEdge[baseEdge + 2] = 0, vertexAt[walkIndex], 0
            if depth > 0 then
                local parentEdge = waitingEdges[depth]
                packedEdge[baseEdge], packedEdge[parentEdge] = parentEdge * EDGE_LINK_SCALE,
                        packedEdge[parentEdge] + baseEdge * EDGE_LINK_SCALE
            elseif triangle > triangleCount + 1 then
                error(DAMAGED_MESSAGE, 0)
            end
            if hasLeft == 1 then
                depth = depth + 1
                waitingEdges[depth], rightComes[depth] = baseEdge + 1, hasRight
            else
                edgeAt[walkIndex] = baseEdge + 1
                walkIndex = walkIndex + 1
                packedEdge[baseEdge + 2] = vertexAt[walkIndex]
                if hasRight == 1 then
                    depth = depth + 1
                    waitingEdges[depth] = baseEdge + 2
                else
                    edgeAt[walkIndex] = baseEdge + 2
                    walkIndex = walkIndex + 1
                    packedEdge[baseEdge] = packedEdge[baseEdge] + vertexAt[walkIndex]

                    while depth > 0 do
                        local waiting = waitingEdges[depth]
                        if waiting % 3 == 0 then
                            packedEdge[waiting - 2] = packedEdge[waiting - 2] + vertexAt[walkIndex]
                            depth = depth - 1
                        else
                            packedEdge[waiting + 1] = vertexAt[walkIndex]
                            if rightComes[depth] == 1 then
                                waitingEdges[depth] = waiting + 1
                                break
                            end
                            edgeAt[walkIndex] = waiting + 1
                            walkIndex = walkIndex + 1
                            packedEdge[waiting - 1] = packedEdge[waiting - 1] + vertexAt[walkIndex]
                            depth = depth - 1
                        end
                        budget = budget - 0.25
                        if budget <= 0 then
                            budget = yield()
                        end
                    end
                end
            end
            budget = budget - 0.25
            if budget <= 0 then
                budget = yield()
            end
        end
        if depth > 0 then
            error(DAMAGED_MESSAGE, 0)
        end
        edgeAt[walkIndex] = 3 * triangleCount + 1
        local firstEdge = 3 * triangleCount + 1
        triangleCount = triangleCount + walkLength - 2

        local closedSet, walkEnd = closedPlaces[piece - 1], walkBase + walkLength
        for index = walkBase + 1, walkEnd do
            if not (closedSet and closedSet[index - walkBase - 1]) then
                local key = vertexAt[index] * COORDINATE_SPAN + vertexAt[index < walkEnd and index + 1 or walkBase + 1]
                if edgeOfPair[key] then
                    error("the packed map has two edges of one walk with the same two points in the same direction", 0)
                end
                edgeOfPair[key] = edgeAt[index]
            end
            budget = budget - 0.125
            if budget <= 0 then
                budget = yield()
            end
        end
        for index = walkBase + 1, walkEnd do
            if not (closedSet and closedSet[index - walkBase - 1]) then
                local twinEdge = edgeOfPair[vertexAt[index < walkEnd and index + 1 or walkBase + 1] * COORDINATE_SPAN + vertexAt[index]]
                if twinEdge then
                    local walkEdge = edgeAt[index]
                    packedEdge[walkEdge] = packedEdge[walkEdge] + twinEdge * EDGE_LINK_SCALE
                end
            end
            budget = budget - 0.125
            if budget <= 0 then
                budget = yield()
            end
        end
        for index = walkBase + 1, walkEnd do
            if not (closedSet and closedSet[index - walkBase - 1]) then
                edgeOfPair[vertexAt[index] * COORDINATE_SPAN + vertexAt[index < walkEnd and index + 1 or walkBase + 1]] = nil
            end
            budget = budget - 0.125
            if budget <= 0 then
                budget = yield()
            end
        end
        if coneDirection[piece] >= 0 then
            for edge = firstEdge, 3 * triangleCount do
                local packed = packedEdge[edge]
                if packed >= COORDINATE_SPAN then
                    packedEdge[edge] = packed + SLOPE_LINK_MARK
                end
            end
            budget = budget - (3 * triangleCount - firstEdge) / 64
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    firstTriangle[pieceCount + 1] = triangleCount + 1
    if 6 * triangleCount + 1 >= SLOPE_LINK_MARK / COORDINATE_SPAN then
        error("the packed map has more triangles than the reader can number", 0)
    end

    local moreLinks = {}
    local function addSlopeLink(edge, link)
        local list = slopeLinks[edge]
        if not list then
            slopeLinks[edge] = link
        elseif type(list) == "table" then
            list[#list + 1] = link
        else
            slopeLinks[edge] = {list, link}
        end
    end
    local function addLink(edge, link, isSlope)
        local packed = packedEdge[edge]
        if isSlope then
            if packed < COORDINATE_SPAN then
                packedEdge[edge] = packed + link * COORDINATE_SPAN + SLOPE_LINK_MARK
            else
                addSlopeLink(edge, link)
            end
        elseif packed < COORDINATE_SPAN then
            packedEdge[edge] = packed + link * COORDINATE_SPAN
        elseif packed >= SLOPE_LINK_MARK then
            local vertex = packed % COORDINATE_SPAN
            addSlopeLink(edge, (packed - SLOPE_LINK_MARK - vertex) / COORDINATE_SPAN)
            packedEdge[edge] = vertex + link * COORDINATE_SPAN
        else
            local list = moreLinks[edge]
            if not list then
                list = {}
                moreLinks[edge] = list
            end
            list[#list + 1] = link
        end
    end
    for seam = 1, seamCount do
        local pieceA, pieceB, placeA, placeB = seamPieceA[seam] + 1, seamPieceB[seam] + 1, seamPlaceA[seam], seamPlaceB[seam]
        if placeA >= walkStart[pieceA + 1] - walkStart[pieceA] or placeB < 0 or placeB >= walkStart[pieceB + 1] - walkStart[pieceB] then
            error(DAMAGED_MESSAGE, 0)
        end
        local edgeA, edgeB = edgeAt[walkStart[pieceA] + placeA + 1], edgeAt[walkStart[pieceB] + placeB + 1]
        local isSlope = coneDirection[pieceA] >= 0 or coneDirection[pieceB] >= 0
        addLink(edgeA, edgeB * 2 + seamJump[seam], isSlope)
        addLink(edgeB, edgeA * 2 + seamJump[seam], isSlope)
        budget = budget - 1
        if budget <= 0 then
            budget = yield()
        end
    end
    workPool[1] = workTables
    return {point = packedPoint, edge = packedEdge, more = moreLinks, first = firstTriangle, layer = pieceLayer, swim = pieceSwim,
            foot = pieceNoMount, lava = pieceLava,
            turn = coneDirection, wide = coneWidth, steep = slopeLinks,
            triangles = triangleCount, pieces = pieceCount, vertices = vertexCount}, budget
end

local function decodeMarks(mesh, data, budget)
    local payloadSize = #data - 4
    if payloadSize < 8 then
        return MARKS_CUT_SHORT_MESSAGE
    end
    local sumLow, sumHigh = 1, 0
    for offset = 1, payloadSize, 4096 do
        for i = offset, min(offset + 4095, payloadSize) do
            sumLow = (sumLow + byte(data, i)) % 65521
            sumHigh = (sumHigh + sumLow) % 65521
        end
        budget = budget - 64
        if budget <= 0 then
            budget = yield()
        end
    end
    local check1, check2, check3, check4 = byte(data, payloadSize + 1, payloadSize + 4)
    if check1 * 256 + check2 ~= sumHigh or check3 * 256 + check4 ~= sumLow then
        return MARKS_CUT_SHORT_MESSAGE
    end
    local form, count1, count2, count3 = byte(data, 1, 4)
    local triangleCount = mesh.triangles
    if form ~= MARKS_FORM or (count1 * 256 + count2) * 256 + count3 ~= triangleCount then
        return MARKS_STRANGE_MESSAGE
    end
    local edge, moreLinks, firstTriangle, coneDirection = mesh.edge, mesh.more, mesh.first, mesh.turn
    local odds = {2048, 2048, 2048, 2048, 2048, 2048, 2048, 2048, 2048}
    local c1, c2, c3, c4 = byte(data, 5, 8)
    local range, code, offset = 4294967295, ((c1 * 256 + c2) * 256 + c3) * 256 + c4, 9
    local workTables = borrowWorkTables()
    local masks, polygonOf = workTables.masks, workTables.polygonOf
    for triangle = 1, triangleCount do
        masks[triangle], polygonOf[triangle] = 0, -1
    end
    for piece = 1, mesh.pieces do
        local lastEdge = 3 * firstTriangle[piece + 1] - 3
        for tileEdge = coneDirection[piece] < 0 and 3 * firstTriangle[piece] - 2 or lastEdge + 1, lastEdge do
            local edgeValue = edge[tileEdge]
            local link = (edgeValue - edgeValue % COORDINATE_SPAN) / COORDINATE_SPAN
            if link > 0 and link % 2 == 0 and edgeValue < SLOPE_LINK_MARK and not moreLinks[tileEdge] then
                local twin = link / 2
                local place, twinPlace = (tileEdge + 2) % 3, (twin + 2) % 3
                local triangle, otherTriangle = (tileEdge + 2 - place) / 3, (twin + 2 - twinPlace) / 3
                if otherTriangle > triangle and twin <= lastEdge and edgeValue % COORDINATE_SPAN
                        == edge[twinPlace == 2 and twin - 2 or twin + 1] % COORDINATE_SPAN and edge[twin] % COORDINATE_SPAN
                        == edge[place == 2 and tileEdge - 2 or tileEdge + 1] % COORDINATE_SPAN then
                    local slot = 1 + 3 * MARKS_IN_MASK[masks[triangle]] + MARKS_IN_MASK[masks[otherTriangle]]
                    local zeroChance = odds[slot]
                    local zeroRange = (range - range % 4096) / 4096 * zeroChance
                    if code < zeroRange then
                        range = zeroRange
                        local oneChance = 4096 - zeroChance
                        odds[slot] = zeroChance + (oneChance - oneChance % 16) / 16
                    else
                        code = code - zeroRange
                        range = range - zeroRange
                        odds[slot] = zeroChance - (zeroChance - zeroChance % 16) / 16
                        local polygon, otherPolygon = triangle, otherTriangle
                        while polygonOf[polygon] > 0 do
                            polygon = polygonOf[polygon]
                        end
                        while polygonOf[otherPolygon] > 0 do
                            otherPolygon = polygonOf[otherPolygon]
                        end
                        local triangles = -polygonOf[polygon] - polygonOf[otherPolygon]
                        if polygon == otherPolygon or triangles > MAX_POLYGON_TRIANGLES then
                            workPool[1] = workTables
                            return MARKS_NO_TREE_MESSAGE
                        end
                        polygonOf[otherPolygon], polygonOf[polygon] = polygon, -triangles
                        if polygonOf[triangle] > 0 then
                            polygonOf[triangle] = polygon
                        end
                        masks[triangle] = masks[triangle] + (place == 0 and 1 or place == 1 and 2 or 4)
                        masks[otherTriangle] = masks[otherTriangle] + (twinPlace == 0 and 1 or twinPlace == 1 and 2 or 4)
                    end
                    while range < 16777216 do
                        if offset > payloadSize then
                            workPool[1] = workTables
                            return MARKS_CUT_SHORT_MESSAGE
                        end
                        range = range * 256
                        code = code * 256 + byte(data, offset)
                        offset = offset + 1
                    end
                end
            end
            budget = budget - MARK_FLAG_WORK
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    local chunks = {}
    for first = 1, triangleCount, MARKS_PER_CHUNK do
        local last = first + MARKS_PER_CHUNK - 1
        chunks[#chunks + 1] = char(unpack(masks, first, last < triangleCount and last or triangleCount))
        budget = budget - MARK_FLAG_WORK * MARKS_PER_CHUNK
        if budget <= 0 then
            budget = yield()
        end
    end
    workPool[1] = workTables
    mesh.merged = concat(chunks)
end

local PackReader = {}

function PackReader.start(data, marks)
    local mesh, failure
    local decoder = coroutine.create(function(budget)
        local decodedMesh, budgetLeft = decodeMesh(data, budget)
        if marks then
            decodedMesh.refusedMarks = decodeMarks(decodedMesh, marks, budgetLeft)
        end
        return decodedMesh
    end)
    return function(budget)
        if failure then
            error(failure, 0)
        end
        if not mesh then
            local ok, result = coroutine.resume(decoder, budget)
            if not ok then
                failure = result
                error(result, 0)
            end
            mesh = result
        end
        return mesh
    end
end

function PackReader.read(data, marks)
    local readStep = PackReader.start(data, marks)
    local mesh = readStep(math.huge)
    while not mesh do
        mesh = readStep(math.huge)
    end
    return mesh
end

local _, addon = ...
if type(addon) == "table" then
    addon.Unpack = PackReader
end
return PackReader
