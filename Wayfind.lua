local sqrt, huge, abs, sin, cos, pi, floor = math.sqrt, math.huge, math.abs, math.sin, math.cos, math.pi, math.floor
local yield = coroutine.yield
local byte = string.byte

local COORDINATE_SPAN, COORDINATE_LIMIT = 67108864, 33554432
local SLOPE_LINK_MARK = 281474976710656
local SIZE = 32000
local MAX_STATES = 500000
local LINKS_PER_EDGE = 1024
local FIRST_TILE_LINE_LINK = 512
local FORK_TURN_SPACING = 60
local MAX_JOIN_PASSES = 8
local SHORE_TURN_SPACING = 5 * 60
local STOP_SPACING = 50 * 60
local JUMP = 35 * 60
local SWIM = 7 / 4.722222
local EPSILON = 1e-9
local SLOPE_TURN_SPACING = 60
local TURN_POINTS_PER_EDGE = 1024
local PLACE_TURN_POINT = TURN_POINTS_PER_EDGE - 1
local PLACE_FOOT_TURN_POINT = TURN_POINTS_PER_EDGE - 2
local GOAL_FOOT_TURN_POINT = TURN_POINTS_PER_EDGE - 3
local SLOPE_NODE_BASE = 2147483648
local DROP_QUEUE_WORK = 8
local DROP_WORK = 0.5
local PUSH_WORK = 8
local STALE_STATE_WORK = 0.25
local POLYGON_TRIANGLE_WORK = 0.25
local CORRIDOR_CELL = 10 * 60
local CORRIDOR_KEY_SPAN = 65536
local CORRIDOR_COST_SLACK = 0.01
local STATE_COMPARE_MARGIN = 3
local MOUNT_SECONDS, RUN = 3.2, 7 * 60
local DETOUR_SLACK, DETOUR_GAP = 30 * 60, 200 * 60

local LEAP = 35 * 60
local LAVA = 1.4
local PACE, MOUNT_COST = 1, 0

local Search = {JUMP = JUMP, SWIM = SWIM, PACE = PACE, LEAP = LEAP, LAVA = LAVA, RATED = 1, MOUNT = 0}
local FOOT_SWIM, FOOT_JUMP = SWIM, JUMP

local LEVEL_MARGIN, AVOID_FACTOR = 5, 3
local AVOID_HIGH_LEVEL, AVOID_HOSTILE = false, false
local PLAYER_LEVEL, PLAYER_SIDE_FLAG = 1, nil
local SIDES = {Alliance = 1, Horde = 2}
local CHUNK = 2000

function Search.rates(swimRate, jumpCost, pace)
    assert(swimRate >= 1 and jumpCost >= 0 and (pace or 1) >= 1)
    SWIM, JUMP, PACE = swimRate, jumpCost, pace or 1
    MOUNT_COST = PACE > 1 and MOUNT_SECONDS * RUN * PACE or 0
    Search.SWIM, Search.JUMP, Search.PACE = SWIM, JUMP, PACE
    Search.MOUNT = MOUNT_COST
    Search.RATED = Search.RATED + 1
end

function Search.avoid(avoidHighLevel, avoidHostile, playerLevel, sideName)
    PLAYER_SIDE_FLAG = sideName and SIDES[sideName]
    AVOID_HIGH_LEVEL, AVOID_HOSTILE, PLAYER_LEVEL = avoidHighLevel and playerLevel and true or false, avoidHostile and PLAYER_SIDE_FLAG
            and true or false, playerLevel or 1
    Search.RATED = Search.RATED + 1
end

function Search.avoiding()
    return AVOID_HIGH_LEVEL or AVOID_HOSTILE
end

local function hasRatesOfRouteGraphs()
    return SWIM == FOOT_SWIM and JUMP == FOOT_JUMP and PACE == 1 and not (AVOID_HIGH_LEVEL or AVOID_HOSTILE)
end

local function canCostLessOutsideCorridor(route)
    if hasRatesOfRouteGraphs() then
        return false
    end
    return SWIM < FOOT_SWIM or route.cost > route.length + CORRIDOR_COST_SLACK
end

function Search.more(level, flags)
    local foe = PLAYER_SIDE_FLAG and flags % (2 * PLAYER_SIDE_FLAG) >= PLAYER_SIDE_FLAG
    if (AVOID_HOSTILE and foe) or (AVOID_HIGH_LEVEL and level > 0 and level >= PLAYER_LEVEL + LEVEL_MARGIN and (foe or flags < 8)) then
        return AVOID_FACTOR - 1
    end
    return 0
end

local NO_MOUNT = 4

function Search.chunks(chunkClasses, classes)
    local avoiding, slow = AVOID_HIGH_LEVEL or AVOID_HOSTILE, PACE > 1
    if not (avoiding or slow) then
        return false, false
    end
    local extraCosts, groundCosts, anyExtra, anyGroundExtra = {}, {}, false, false
    for k = 1, 256 do
        local class = classes[chunkClasses[k]]
        local value = avoiding and Search.more(class[1], class[2]) or 0
        local foot = value + (slow and class[2] % 8 >= NO_MOUNT and PACE - 1 or 0)
        extraCosts[k], groundCosts[k] = value, foot
        anyExtra, anyGroundExtra = anyExtra or value > 0, anyGroundExtra or foot > 0
    end
    return anyExtra and extraCosts, anyGroundExtra and groundCosts
end

function Search.bansMount(chunkClasses, classes, x, y)
    local row = math.min(math.max(floor((SIZE - x) / CHUNK), 0), 15)
    local col = math.min(math.max(floor((SIZE - y) / CHUNK), 0), 15)
    return classes[chunkClasses[16 * row + col + 1]][2] % 8 >= NO_MOUNT
end

function Search.line(more, ax, ay, bx, by, total)
    local dx, dy = bx - ax, by - ay
    local row, col = floor((SIZE - ax) / CHUNK), floor((SIZE - ay) / CHUNK)
    local tx, sx, rx = huge, huge, 0
    if dx > 0 then
        tx, sx, rx = (SIZE - row * CHUNK - ax) / dx, CHUNK / dx, -1
    elseif dx < 0 then
        tx, sx, rx = (SIZE - (row + 1) * CHUNK - ax) / dx, -CHUNK / dx, 1
    end
    local ty, sy, ry = huge, huge, 0
    if dy > 0 then
        ty, sy, ry = (SIZE - col * CHUNK - ay) / dy, CHUNK / dy, -1
    elseif dy < 0 then
        ty, sy, ry = (SIZE - (col + 1) * CHUNK - ay) / dy, -CHUNK / dy, 1
    end
    local sum, t = 0, 0
    while true do
        local stop = tx < ty and tx or ty
        if stop > 1 then
            stop = 1
        end
        local r = row < 0 and 0 or row > 15 and 15 or row
        local c = col < 0 and 0 or col > 15 and 15 or col
        sum = sum + more[16 * r + c + 1] * (stop - t)
        if stop >= 1 then
            return sum * total
        end
        t = stop
        if tx < ty then
            row, tx = row + rx, tx + sx
        else
            col, ty = col + ry, ty + sy
        end
    end
end

function Search.area()
    return {tiles = 0, mesh = {}, ox = {}, oy = {}, base = {0}, cross = {}, drops = 0, dropCost = {}, dropSlope = {}, dropJump = {},
            dropTall = {}, dropLift = {}, dropDive = {}, dropLine = {}, reach = {}, hills = {}, wet = false, rated = 0, steep = false,
            leaned = 0, dropFrom = {at = {}, t = {}, x = {}, y = {}}, dropTo = {at = {}, t = {}, x = {}, y = {}}}
end

function Search.add(area, mesh, x, y)
    local tile = area.tiles + 1
    area.tiles = tile
    area.mesh[tile], area.ox[tile], area.oy[tile] = mesh, x, y
    area.base[tile + 1] = area.base[tile] + 3 * mesh.triangles
    return tile
end

function Search.drops(area, tile, gates, budget)
    budget = budget or huge
    local firstTriangle, cornerX, cornerY = area.base[tile] / 3, area.ox[tile], area.oy[tile]
    local dropStarts, dropEnds, drop = area.dropFrom, area.dropTo, area.drops
    local mesh = area.mesh[tile]
    local extraCosts, groundCosts = false, false
    if mesh.chunks then
        extraCosts, groundCosts = Search.chunks(mesh.chunks, mesh.classes)
    end
    local function putDropEnd(dropSide, triangle, x, y)
        dropSide.t[drop], dropSide.x[drop], dropSide.y[drop] = triangle, x, y
        local dropsOfTriangle = dropSide.at[triangle]
        if not dropsOfTriangle then
            dropsOfTriangle = {}
            dropSide.at[triangle] = dropsOfTriangle
        end
        dropsOfTriangle[#dropsOfTriangle + 1] = drop
    end
    for row = 1, gates.drops do
        drop = drop + 1
        putDropEnd(dropStarts, firstTriangle + gates.dt[row], cornerX + gates.dx[row], cornerY + gates.dy[row])
        putDropEnd(dropEnds, firstTriangle + gates.et[row], cornerX + gates.ex[row], cornerY + gates.ey[row])
        local cost = gates.dc[row]
        local length = sqrt((gates.ex[row] - gates.dx[row]) ^ 2 + (gates.ey[row] - gates.dy[row]) ^ 2)
        if gates.dl[row] then
            cost = cost * PACE
            if extraCosts then
                cost = cost + Search.line(extraCosts, gates.dx[row], gates.dy[row], gates.ex[row], gates.ey[row], length)
            end
        elseif gates.dp and gates.dp[row] then
            local linePoints, lineCosts = gates.dp[row], groundCosts
            if gates.dd[row] then
                cost, lineCosts = cost * PACE, extraCosts
            end
            local dropLine = {}
            for i, value in ipairs(linePoints) do
                dropLine[i] = (i % 2 == 1 and cornerX or cornerY) + value
            end
            area.dropLine[drop] = dropLine
            if lineCosts then
                local ax, ay = gates.dx[row], gates.dy[row]
                for i = 1, #linePoints + 2, 2 do
                    local bx, by = linePoints[i] or gates.ex[row], linePoints[i + 1] or gates.ey[row]
                    cost = cost + Search.line(lineCosts, ax, ay, bx, by, sqrt((bx - ax) ^ 2 + (by - ay) ^ 2))
                    ax, ay = bx, by
                end
            end
        elseif gates.dj and gates.dj[row] then
            cost = cost - LEAP + JUMP
            area.dropJump[drop] = true
            if extraCosts then
                cost = cost + Search.line(extraCosts, gates.dx[row], gates.dy[row], gates.ex[row], gates.ey[row], length)
            end
        elseif groundCosts then
            cost = cost + Search.line(groundCosts, gates.dx[row], gates.dy[row], gates.ex[row], gates.ey[row], cost)
        end
        if not (cost >= length) then
            error("a drop of the gate data costs less than its straight length: the data is not from one build", 0)
        end
        area.dropCost[drop] = cost
        area.dropTall[drop] = gates.dz and gates.dz[row] or nil
        area.dropLift[drop], area.dropDive[drop] = gates.dl[row] or nil, gates.dd and gates.dd[row] or nil
        area.dropSlope[drop] = gates.ds and gates.ds[row] or nil
        budget = budget - DROP_WORK
        if budget <= 0 then
            budget = yield()
        end
    end
    area.drops, area.reach, area.hills = drop, {}, {}
    return budget
end

local function connectedParts(mesh, budget)
    local partOf = mesh.part
    if partOf then
        return partOf, budget
    end
    partOf = {}
    local edge, extraLinks, triangleCount = mesh.edge, mesh.more, mesh.triangles
    for triangle = 1, triangleCount do
        partOf[triangle] = 0
    end
    local stack, partCount, sizes = {}, 0, {}
    for triangle = 1, triangleCount do
        if partOf[triangle] == 0 then
            partCount = partCount + 1
            partOf[triangle], sizes[partCount] = partCount, 0
            local stackTop = 1
            stack[1] = triangle
            while stackTop > 0 do
                local current = stack[stackTop]
                stackTop = stackTop - 1
                sizes[partCount] = sizes[partCount] + 1
                for tileEdge = 3 * current - 2, 3 * current do
                    local edgeValue = edge[tileEdge]
                    if edgeValue >= COORDINATE_SPAN and edgeValue < SLOPE_LINK_MARK then
                        local edgeBehind = (edgeValue - edgeValue % (2 * COORDINATE_SPAN)) / (2 * COORDINATE_SPAN)
                        local otherTriangle = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3
                        if partOf[otherTriangle] == 0 then
                            partOf[otherTriangle] = partCount
                            stackTop = stackTop + 1
                            stack[stackTop] = otherTriangle
                        end
                        local linkList = extraLinks[tileEdge]
                        if linkList then
                            for n = 1, #linkList do
                                edgeBehind = (linkList[n] - linkList[n] % 2) / 2
                                otherTriangle = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3
                                if partOf[otherTriangle] == 0 then
                                    partOf[otherTriangle] = partCount
                                    stackTop = stackTop + 1
                                    stack[stackTop] = otherTriangle
                                end
                            end
                        end
                    end
                end
                budget = budget - 0.5
                if budget <= 0 then
                    budget = yield()
                end
            end
        end
    end
    mesh.part, mesh.sizes = partOf, sizes
    return partOf, budget
end

Search.parts = connectedParts

local function rimOfEdge(mesh, triangle, tileEdge)
    local edge, point = mesh.edge, mesh.point
    local vertex = edge[tileEdge]
    if vertex >= COORDINATE_SPAN then
        return nil
    end
    local from, to = point[vertex], point[edge[tileEdge == 3 * triangle and tileEdge - 2 or tileEdge + 1] % COORDINATE_SPAN]
    local fromY, toY = from % COORDINATE_SPAN, to % COORDINATE_SPAN
    local fromX, toX = (from - fromY) / COORDINATE_SPAN - COORDINATE_LIMIT, (to - toY) / COORDINATE_SPAN - COORDINATE_LIMIT
    fromY, toY = fromY - COORDINATE_LIMIT, toY - COORDINATE_LIMIT
    if fromX == toX and (fromX == 0 or fromX == SIZE) then
        return fromX == 0 and 0 or 1, fromY, toY
    elseif fromY == toY and (fromY == 0 or fromY == SIZE) then
        return fromY == 0 and 2 or 3, fromX, toX
    end
end

Search.rimOfEdge = rimOfEdge

local function rimEdges(mesh, budget)
    local rims = mesh.rim
    if rims then
        return rims, budget
    end
    rims = {{}, {}, {}, {}}
    local edge, pieceStart, layer = mesh.edge, mesh.first, mesh.layer
    for piece = 1, mesh.pieces do
        local group = layer[piece]
        for triangle = pieceStart[piece], pieceStart[piece + 1] - 1 do
            for tileEdge = 3 * triangle - 2, 3 * triangle do
                local side, lineFrom, lineTo
                if edge[tileEdge] < COORDINATE_SPAN then
                    side, lineFrom, lineTo = rimOfEdge(mesh, triangle, tileEdge)
                end
                if side then
                    local groupEdges = rims[side + 1][group]
                    if not groupEdges then
                        groupEdges = {}
                        rims[side + 1][group] = groupEdges
                    end
                    local filled = #groupEdges
                    groupEdges[filled + 1], groupEdges[filled + 2], groupEdges[filled + 3] = tileEdge, lineFrom, lineTo
                end
            end
            budget = budget - 0.5
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    mesh.rim = rims
    return rims, budget
end

Search.rims = rimEdges

function Search.rimTriangle(mesh, side, group, placeOnLine, budget)
    local sideEdges
    sideEdges, budget = rimEdges(mesh, budget or huge)
    local groupEdges = sideEdges[side + 1][group]
    for entry = 1, groupEdges and #groupEdges or 0, 3 do
        local lineFrom, lineTo = groupEdges[entry + 1], groupEdges[entry + 2]
        if (lineFrom <= placeOnLine and placeOnLine <= lineTo) or (lineTo <= placeOnLine and placeOnLine <= lineFrom) then
            local tileEdge = groupEdges[entry]
            return (tileEdge + 2 - (tileEdge + 2) % 3) / 3, budget
        end
    end
    return nil, budget
end

function Search.triangle(area, tile, side, group, placeOnLine, budget)
    return Search.rimTriangle(area.mesh[tile], side, group, placeOnLine, budget)
end

function Search.join(area, tileA, tileB, gates, budget)
    budget = budget or huge
    local dx, dy = area.ox[tileB] - area.ox[tileA], area.oy[tileB] - area.oy[tileA]
    local side, axis
    if dy == 0 and (dx == SIZE or dx == -SIZE) then
        side, axis = dx > 0 and 1 or 0, 0
    elseif dx == 0 and (dy == SIZE or dy == -SIZE) then
        side, axis = dy > 0 and 3 or 2, 1
    else
        error("the two tiles are not next to each other", 0)
    end
    local rimA, rimB
    rimA, budget = rimEdges(area.mesh[tileA], budget)
    rimB, budget = rimEdges(area.mesh[tileB], budget)
    rimA, rimB = rimA[side + 1], rimB[(side % 2 == 0 and side + 1 or side - 1) + 1]
    local lineCoordinate = (axis == 0 and area.ox[tileA] or area.oy[tileA]) + (side % 2 == 1 and SIZE or 0)
    local alongOrigin = axis == 0 and area.oy[tileA] or area.ox[tileA]
    local baseA, baseB, crossLinks = area.base[tileA], area.base[tileB], area.cross

    local function addCrossPortal(areaEdge, edgeBehind, endFrom, endTo, low, high, jump)
        if endFrom > endTo then
            low, high = high, low
        end
        local linkList = crossLinks[areaEdge]
        if not linkList then
            linkList = {}
            crossLinks[areaEdge] = linkList
        end
        local filled = #linkList
        if filled >= 6 * (LINKS_PER_EDGE - FIRST_TILE_LINE_LINK) then
            error("an edge on a tile line has more links than the search can number", 0)
        end
        linkList[filled + 1], linkList[filled + 6] = edgeBehind, jump and 1 or 0
        if axis == 0 then
            linkList[filled + 2], linkList[filled + 3], linkList[filled + 4], linkList[filled + 5] = lineCoordinate, low + alongOrigin,
                    lineCoordinate, high + alongOrigin
        else
            linkList[filled + 2], linkList[filled + 3], linkList[filled + 4], linkList[filled + 5] = low + alongOrigin, lineCoordinate,
                    high + alongOrigin, lineCoordinate
        end
    end

    local rows = {}
    for i = 1, gates.rows do
        if gates.side[i] == side then
            rows[#rows + 1] = i
        end
    end
    local group, otherGroup, jump, rowFrom, rowTo = gates.group, gates.other, gates.jump, gates.from, gates.to
    table.sort(rows, function(rowA, rowB)
        if group[rowA] ~= group[rowB] then
            return group[rowA] < group[rowB]
        end
        if otherGroup[rowA] ~= otherGroup[rowB] then
            return otherGroup[rowA] < otherGroup[rowB]
        end
        if jump[rowA] ~= jump[rowB] then
            return jump[rowB]
        end
        if rowFrom[rowA] ~= rowFrom[rowB] then
            return rowFrom[rowA] < rowFrom[rowB]
        end
        return rowA < rowB
    end)
    local n = 1
    while n <= #rows do
        local row = rows[n]
        local low, high = rowFrom[row], rowTo[row]
        while n < #rows do
            local nextRow = rows[n + 1]
            if group[nextRow] ~= group[row] or otherGroup[nextRow] ~= otherGroup[row] or jump[nextRow] ~= jump[row]
                    or rowFrom[nextRow] ~= high then
                break
            end
            high = rowTo[nextRow]
            n = n + 1
        end
        n = n + 1
        local covered, uncovered = 0, 0
        local edgesA, edgesB = rimA[group[row]] or {}, rimB[otherGroup[row]] or {}
        for entryA = 1, #edgesA, 3 do
            local a0, a1 = edgesA[entryA + 1], edgesA[entryA + 2]
            local lowA, highA = a0 < a1 and a0 or a1, a0 < a1 and a1 or a0
            if lowA < low then
                lowA = low
            end
            if highA > high then
                highA = high
            end
            if highA > lowA then
                covered, uncovered = covered + highA - lowA, uncovered + highA - lowA
                for entryB = 1, #edgesB, 3 do
                    local b0, b1 = edgesB[entryB + 1], edgesB[entryB + 2]
                    local commonLow, commonHigh = b0 < b1 and b0 or b1, b0 < b1 and b1 or b0
                    if commonLow < lowA then
                        commonLow = lowA
                    end
                    if commonHigh > highA then
                        commonHigh = highA
                    end
                    if commonHigh > commonLow then
                        uncovered = uncovered - (commonHigh - commonLow)
                        addCrossPortal(baseA + edgesA[entryA], baseB + edgesB[entryB], a0, a1, commonLow, commonHigh, jump[row])
                        addCrossPortal(baseB + edgesB[entryB], baseA + edgesA[entryA], b0, b1, commonLow, commonHigh, jump[row])
                    end
                end
            end
            budget = budget - 1
            if budget <= 0 then
                budget = yield()
            end
        end
        if covered ~= high - low or uncovered ~= 0 then
            error("the gate data and the maps of two tiles do not agree", 0)
        end
    end
    return budget
end

local function tileOf(area, areaEdge)
    local base, tile = area.base, area.tiles
    while base[tile] >= areaEdge do
        tile = tile - 1
    end
    return tile
end

local function lineSeparates(ax, ay, bx, by, cx, cy, x0, x1, y0, y1)
    local nx, ny = ay - by, bx - ax
    local normalA, normalC = nx * ax + ny * ay, nx * cx + ny * cy
    local low = (nx > 0 and nx * x0 or nx * x1) + (ny > 0 and ny * y0 or ny * y1)
    local high = (nx > 0 and nx * x1 or nx * x0) + (ny > 0 and ny * y1 or ny * y0)
    if normalA <= normalC then
        return high < normalA or low > normalC
    end
    return high < normalC or low > normalA
end

local function triangleExtraCost(mesh, triangle, extraCosts, highestCost)
    local edge, point = mesh.edge, mesh.point
    local packedPoint = point[edge[3 * triangle - 2] % COORDINATE_SPAN]
    local y1 = packedPoint % COORDINATE_SPAN
    local x1 = (packedPoint - y1) / COORDINATE_SPAN - COORDINATE_LIMIT
    packedPoint = point[edge[3 * triangle - 1] % COORDINATE_SPAN]
    local y2 = packedPoint % COORDINATE_SPAN
    local x2 = (packedPoint - y2) / COORDINATE_SPAN - COORDINATE_LIMIT
    packedPoint = point[edge[3 * triangle] % COORDINATE_SPAN]
    local y3 = packedPoint % COORDINATE_SPAN
    local x3 = (packedPoint - y3) / COORDINATE_SPAN - COORDINATE_LIMIT
    y1, y2, y3 = y1 - COORDINATE_LIMIT, y2 - COORDINATE_LIMIT, y3 - COORDINATE_LIMIT
    local firstRow = floor((SIZE - math.max(x1, x2, x3)) / CHUNK)
    local lastRow = floor((SIZE - math.min(x1, x2, x3)) / CHUNK)
    local firstColumn = floor((SIZE - math.max(y1, y2, y3)) / CHUNK)
    local lastColumn = floor((SIZE - math.min(y1, y2, y3)) / CHUNK)
    firstRow, lastRow = firstRow < 0 and 0 or firstRow, lastRow > 15 and 15 or lastRow
    firstColumn, lastColumn = firstColumn < 0 and 0 or firstColumn, lastColumn > 15 and 15 or lastColumn
    local highest, work = 0, 0
    for row = firstRow, lastRow do
        for column = firstColumn, lastColumn do
            local value = extraCosts[16 * row + column + 1]
            if value > highest then
                work = work + 1
                local squareX0, squareX1 = SIZE - (row + 1) * CHUNK, SIZE - row * CHUNK
                local squareY0, squareY1 = SIZE - (column + 1) * CHUNK, SIZE - column * CHUNK
                if not (lineSeparates(x1, y1, x2, y2, x3, y3, squareX0, squareX1, squareY0, squareY1)
                        or lineSeparates(x2, y2, x3, y3, x1, y1, squareX0, squareX1, squareY0, squareY1)
                        or lineSeparates(x3, y3, x1, y1, x2, y2, squareX0, squareX1, squareY0, squareY1)) then
                    highest = value
                    if highest >= highestCost then
                        return highest, work
                    end
                end
            end
        end
    end
    return highest, work
end

local function prepareRates(area, budget)
    if area.rated == area.tiles then
        return budget
    end
    local wet = false
    for tile = 1, area.tiles do
        local mesh = area.mesh[tile]
        if mesh.rate == nil or mesh.rated ~= Search.RATED then
            local swim, footOnly, pieceStart, rateList = mesh.swim, PACE > 1 and mesh.foot, mesh.first, false
            local inLava = mesh.lava or {}
            local extraCosts = mesh.chunks and Search.chunks(mesh.chunks, mesh.classes) or false
            local highestCost = 0
            for k = 1, extraCosts and 256 or 0 do
                highestCost = extraCosts[k] > highestCost and extraCosts[k] or highestCost
            end
            for piece = 1, mesh.pieces do
                if swim[piece] or (footOnly and footOnly[piece]) or inLava[piece] or extraCosts then
                    rateList = rateList or {}
                end
            end
            local lowestRate = huge
            for piece = 1, rateList and mesh.pieces or 0 do
                local rate = (swim[piece] and SWIM or footOnly and footOnly[piece] and PACE or 1) * (inLava[piece] and LAVA or 1)
                if extraCosts then
                    for triangle = pieceStart[piece], pieceStart[piece + 1] - 1 do
                        local value, work = triangleExtraCost(mesh, triangle, extraCosts, highestCost)
                        value = rate + value
                        rateList[triangle] = value
                        lowestRate = value < lowestRate and value or lowestRate
                        budget = budget - (1 + work) / 16
                        if budget <= 0 then
                            budget = yield()
                        end
                    end
                else
                    for triangle = pieceStart[piece], pieceStart[piece + 1] - 1 do
                        rateList[triangle] = rate
                    end
                    lowestRate = rate < lowestRate and rate or lowestRate
                    budget = budget - (pieceStart[piece + 1] - pieceStart[piece]) / 64
                    if budget <= 0 then
                        budget = yield()
                    end
                end
            end
            mesh.rate, mesh.rated, mesh.least = rateList, Search.RATED, rateList and lowestRate or 1
        end
        wet = wet or mesh.rate ~= false
    end
    local leastRate = (AVOID_HIGH_LEVEL or AVOID_HOSTILE) and huge or 1
    for tile = 1, leastRate > 1 and area.tiles or 0 do
        leastRate = area.mesh[tile].least < leastRate and area.mesh[tile].least or leastRate
    end
    local dropStarts, dropEnds = area.dropFrom, area.dropTo
    local dropsToScan = leastRate > 1 and area.drops or 0
    for drop = 1, dropsToScan do
        local dx, dy = dropEnds.x[drop] - dropStarts.x[drop], dropEnds.y[drop] - dropStarts.y[drop]
        local length = sqrt(dx * dx + dy * dy)
        if length > 0 and area.dropCost[drop] < leastRate * length then
            leastRate = area.dropCost[drop] / length
        end
    end
    if dropsToScan > 0 then
        budget = budget - dropsToScan / 64
        if budget <= 0 then
            budget = yield()
        end
    end
    area.wet, area.rated, area.least = wet, area.tiles, leastRate > 1 and leastRate or 1
    return budget
end

local function rateOf(area, triangle)
    local tile = tileOf(area, 3 * triangle)
    local rateList = area.mesh[tile].rate
    return rateList and rateList[triangle - area.base[tile] / 3] or 1
end

local OUTSIDE, INSIDE, IN_WATER = 0, 1, 2
local function surroundingsOf(area, triangle)
    local tile = tileOf(area, 3 * triangle)
    local mesh = area.mesh[tile]
    local first, low, high = mesh.first, 1, mesh.pieces
    triangle = triangle - area.base[tile] / 3
    while low < high do
        local middle = floor((low + high + 1) / 2)
        if first[middle] <= triangle then
            low = middle
        else
            high = middle - 1
        end
    end
    return mesh.swim[low] and IN_WATER or mesh.foot and mesh.foot[low] and INSIDE or OUTSIDE
end

function Search.addInside(route, from, to)
    local count = route.insides
    if to <= from then
        return
    elseif count > 0 and from - route.insideTo[count] < 1 then
        route.insideTo[count] = to
    else
        route.insides, route.insideFrom[count + 1], route.insideTo[count + 1] = count + 1, from, to
    end
end

local function insideRecorder(route)
    local insideStart, waterStart
    local onlyWater = true
    local function enter(surroundings, length)
        if surroundings == IN_WATER then
            waterStart = waterStart or length
            return
        end
        if onlyWater then
            route.waterAtStart, onlyWater = length, false
        end
        if surroundings == INSIDE then
            insideStart = insideStart or length
        elseif insideStart then
            Search.addInside(route, insideStart, waterStart or length)
            insideStart = nil
        end
        waterStart = nil
    end
    local function finish(length)
        if onlyWater then
            route.waterAtStart = length
        end
        route.waterAtEnd = waterStart and length - waterStart or 0
        if insideStart then
            Search.addInside(route, insideStart, waterStart or length)
        end
    end
    return enter, finish
end

function Search.addInsidesOf(route, piece, lengthBefore, reversed)
    local waterBefore, waterAfter = piece.waterAtStart, piece.waterAtEnd
    if reversed then
        waterBefore, waterAfter = waterAfter, waterBefore
    end
    local isOnlyWater = waterBefore > piece.length - 1
    for k = reversed and piece.insides or 1, reversed and 1 or piece.insides, reversed and -1 or 1 do
        local from, to = piece.insideFrom[k], piece.insideTo[k]
        if reversed then
            from, to = piece.length - to, piece.length - from
        end
        if route.insideGoesOn and from - waterBefore < 1 then
            route.insideTo[route.insides] = lengthBefore + to
        else
            Search.addInside(route, lengthBefore + from, lengthBefore + to)
        end
        route.insideGoesOn = piece.length - waterAfter - to < 1
    end
    if piece.insides == 0 and not isOnlyWater then
        route.insideGoesOn = false
    end
    if route.onlyWater then
        route.waterAtStart = lengthBefore + waterBefore
    end
    route.waterAtEnd = isOnlyWater and route.waterAtEnd + piece.length or waterAfter
    route.onlyWater = route.onlyWater and isOnlyWater
end

local function edgeEnds(area, areaEdge)
    local tile = tileOf(area, areaEdge)
    local tileEdge = areaEdge - area.base[tile]
    local mesh = area.mesh[tile]
    local edge, point = mesh.edge, mesh.point
    local packedP = point[edge[tileEdge] % COORDINATE_SPAN]
    local packedQ = point[edge[tileEdge % 3 == 0 and tileEdge - 2 or tileEdge + 1] % COORDINATE_SPAN]
    local py, qy = packedP % COORDINATE_SPAN, packedQ % COORDINATE_SPAN
    local shiftX, shiftY = area.ox[tile] - COORDINATE_LIMIT, area.oy[tile] - COORDINATE_LIMIT
    return (packedP - py) / COORDINATE_SPAN + shiftX, py + shiftY, (packedQ - qy) / COORDINATE_SPAN + shiftX, qy + shiftY
end

local function portalOf(area, halfPortal)
    local linkNumber = halfPortal % LINKS_PER_EDGE
    local areaEdge = (halfPortal - linkNumber) / LINKS_PER_EDGE
    if linkNumber >= FIRST_TILE_LINE_LINK then
        local crossList = area.cross[areaEdge]
        local entry = 6 * (linkNumber - FIRST_TILE_LINE_LINK)
        return crossList[entry + 2], crossList[entry + 3], crossList[entry + 4], crossList[entry + 5], crossList[entry + 1],
                crossList[entry + 6] == 1
    end
    local tile = tileOf(area, areaEdge)
    local mesh = area.mesh[tile]
    local tileEdge = areaEdge - area.base[tile]
    local linkValue
    if linkNumber == 0 then
        local edgeValue = mesh.edge[tileEdge]
        linkValue = (edgeValue - edgeValue % COORDINATE_SPAN) / COORDINATE_SPAN
    else
        linkValue = mesh.more[tileEdge][linkNumber]
    end
    local px, py, qx, qy = edgeEnds(area, areaEdge)
    return px, py, qx, qy, area.base[tile] + (linkValue - linkValue % 2) / 2, linkValue % 2 == 1
end

local function edgeLinks(area, tile, tileEdge, out)
    local mesh = area.mesh[tile]
    local base = area.base[tile]
    local areaEdge = base + tileEdge
    local edgeValue = mesh.edge[tileEdge]
    local crossList = area.cross[areaEdge]
    local count = 0
    if edgeValue >= COORDINATE_SPAN and edgeValue < SLOPE_LINK_MARK then
        local px, py, qx, qy = edgeEnds(area, areaEdge)
        local linkValue = (edgeValue - edgeValue % COORDINATE_SPAN) / COORDINATE_SPAN
        out[1], out[2], out[3], out[4], out[5], out[6] = areaEdge * LINKS_PER_EDGE, base + (linkValue - linkValue % 2) / 2, px, py, qx, qy
        count = 1
        local extraLinks = mesh.more[tileEdge]
        if extraLinks then
            for n = 1, #extraLinks do
                local entry = 6 * count
                linkValue = extraLinks[n]
                out[entry + 1], out[entry + 2], out[entry + 3], out[entry + 4], out[entry + 5],
                        out[entry + 6] = areaEdge * LINKS_PER_EDGE + n, base + (linkValue - linkValue % 2) / 2, px, py, qx, qy
                count = count + 1
            end
        end
    end
    if crossList then
        for n = 0, #crossList / 6 - 1 do
            local entry, source = 6 * count, 6 * n
            out[entry + 1], out[entry + 2], out[entry + 3], out[entry + 4], out[entry + 5],
                    out[entry + 6] = areaEdge * LINKS_PER_EDGE + FIRST_TILE_LINE_LINK + n, crossList[source + 1], crossList[source + 2],
                    crossList[source + 3], crossList[source + 4], crossList[source + 5]
            count = count + 1
        end
    end
    return count
end

local function endsMount(rate)
    return rate ~= 1 and rate ~= AVOID_FACTOR and rate ~= LAVA and rate ~= LAVA + (AVOID_FACTOR - 1)
end

local function heatOf(rate)
    return (rate == LAVA or rate == LAVA + (AVOID_FACTOR - 1)) and LAVA or 1
end

local function owedAfter(owed, rate, length, mostOwed)
    if endsMount(rate) then
        return 0
    end
    owed = owed + (PACE - 1) * heatOf(rate) * length
    return owed < mostOwed and owed or mostOwed
end

local function costAgainst(cost, owed, owedByOther)
    return owed > owedByOther and cost + owed - owedByOther or cost
end

local function distance(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end

local function positionOnLine(px, py, qx, qy, x, y)
    local ex, ey = qx - px, qy - py
    return ((x - px) * ex + (y - py) * ey) / (ex * ex + ey * ey)
end

local function prepareLeans(area, budget)
    if area.leaned == area.tiles then
        return budget
    end
    local steep = false
    for tile = 1, area.tiles do
        local mesh = area.mesh[tile]
        if mesh.lean == nil then
            local turn, wide, pieceStart, leanList = mesh.turn, mesh.wide, mesh.first, false
            local leanX, leanY, leanLimit = {}, {}, {}
            for piece = 1, mesh.pieces do
                if turn[piece] >= 0 then
                    leanList = leanList or {}
                    local angle = 2 * pi * turn[piece] / 65536
                    leanX[piece], leanY[piece], leanLimit[piece] = cos(angle), sin(angle), -sin(2 * pi * (wide[piece] + 0.5) / 65536)
                end
            end
            for piece = 1, leanList and mesh.pieces or 0 do
                local slopePiece = turn[piece] >= 0 and piece
                for triangle = pieceStart[piece], pieceStart[piece + 1] - 1 do
                    leanList[triangle] = slopePiece
                end
                budget = budget - (pieceStart[piece + 1] - pieceStart[piece]) / 64
                if budget <= 0 then
                    budget = yield()
                end
            end
            mesh.lean, mesh.leanX, mesh.leanY, mesh.leanLimit = leanList, leanX, leanY, leanLimit
        end
        steep = steep or mesh.lean ~= false
    end
    area.steep, area.leaned = steep, area.tiles
    return budget
end

local function leanOf(area, triangle)
    local tile = tileOf(area, 3 * triangle)
    local mesh = area.mesh[tile]
    local slopePiece = mesh.lean and mesh.lean[triangle - area.base[tile] / 3]
    if slopePiece then
        return mesh.leanX[slopePiece], mesh.leanY[slopePiece], mesh.leanLimit[slopePiece]
    end
end

local function newPolygon()
    return {triangle = {}, entry = {}, parent = {}, back = {}}
end

local function polygonAround(area, triangle, wet, polygon)
    local triangles = polygon.triangle
    triangles[1] = triangle
    local tile = tileOf(area, 3 * triangle)
    local mesh, firstEdge = area.mesh[tile], area.base[tile]
    local merged = mesh.merged
    if not merged or byte(merged, triangle - firstEdge / 3) == 0 then
        return 1
    end
    local edge, rateList = mesh.edge, wet and mesh.rate
    local entry, parent, back = polygon.entry, polygon.parent, polygon.back
    back[1] = 0
    local count, done = 1, 0
    while done < count do
        done = done + 1
        local tileTriangle = triangles[done] - firstEdge / 3
        local mask, bit = byte(merged, tileTriangle), 1
        for tileEdge = 3 * tileTriangle - 2, 3 * tileTriangle do
            if mask % (2 * bit) >= bit and tileEdge ~= back[done] then
                local twin = (edge[tileEdge] - edge[tileEdge] % (2 * COORDINATE_SPAN)) / (2 * COORDINATE_SPAN)
                local otherTriangle = (twin + 2 - (twin + 2) % 3) / 3
                if not rateList or rateList[otherTriangle] == rateList[tileTriangle] then
                    count = count + 1
                    triangles[count], entry[count], parent[count], back[count] = firstEdge / 3 + otherTriangle, firstEdge + tileEdge, done,
                            twin
                end
            end
            bit = 2 * bit
        end
    end
    return count
end

local function coneAdmits(leanX, leanY, leanLimit, ax, ay, bx, by, backward)
    local dx, dy = bx - ax, by - ay
    if backward then
        dx, dy = -dx, -dy
    end
    return dx * leanX + dy * leanY <= (leanLimit + 1e-9) * sqrt(dx * dx + dy * dy)
end

local function edgeTurnPoints(area, areaEdge)
    local px, py, qx, qy = edgeEnds(area, areaEdge)
    local ex, ey = qx - px, qy - py
    local count = sqrt(ex * ex + ey * ey) / SLOPE_TURN_SPACING
    count = count - count % 1 + (count % 1 > 0 and 1 or 0)
    if count < 1 then
        count = 1
    end
    return px, py, ex, ey, count
end

local function slopeFoot(area, triangle, x, y, upward)
    local wayX, wayY = leanOf(area, triangle)
    if not upward then
        wayX, wayY = -wayX, -wayY
    end
    local tile = tileOf(area, 3 * triangle)
    local nearest, footEdge, footX, footY
    for areaEdge = 3 * triangle - 2, 3 * triangle do
        local px, py, qx, qy = edgeEnds(area, areaEdge)
        local ex, ey = qx - px, qy - py
        local crossProduct = wayX * ey - wayY * ex
        if crossProduct ~= 0 then
            local wayLength = ((px - x) * ey - (py - y) * ex) / crossProduct
            local position = ((px - x) * wayY - (py - y) * wayX) / crossProduct
            if wayLength > 1e-9 and position >= 0 and position <= 1 and (not nearest or wayLength < nearest) then
                nearest, footEdge, footX, footY = wayLength, areaEdge, px + position * ex, py + position * ey
            end
        end
    end
    if footEdge and area.mesh[tile].edge[footEdge - area.base[tile]] >= SLOPE_LINK_MARK then
        return footEdge, footX, footY, nearest
    end
end

local function nodePoint(area, node, placeX, placeY, backward, goalX, goalY)
    local turnPoint = node % TURN_POINTS_PER_EDGE
    if turnPoint == PLACE_TURN_POINT then
        return placeX, placeY
    elseif turnPoint == PLACE_FOOT_TURN_POINT or turnPoint == GOAL_FOOT_TURN_POINT then
        local areaEdge = (node - turnPoint) / TURN_POINTS_PER_EDGE
        local _, footX, footY
        if turnPoint == PLACE_FOOT_TURN_POINT then
            _, footX, footY = slopeFoot(area, (areaEdge + 2 - (areaEdge + 2) % 3) / 3, placeX, placeY, backward)
        else
            _, footX, footY = slopeFoot(area, (areaEdge + 2 - (areaEdge + 2) % 3) / 3, goalX, goalY, not backward)
        end
        return footX, footY
    end
    local px, py, ex, ey, count = edgeTurnPoints(area, (node - turnPoint) / TURN_POINTS_PER_EDGE)
    local position = (turnPoint + 0.5) / count
    return px + position * ex, py + position * ey
end

local function slopeLinkEdges(area, tile, tileEdge, out)
    local mesh, base = area.mesh[tile], area.base[tile]
    local edgeValue = mesh.edge[tileEdge]
    local count = 0
    if edgeValue >= SLOPE_LINK_MARK then
        local linkValue = (edgeValue - SLOPE_LINK_MARK - edgeValue % COORDINATE_SPAN) / COORDINATE_SPAN
        if linkValue % 2 == 0 then
            count = 1
            out[1] = base + linkValue / 2
        end
    end
    local steepLinks = mesh.steep[tileEdge]
    if type(steepLinks) == "table" then
        for n = 1, #steepLinks do
            if steepLinks[n] % 2 == 0 then
                count = count + 1
                out[count] = base + steepLinks[n] / 2
            end
        end
    elseif steepLinks and steepLinks % 2 == 0 then
        count = count + 1
        out[count] = base + steepLinks / 2
    end
    return count
end

local function isOnEdge(px, py, qx, qy, x, y)
    local ex, ey = qx - px, qy - py
    local lengthSquared = ex * ex + ey * ey
    if lengthSquared == 0 then
        return false
    end
    local position = ((x - px) * ex + (y - py) * ey) / lengthSquared
    local offLine = ex * (y - py) - ey * (x - px)
    return position >= -1e-9 and position <= 1 + 1e-9 and offLine * offLine <= 1e-12 * lengthSquared
end

local function newCrossing()
    return {legs = 0, id = {}, x = {}, y = {}, d = {}, rate = {}, hosts = 0, host = {}, lands = 0, land = {}}
end

local turnPointsLooked = 0
local function addLegs(area, triangle, x, y, backward, crossing)
    local tile = tileOf(area, 3 * triangle)
    local mesh, base = area.mesh[tile], area.base[tile]
    local slopePiece = mesh.lean[triangle - base / 3]
    local leanX, leanY, leanLimit = mesh.leanX[slopePiece], mesh.leanY[slopePiece], mesh.leanLimit[slopePiece] + 1e-9
    if backward then
        leanX, leanY = -leanX, -leanY
    end
    local edge, point = mesh.edge, mesh.point
    local edgeBase = 3 * triangle - 3 - base
    local shiftX, shiftY = area.ox[tile] - COORDINATE_LIMIT, area.oy[tile] - COORDINATE_LIMIT
    local edgeValue1, edgeValue2, edgeValue3 = edge[edgeBase + 1], edge[edgeBase + 2], edge[edgeBase + 3]
    local packedPoint = point[edgeValue1 % COORDINATE_SPAN]
    local y1 = packedPoint % COORDINATE_SPAN
    local x1 = (packedPoint - y1) / COORDINATE_SPAN + shiftX
    packedPoint = point[edgeValue2 % COORDINATE_SPAN]
    local y2 = packedPoint % COORDINATE_SPAN
    local x2 = (packedPoint - y2) / COORDINATE_SPAN + shiftX
    packedPoint = point[edgeValue3 % COORDINATE_SPAN]
    local y3 = packedPoint % COORDINATE_SPAN
    local x3 = (packedPoint - y3) / COORDINATE_SPAN + shiftX
    y1, y2, y3 = y1 + shiftY, y2 + shiftY, y3 + shiftY
    local nodes, nodeX, nodeY, legCost = crossing.id, crossing.x, crossing.y, crossing.d
    local legCount = crossing.legs
    local rate = area.wet and rateOf(area, triangle) or 1
    for k = 1, 3 do
        local edgeValue, px, py, qx, qy = edgeValue1, x1, y1, x2, y2
        if k == 2 then
            edgeValue, px, py, qx, qy = edgeValue2, x2, y2, x3, y3
        elseif k == 3 then
            edgeValue, px, py, qx, qy = edgeValue3, x3, y3, x1, y1
        end
        if edgeValue >= SLOPE_LINK_MARK then
            local ex, ey = qx - px, qy - py
            local count = sqrt(ex * ex + ey * ey) / SLOPE_TURN_SPACING
            count = count - count % 1 + (count % 1 > 0 and 1 or 0)
            if count < 1 then
                count = 1
            end
            turnPointsLooked = turnPointsLooked + count
            local firstNode = TURN_POINTS_PER_EDGE * (base + edgeBase + k)
            for turnPoint = 0, count - 1 do
                local position = (turnPoint + 0.5) / count
                local turnX, turnY = px + position * ex, py + position * ey
                local dx, dy = turnX - x, turnY - y
                local length = sqrt(dx * dx + dy * dy)
                if length > 1e-9 and dx * leanX + dy * leanY <= leanLimit * length then
                    legCount = legCount + 1
                    nodes[legCount], nodeX[legCount], nodeY[legCount], legCost[legCount] = firstNode + turnPoint, turnX, turnY,
                            rate * length
                end
            end
        end
    end
    for leg = crossing.legs + 1, MOUNT_COST > 0 and legCount or 0 do
        crossing.rate[leg] = rate
    end
    crossing.legs = legCount
end

local edgesBehindSlope = {}
local function crossSlopeEdge(area, areaEdge, x, y, backward, crossing)
    crossing.legs, crossing.hosts, crossing.lands = 0, 0, 0
    local tile = tileOf(area, areaEdge)
    local base, lean = area.base[tile], area.mesh[tile].lean
    for n = 1, slopeLinkEdges(area, tile, areaEdge - base, edgesBehindSlope) do
        local edgeBehind = edgesBehindSlope[n]
        local triangle = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3
        if lean[triangle - base / 3] then
            crossing.hosts = crossing.hosts + 1
            crossing.host[crossing.hosts] = triangle
            addLegs(area, triangle, x, y, backward, crossing)
        else
            crossing.lands = crossing.lands + 1
            crossing.land[crossing.lands] = triangle
        end
    end
end

local function borderNodes(area, triangle, nodeList)
    local nodes, nodeX, nodeY = nodeList.id, nodeList.x, nodeList.y
    local tile = tileOf(area, 3 * triangle)
    local mesh, base = area.mesh[tile], area.base[tile]
    local edge, steepLinks = mesh.edge, mesh.steep
    local n = 0
    for areaEdge = 3 * triangle - 2, 3 * triangle do
        if edge[areaEdge - base] >= SLOPE_LINK_MARK or steepLinks[areaEdge - base] then
            local px, py, ex, ey, count = edgeTurnPoints(area, areaEdge)
            for turnPoint = 0, count - 1 do
                local position = (turnPoint + 0.5) / count
                n = n + 1
                nodes[n], nodeX[n], nodeY[n] = TURN_POINTS_PER_EDGE * areaEdge + turnPoint, px + position * ex, py + position * ey
            end
        end
    end
    return n
end

local function trianglesBeside(area, triangle, x, y)
    if not (area.steep and leanOf(area, triangle)) then
        return nil
    end
    local beside
    for areaEdge = 3 * triangle - 2, 3 * triangle do
        local px, py, qx, qy = edgeEnds(area, areaEdge)
        if isOnEdge(px, py, qx, qy, x, y) then
            local tile = tileOf(area, areaEdge)
            for n = 1, slopeLinkEdges(area, tile, areaEdge - area.base[tile], edgesBehindSlope) do
                beside = beside or {}
                beside[(edgesBehindSlope[n] + 2 - (edgesBehindSlope[n] + 2) % 3) / 3] = true
            end
        end
    end
    return beside
end

local function reachedParts(area, startPart, backward, triangle, budget, extraParts, placeX, placeY)
    local cacheKey = not extraParts and not placeX and (backward and -startPart or startPart)
    local reached = cacheKey and area.reach[cacheKey]
    if reached then
        return reached, budget
    end
    local mesh = area.mesh[1]
    local partOf = mesh.part
    local dropStartTriangle, dropEndTriangle = area.dropFrom.t, area.dropTo.t
    if backward then
        dropStartTriangle, dropEndTriangle = dropEndTriangle, dropStartTriangle
    end
    local dropTargets = {}
    for drop = 1, area.drops do
        local targets = dropTargets[partOf[dropStartTriangle[drop]]]
        if not targets then
            targets = {}
            dropTargets[partOf[dropStartTriangle[drop]]] = targets
        end
        targets[#targets + 1] = partOf[dropEndTriangle[drop]]
    end
    reached = {[startPart] = true}
    local partStack, partTop = {startPart}, 1
    for part in pairs(extraParts or reached) do
        if not reached[part] then
            reached[part] = true
            partTop = partTop + 1
            partStack[partTop] = part
        end
    end
    local nodeStack, nodeTop, nodeDone = {}, 0, {}
    local crossing = newCrossing()
    local function openPart(part)
        if not reached[part] then
            reached[part] = true
            partTop = partTop + 1
            partStack[partTop] = part
        end
    end
    local function addEdgeNodes(areaEdge)
        local _, _, _, _, turnPoints = edgeTurnPoints(area, areaEdge)
        for turnPoint = 0, turnPoints - 1 do
            if not nodeDone[TURN_POINTS_PER_EDGE * areaEdge + turnPoint] then
                nodeDone[TURN_POINTS_PER_EDGE * areaEdge + turnPoint] = true
                nodeTop = nodeTop + 1
                nodeStack[nodeTop] = TURN_POINTS_PER_EDGE * areaEdge + turnPoint
            end
        end
    end
    local inSlope = area.steep and leanOf(area, triangle)
    if inSlope and placeX then
        local function addNode(node)
            if not nodeDone[node] then
                nodeDone[node] = true
                nodeTop = nodeTop + 1
                nodeStack[nodeTop] = node
            end
        end
        crossing.legs = 0
        addLegs(area, triangle, placeX, placeY, backward, crossing)
        for n = 1, crossing.legs do
            addNode(crossing.id[n])
        end
        for areaEdge = 3 * triangle - 2, 3 * triangle do
            local ax, ay, bx, by = edgeEnds(area, areaEdge)
            if isOnEdge(ax, ay, bx, by, placeX, placeY) then
                addNode(TURN_POINTS_PER_EDGE * areaEdge + PLACE_TURN_POINT)
            end
        end
        local footEdge = slopeFoot(area, triangle, placeX, placeY, backward)
        if footEdge then
            addNode(TURN_POINTS_PER_EDGE * footEdge + PLACE_FOOT_TURN_POINT)
        end
    elseif inSlope then
        local edgesBehind = {}
        for areaEdge = 3 * triangle - 2, 3 * triangle do
            addEdgeNodes(areaEdge)
            for n = 1, slopeLinkEdges(area, 1, areaEdge, edgesBehind) do
                local otherTriangle = (edgesBehind[n] + 2 - (edgesBehind[n] + 2) % 3) / 3
                if leanOf(area, otherTriangle) then
                    reached[partOf[otherTriangle]] = true
                    for otherEdge = 3 * otherTriangle - 2, 3 * otherTriangle do
                        addEdgeNodes(otherEdge)
                    end
                else
                    openPart(partOf[otherTriangle])
                end
            end
        end
    end
    while partTop > 0 or nodeTop > 0 do
        if partTop > 0 then
            local part = partStack[partTop]
            partTop = partTop - 1
            local targets = dropTargets[part]
            for n = 1, targets and #targets or 0 do
                openPart(targets[n])
            end
        else
            local node = nodeStack[nodeTop]
            nodeTop = nodeTop - 1
            local x, y = nodePoint(area, node, placeX, placeY, backward)
            crossSlopeEdge(area, (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE, x, y, backward, crossing)
            for n = 1, crossing.legs do
                if not nodeDone[crossing.id[n]] then
                    nodeDone[crossing.id[n]] = true
                    nodeTop = nodeTop + 1
                    nodeStack[nodeTop] = crossing.id[n]
                end
            end
            for n = 1, crossing.hosts do
                reached[partOf[crossing.host[n]]] = true
            end
            for n = 1, crossing.lands do
                openPart(partOf[crossing.land[n]])
            end
            budget = budget - crossing.legs / 8
        end
        budget = budget - 1
        if budget <= 0 then
            budget = yield()
        end
    end
    if not cacheKey then
        return reached, budget
    end
    if inSlope then
        area.hills[#area.hills + 1] = cacheKey
        if #area.hills > 8 then
            for n = 1, #area.hills do
                area.reach[area.hills[n]] = nil
            end
            area.hills = {cacheKey}
        end
    end
    area.reach[cacheKey] = reached
    return reached, budget
end

local function slopeGoalLinked(area, reached, kept, triangle, x, y, budget)
    local partOf = area.mesh[1].part
    local reachedBack
    reachedBack, budget = reachedParts(area, partOf[triangle], not kept.back, triangle, budget, nil, x, y)
    if reachedBack[partOf[kept.triangle]] then
        return true, budget
    end
    for part in pairs(reachedBack) do
        if reached[part] then
            return true, budget
        end
    end
    return false, budget
end

local function nonNegativePart(f0, f1)
    if f0 >= -EPSILON and f1 >= -EPSILON then
        return 0, 1
    end
    if f0 < -EPSILON and f1 < -EPSILON then
        return 1, 0
    end
    local zero = f0 / (f0 - f1)
    if f0 >= -EPSILON then
        return 0, zero
    end
    return zero, 1
end

local function lowerLimit(rootX, rootY, ax, ay, bx, by, targetX, targetY)
    local dx, dy = bx - ax, by - ay
    local sideOfRoot = dx * (rootY - ay) - dy * (rootX - ax)
    local sideOfTarget = dx * (targetY - ay) - dy * (targetX - ax)
    if sideOfRoot * sideOfTarget > 0 then
        local lengthSquared = dx * dx + dy * dy
        if lengthSquared > 0 then
            local position = ((targetX - ax) * dx + (targetY - ay) * dy) / lengthSquared
            targetX, targetY = 2 * (ax + position * dx) - targetX, 2 * (ay + position * dy) - targetY
        end
    end
    local ux, uy = targetX - rootX, targetY - rootY
    if (ux * (ay - rootY) - uy * (ax - rootX)) * (ux * (by - rootY) - uy * (bx - rootX)) <= 0 then
        return sqrt(ux * ux + uy * uy)
    end
    local viaA = distance(rootX, rootY, ax, ay) + distance(ax, ay, targetX, targetY)
    local viaB = distance(rootX, rootY, bx, by) + distance(bx, by, targetX, targetY)
    return viaA < viaB and viaA or viaB
end

local function shortestTouch(px, py, qx, qy, low, high, ax, ay, bx, by)
    local ex, ey = qx - px, qy - py
    local sideA = ex * (ay - py) - ey * (ax - px)
    local sideB = ex * (by - py) - ey * (bx - px)
    local position
    if sideA == 0 then
        position = positionOnLine(px, py, qx, qy, ax, ay)
    elseif sideB == 0 then
        position = positionOnLine(px, py, qx, qy, bx, by)
    else
        local weightA, weightB = abs(sideA), abs(sideB)
        position = (positionOnLine(px, py, qx, qy, ax, ay) * weightB + positionOnLine(px, py, qx, qy, bx, by) * weightA)
                / (weightA + weightB)
    end
    if position < low then
        position = low
    end
    if position > high then
        position = high
    end
    return position
end

local function costSlope(position, footA, distanceSquaredA, rateA, footB, distanceSquaredB, rateB)
    local alongA, alongB = position - footA, position - footB
    local lengthA, lengthB = sqrt(alongA * alongA + distanceSquaredA), sqrt(alongB * alongB + distanceSquaredB)
    return (lengthA > 0 and rateA * alongA / lengthA or 0) + (lengthB > 0 and rateB * alongB / lengthB or 0)
end

local function cheapestBend(px, py, qx, qy, low, high, ax, ay, rateA, bx, by, rateB)
    local ex, ey = qx - px, qy - py
    local lengthSquared = ex * ex + ey * ey
    if lengthSquared == 0 or high <= low then
        return low
    end
    local footA, footB = ((ax - px) * ex + (ay - py) * ey) / lengthSquared, ((bx - px) * ex + (by - py) * ey) / lengthSquared
    local distanceSquaredA, distanceSquaredB = (ex * (ay - py) - ey * (ax - px)) / lengthSquared,
            (ex * (by - py) - ey * (bx - px)) / lengthSquared
    distanceSquaredA, distanceSquaredB = distanceSquaredA * distanceSquaredA, distanceSquaredB * distanceSquaredB
    if costSlope(low, footA, distanceSquaredA, rateA, footB, distanceSquaredB, rateB) >= 0 then
        return low
    elseif costSlope(high, footA, distanceSquaredA, rateA, footB, distanceSquaredB, rateB) <= 0 then
        return high
    end
    for _ = 1, 32 do
        local position = (low + high) / 2
        if costSlope(position, footA, distanceSquaredA, rateA, footB, distanceSquaredB, rateB) < 0 then
            low = position
        else
            high = position
        end
    end
    return (low + high) / 2
end

local function lowerLimitAtRate(rootX, rootY, ax, ay, bx, by, targetX, targetY, rate, leastRate)
    local position = cheapestBend(ax, ay, bx, by, 0, 1, rootX, rootY, rate, targetX, targetY, leastRate)
    local x, y = ax + position * (bx - ax), ay + position * (by - ay)
    return rate * distance(rootX, rootY, x, y) + leastRate * distance(x, y, targetX, targetY)
end

local function corridorKey(x, y)
    return floor(x / CORRIDOR_CELL) * CORRIDOR_KEY_SPAN + floor(y / CORRIDOR_CELL)
end

local KEYS_PER_PAGE = 262144
local CREATES_MISSING_PAGE = {__index = function(pages, number)
    local page = {}
    pages[number] = page
    return page
end}
local function newPagedTable()
    return setmetatable({}, CREATES_MISSING_PAGE)
end
Search.newPagedTable = newPagedTable
local function pageNumber(key)
    return (key - key % KEYS_PER_PAGE) / KEYS_PER_PAGE
end

local function isPieceInCorridor(corridor, ax, ay, bx, by)
    local steps = floor(distance(ax, ay, bx, by) / (CORRIDOR_CELL / 2)) + 1
    for step = 0, steps do
        local fraction = step / steps
        if corridor[corridorKey(ax + fraction * (bx - ax), ay + fraction * (by - ay))] then
            return true
        end
    end
    return false
end

local function statesFrom(area, startTriangle, startX, startY, backward, corridor, goesOn)
    local stateHalfPortal, stateRootX, stateRootY, stateCost, statePartLow, statePartHigh, stateParent = {}, {}, {}, {}, {}, {}, {}
    local stateCount = 0
    local stateOwed, stateBeside, mostOwed = {}, {}, 0
    local rootOwed, rootOwedX, rootOwedY, owedHere = 0, 0, 0, 0
    local heapPriority, heapState, heapSize = {}, {}, 0
    local deferredStates, deferredCount = {}, 0
    local expandedAt = newPagedTable()
    local comparisonWork = 0
    local linkBuffer, behindBuffer = {}, {}
    local base = area.base
    local steerX, steerY
    local dropEntry, dropExit, dropCost, dropCount = area.dropFrom, area.dropTo, area.dropCost, area.drops
    if backward then
        dropEntry, dropExit = dropExit, dropEntry
    end
    local stateOfDrop = {}
    local isSlopeWay = area.dropSlope
    local wet
    local leastRate = 1
    local stateShoreTurn = {}
    local shoreTurns = {x = {}, y = {}, c = {}, s = {}, owed = {}}
    local stateOfNode = newPagedTable()
    local nodeCrossing, pointLegs = newCrossing(), newCrossing()
    local borderNodeList = {id = {}, x = {}, y = {}}
    local steep
    local goalTriangle, goalX, goalY, trianglesBesideGoal
    local bestCost, bestState, bestTriangle = huge, false, false
    local goalFoot = {}
    local polygon, walk, stands = newPolygon(), {}, {}

    local function oweFrom(owed, x, y)
        rootOwed, rootOwedX, rootOwedY = owed, x, y
    end

    local function oweAtState(state)
        owedHere = stateOwed[state]
    end

    local function oweFromShore(k)
        if mostOwed > 0 then
            oweFrom(shoreTurns.owed[k], shoreTurns.x[k], shoreTurns.y[k])
        end
    end

    local function oweFromRoot(state, rate, rootX, rootY)
        if mostOwed > 0 then
            oweFrom(owedAfter(stateOwed[state], rate, distance(stateRootX[state], stateRootY[state], rootX, rootY), mostOwed), rootX,
                    rootY)
        end
        return rootOwed
    end

    local function pushHeap(priority, state)
        heapSize = heapSize + 1
        local slot = heapSize
        while slot > 1 do
            local parentSlot = (slot - slot % 2) / 2
            if heapPriority[parentSlot] <= priority then
                break
            end
            heapPriority[slot], heapState[slot] = heapPriority[parentSlot], heapState[parentSlot]
            slot = parentSlot
        end
        heapPriority[slot], heapState[slot] = priority, state
    end

    local function canCostLess(otherState, costHere, rate, length, x, y)
        local otherLength = distance(stateRootX[otherState], stateRootY[otherState], x, y)
        return costHere < costAgainst(stateCost[otherState] + rate * otherLength, owedAfter(stateOwed[otherState], rate, otherLength,
                mostOwed), owedAfter(owedHere, rate, length, mostOwed)) - STATE_COMPARE_MARGIN
    end

    local function isBeaten(expandedHere, rootX, rootY, cost, partLow, partHigh, ax, ay, bx, by, rate)
        local count = #expandedHere
        local canOweMore = owedHere < mostOwed and not endsMount(rate)
        comparisonWork = comparisonWork + count
        local ex, ey = bx - ax, by - ay
        local lengthSquared = ex * ex + ey * ey
        local nearestPosition = lengthSquared > 0 and ((rootX - ax) * ex + (rootY - ay) * ey) / lengthSquared or 0
        if nearestPosition < 0 then
            nearestPosition = 0
        elseif nearestPosition > 1 then
            nearestPosition = 1
        end
        for i = -1, 4 do
            local fraction = i < 0 and nearestPosition or i / 4
            local position = partLow + (partHigh - partLow) * fraction
            local x, y = ax + ex * fraction, ay + ey * fraction
            local dx, dy = rootX - x, rootY - y
            local costHere = cost + rate * sqrt(dx * dx + dy * dy)
            local isBeatenHere = false
            for n = count, 1, -1 do
                local otherState = expandedHere[n]
                if stateCost[otherState] - STATE_COMPARE_MARGIN <= costHere and statePartLow[otherState] - 1e-9 <= position
                        and position <= statePartHigh[otherState] + 1e-9 then
                    dx, dy = stateRootX[otherState] - x, stateRootY[otherState] - y
                    if not (costHere < stateCost[otherState] + rate * sqrt(dx * dx + dy * dy) - STATE_COMPARE_MARGIN)
                            and not (canOweMore and canCostLess(otherState, costHere, rate, distance(rootX, rootY, x, y), x, y)) then
                        isBeatenHere = true
                        break
                    end
                end
            end
            if not isBeatenHere then
                return false
            end
        end
        return true
    end

    local function pushState(halfPortal, portalRightX, portalRightY, portalLeftX, portalLeftY, rootX, rootY, cost, partLow, partHigh,
            parent, rate)
        local expandedHere = expandedAt[pageNumber(halfPortal)][halfPortal]
        local ax, ay = portalRightX + partLow * (portalLeftX - portalRightX), portalRightY + partLow * (portalLeftY - portalRightY)
        local bx, by = portalRightX + partHigh * (portalLeftX - portalRightX), portalRightY + partHigh * (portalLeftY - portalRightY)
        if partLow <= 0 then
            ax, ay = portalRightX, portalRightY
        end
        if partHigh >= 1 then
            bx, by = portalLeftX, portalLeftY
        end
        if mostOwed > 0 then
            owedHere = owedAfter(rootOwed, rate, distance(rootOwedX, rootOwedY, rootX, rootY), mostOwed)
        end
        if expandedHere and isBeaten(expandedHere, rootX, rootY, cost, partLow, partHigh, ax, ay, bx, by, rate) then
            return
        end
        stateCount = stateCount + 1
        stateHalfPortal[stateCount], stateRootX[stateCount], stateRootY[stateCount], stateCost[stateCount], statePartLow[stateCount],
                statePartHigh[stateCount], stateParent[stateCount] = halfPortal, rootX, rootY, cost, partLow, partHigh, parent
        if mostOwed > 0 then
            stateOwed[stateCount] = owedHere
        end
        if corridor and not isPieceInCorridor(corridor, ax, ay, bx, by) then
            deferredCount = deferredCount + 1
            deferredStates[deferredCount] = stateCount
        elseif rate == leastRate then
            pushHeap(cost + leastRate * lowerLimit(rootX, rootY, ax, ay, bx, by, steerX, steerY), stateCount)
        else
            pushHeap(cost + lowerLimitAtRate(rootX, rootY, ax, ay, bx, by, steerX, steerY, rate, leastRate), stateCount)
        end
    end

    local function steerQueue(budget, added, addedCount)
        local queued, queuedCount = heapState, heapSize
        heapPriority, heapState, heapSize = {}, {}, 0
        for n = 1, queuedCount + (addedCount or 0) do
            local state = n <= queuedCount and queued[n] or added[n - queuedCount]
            if stateHalfPortal[state] < 0 then
                if not statePartLow[state] then
                    pushHeap(stateCost[state] + leastRate * distance(stateRootX[state], stateRootY[state], steerX, steerY), state)
                end
            else
                local portalRightX, portalRightY, portalLeftX, portalLeftY = portalOf(area, stateHalfPortal[state])
                local partLow, partHigh = statePartLow[state], statePartHigh[state]
                local ax, ay, bx, by = portalRightX + partLow * (portalLeftX - portalRightX),
                        portalRightY + partLow * (portalLeftY - portalRightY), portalRightX + partHigh * (portalLeftX - portalRightX),
                        portalRightY + partHigh * (portalLeftY - portalRightY)
                if partLow <= 0 then
                    ax, ay = portalRightX, portalRightY
                end
                if partHigh >= 1 then
                    bx, by = portalLeftX, portalLeftY
                end
                local rate = 1
                if wet then
                    local areaEdge = (stateHalfPortal[state] - stateHalfPortal[state] % LINKS_PER_EDGE) / LINKS_PER_EDGE
                    rate = rateOf(area, (areaEdge + 2 - (areaEdge + 2) % 3) / 3)
                end
                if rate == leastRate then
                    pushHeap(stateCost[state] + leastRate * lowerLimit(stateRootX[state], stateRootY[state], ax, ay, bx, by, steerX,
                            steerY), state)
                else
                    pushHeap(stateCost[state] + lowerLimitAtRate(stateRootX[state], stateRootY[state], ax, ay, bx, by, steerX, steerY,
                            rate, leastRate), state)
                end
            end
            budget = budget - 0.25
            if budget <= 0 then
                budget = yield()
            end
        end
        return budget
    end

    local function rootBehind(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, needsJump, rate)
        if needsJump then
            cost = cost + JUMP
        end
        local distanceToRight, distanceToLeft = distance(rootX, rootY, partRightX, partRightY), distance(rootX, rootY, partLeftX, partLeftY)
        local scale = distanceToRight > distanceToLeft and distanceToRight or distanceToLeft
        if scale < 1 then
            scale = 1
        end
        local seesAll = false
        if abs((partRightX - rootX) * (partLeftY - rootY) - (partRightY - rootY) * (partLeftX - rootX)) <= 1e-9 * scale * scale then
            if distanceToRight > 1e-9 and distanceToLeft > 1e-9 and (partRightX - rootX) * (partLeftX - rootX) + (partRightY - rootY)
                    * (partLeftY - rootY) > 0 then
                if distanceToRight <= distanceToLeft then
                    cost, rootX, rootY = cost + rate * distanceToRight, partRightX, partRightY
                else
                    cost, rootX, rootY = cost + rate * distanceToLeft, partLeftX, partLeftY
                end
            end
            seesAll = true
        end
        return rootX, rootY, cost, seesAll, distanceToRight, distanceToLeft
    end

    local function costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll, pointX, pointY, rate, rateBehind,
            owed)
        if rate ~= rateBehind then
            local position = cheapestBend(partRightX, partRightY, partLeftX, partLeftY, 0, 1, rootX, rootY, rate, pointX, pointY,
                    rateBehind)
            local x, y = partRightX + position * (partLeftX - partRightX), partRightY + position * (partLeftY - partRightY)
            local lengthBehind = distance(x, y, pointX, pointY)
            cost = cost + rate * distance(rootX, rootY, x, y) + rateBehind * lengthBehind
            if mostOwed == 0 then
                return cost, 0
            end
            owed = owedAfter(owed, rate, distance(rootX, rootY, x, y), mostOwed)
            return endsMount(rateBehind) and cost + owed or cost, owedAfter(owed, rateBehind, lengthBehind, mostOwed)
        end
        local length
        if not seesAll then
            if (partRightX - rootX) * (pointY - rootY) - (partRightY - rootY) * (pointX - rootX) < 0 then
                length = distance(rootX, rootY, partRightX, partRightY) + distance(partRightX, partRightY, pointX, pointY)
            elseif (partLeftX - rootX) * (pointY - rootY) - (partLeftY - rootY) * (pointX - rootX) > 0 then
                length = distance(rootX, rootY, partLeftX, partLeftY) + distance(partLeftX, partLeftY, pointX, pointY)
            end
        end
        length = length or distance(rootX, rootY, pointX, pointY)
        return cost + rate * length, mostOwed > 0 and owedAfter(owed, rate, length, mostOwed) or 0
    end

    local function chargeOf(state, rate)
        return mostOwed > 0 and endsMount(rate) and stateOwed[state] or 0
    end

    local function chargeOfFoot(owed, rate, x, y)
        return goalFoot.slow and owedAfter(owed, rate, distance(x, y, goalFoot.x, goalFoot.y), mostOwed) or 0
    end

    local function bestArrival(triangle, pointX, pointY, toFoot)
        local bestCost, bestState, statesLooked = huge, false, 0
        local tile = tileOf(area, 3 * triangle)
        local rateBehind = wet and rateOf(area, triangle) or 1
        local leanX, leanY, leanLimit
        if steep then
            leanX, leanY, leanLimit = leanOf(area, triangle)
        end
        polygon.triangle[1] = triangle
        for number = 1, leanX and 1 or polygonAround(area, triangle, wet, polygon) do
            local triangleHere = polygon.triangle[number]
            for tileEdge = 3 * triangleHere - 2 - base[tile], steep and 3 * triangleHere - base[tile] or -1 do
                for n = 1, slopeLinkEdges(area, tile, tileEdge, behindBuffer) do
                    local areaEdge = behindBuffer[n]
                    local _, _, _, _, turnPoints = edgeTurnPoints(area, areaEdge)
                    for turnPoint = 0, turnPoints + 1 do
                        local nodeHere = TURN_POINTS_PER_EDGE * areaEdge
                                + (turnPoint < turnPoints and turnPoint or turnPoint == turnPoints and PLACE_TURN_POINT
                                or PLACE_FOOT_TURN_POINT)
                        local state = stateOfNode[pageNumber(nodeHere)][nodeHere]
                        while state do
                            statesLooked = statesLooked + 1
                            local x, y = stateRootX[state], stateRootY[state]
                            if not leanX or coneAdmits(leanX, leanY, leanLimit, x, y, pointX, pointY, backward) then
                                local wayCost = stateCost[state] + rateBehind * distance(x, y, pointX, pointY) + chargeOf(state, rateBehind)
                                        + (toFoot and chargeOfFoot(stateOwed[state], rateBehind, x, y) or 0)
                                if wayCost < bestCost then
                                    bestCost, bestState = wayCost, state
                                end
                            end
                            state = stateBeside[state]
                        end
                    end
                end
            end
            for tileEdge = 3 * triangleHere - 2 - base[tile], 3 * triangleHere - base[tile] do
                for n = 0, edgeLinks(area, tile, tileEdge, linkBuffer) - 1 do
                    local edgeBehind = linkBuffer[6 * n + 2]
                    local tileBehind = tileOf(area, edgeBehind)
                    for m = 0, edgeLinks(area, tileBehind, edgeBehind - base[tileBehind], behindBuffer) - 1 do
                        local halfPortal = behindBuffer[6 * m + 1]
                        local expandedHere = behindBuffer[6 * m + 2] == base[tile] + tileEdge
                                and expandedAt[pageNumber(halfPortal)][halfPortal]
                        local rate = wet and rateOf(area, (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3) or 1
                        if expandedHere and (number == 1 or rate == rateBehind) then
                            local portalRightX, portalRightY, portalLeftX, portalLeftY, _, needsJump = portalOf(area, halfPortal)
                            statesLooked = statesLooked + #expandedHere
                            for k = 1, #expandedHere do
                                local state = expandedHere[k]
                                local partLow, partHigh = statePartLow[state], statePartHigh[state]
                                local partRightX, partRightY, partLeftX, partLeftY =
                                        portalRightX + partLow * (portalLeftX - portalRightX),
                                        portalRightY + partLow * (portalLeftY - portalRightY),
                                        portalRightX + partHigh * (portalLeftX - portalRightX),
                                        portalRightY + partHigh * (portalLeftY - portalRightY)
                                if partLow <= 0 then
                                    partRightX, partRightY = portalRightX, portalRightY
                                end
                                if partHigh >= 1 then
                                    partLeftX, partLeftY = portalLeftX, portalLeftY
                                end
                                local rootX, rootY, cost, seesAll = rootBehind(stateRootX[state], stateRootY[state], stateCost[state],
                                        partRightX, partRightY, partLeftX, partLeftY, needsJump, rate)
                                local wayCost, owed = costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll,
                                        pointX, pointY, rate, rateBehind, oweFromRoot(state, rate, rootX, rootY))
                                if toFoot and goalFoot.slow then
                                    wayCost = wayCost + owed
                                end
                                if wayCost < bestCost then
                                    bestCost, bestState = wayCost, state
                                end
                            end
                        end
                    end
                end
            end
            local dropsInto = dropExit.at[triangleHere]
            for n = 1, dropsInto and #dropsInto or 0 do
                local drop = dropsInto[n]
                local state = (not leanX or coneAdmits(leanX, leanY, leanLimit, dropExit.x[drop], dropExit.y[drop], pointX, pointY,
                        backward)) and stateOfDrop[drop]
                while state do
                    statesLooked = statesLooked + 1
                    local wayCost = stateCost[state] + rateBehind * distance(dropExit.x[drop], dropExit.y[drop], pointX, pointY)
                            + chargeOf(state, rateBehind)
                            + (toFoot and chargeOfFoot(stateOwed[state], rateBehind, dropExit.x[drop], dropExit.y[drop]) or 0)
                    if wayCost < bestCost then
                        bestCost, bestState = wayCost, state
                    end
                    state = stateBeside[state]
                end
            end
            if number > 1 and triangleHere == startTriangle then
                local wayCost = rateBehind * distance(startX, startY, pointX, pointY)
                        + (toFoot and chargeOfFoot(goesOn and mostOwed or 0, rateBehind, startX, startY) or 0)
                if wayCost < bestCost then
                    bestCost, bestState = wayCost, 0
                end
            end
        end
        return bestCost, bestState, statesLooked
    end

    local function relaxNode(node, x, y, cost, parent, owed)
        local statesOnPage = stateOfNode[pageNumber(node)]
        local state = statesOnPage[node]
        if mostOwed > 0 then
            local other = state
            state = nil
            while other do
                if costAgainst(stateCost[other], stateOwed[other], owed) <= cost then
                    return
                elseif costAgainst(cost, owed, stateOwed[other]) <= stateCost[other] then
                    state = other
                end
                other = stateBeside[other]
            end
        elseif state and stateCost[state] <= cost then
            return
        end
        if state then
            stateCost[state], stateParent[state], statePartLow[state] = cost, parent, false
        else
            stateCount = stateCount + 1
            state = stateCount
            stateHalfPortal[state], stateRootX[state], stateRootY[state], stateCost[state], stateParent[state] = -SLOPE_NODE_BASE - node,
                    x, y, cost, parent
            statePartLow[state], statePartHigh[state] = false, false
            if mostOwed > 0 then
                stateBeside[state] = statesOnPage[node]
            end
            statesOnPage[node] = state
        end
        if mostOwed > 0 then
            stateOwed[state] = owed
        end
        if corridor and not corridor[corridorKey(x, y)] then
            deferredCount = deferredCount + 1
            deferredStates[deferredCount] = state
        else
            pushHeap(cost + leastRate * distance(x, y, steerX, steerY), state)
        end
    end
    local function queueDrop(drop, cost, parent, owed)
        comparisonWork = comparisonWork + 1
        local queued = stateOfDrop[drop]
        if mostOwed > 0 then
            local other = queued
            while other do
                if costAgainst(stateCost[other], stateOwed[other], owed) <= cost then
                    return
                elseif costAgainst(cost, owed, stateOwed[other]) <= stateCost[other] then
                    statePartLow[other] = true
                end
                other = stateBeside[other]
            end
        elseif queued then
            if stateCost[queued] <= cost then
                return
            end
            statePartLow[queued], queued = true, nil
        end
        local exitX, exitY = dropExit.x[drop], dropExit.y[drop]
        stateCount = stateCount + 1
        stateHalfPortal[stateCount], stateRootX[stateCount], stateRootY[stateCount], stateCost[stateCount], stateParent[stateCount] =
                -drop, exitX, exitY, cost, parent
        statePartLow[stateCount], statePartHigh[stateCount] = false, false
        stateOfDrop[drop], stateBeside[stateCount] = stateCount, queued
        if mostOwed > 0 then
            stateOwed[stateCount] = owed
        end
        comparisonWork = comparisonWork + DROP_QUEUE_WORK
        if corridor and not corridor[corridorKey(exitX, exitY)] then
            deferredCount = deferredCount + 1
            deferredStates[deferredCount] = stateCount
        else
            pushHeap(cost + leastRate * distance(exitX, exitY, steerX, steerY), stateCount)
        end
    end
    local function reachGoals(triangle, x, y, cost, state, rate, owed, leanX, leanY, leanLimit)
        if (triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]))
                and (not leanX or coneAdmits(leanX, leanY, leanLimit, x, y, goalX, goalY, backward)) then
            local wayCost = cost + rate * distance(x, y, goalX, goalY)
            if wayCost < bestCost then
                bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, not leanX and triangle, false
            end
        end
        if goalFoot.under and goalFoot.under[triangle] and (not leanX
                or coneAdmits(leanX, leanY, leanLimit, x, y, goalFoot.x, goalFoot.y, backward)) then
            local wayCost = cost + rate * distance(x, y, goalFoot.x, goalFoot.y) + goalFoot.far + chargeOfFoot(owed, rate, x, y)
            if wayCost < bestCost then
                bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, not leanX and triangle, true
            end
        end
    end
    local function spreadFrom(triangle, x, y, cost, parent, owed)
        if steep and leanOf(area, triangle) then
            local edgeOn, otherEdgeOn
            for areaEdge = 3 * triangle - 2, 3 * triangle do
                local px, py, qx, qy = edgeEnds(area, areaEdge)
                if isOnEdge(px, py, qx, qy, x, y) then
                    edgeOn, otherEdgeOn = areaEdge, edgeOn
                end
            end
            pointLegs.legs = 0
            addLegs(area, triangle, x, y, backward, pointLegs)
            for n = 1, pointLegs.legs do
                relaxNode(pointLegs.id[n], pointLegs.x[n], pointLegs.y[n], cost + pointLegs.d[n], parent,
                        mostOwed > 0 and owedAfter(owed, pointLegs.rate[n], pointLegs.d[n], mostOwed) or 0)
            end
            if parent == 0 then
                if edgeOn then
                    relaxNode(TURN_POINTS_PER_EDGE * edgeOn + PLACE_TURN_POINT, x, y, cost, parent, owed)
                end
                if otherEdgeOn then
                    relaxNode(TURN_POINTS_PER_EDGE * otherEdgeOn + PLACE_TURN_POINT, x, y, cost, parent, owed)
                end
                local footEdge, footX, footY, footDistance = slopeFoot(area, triangle, x, y, backward)
                if footEdge then
                    relaxNode(TURN_POINTS_PER_EDGE * footEdge + PLACE_FOOT_TURN_POINT, footX, footY,
                            cost + (wet and rateOf(area, triangle) or 1) * footDistance, parent, owed)
                end
            end
            return
        end
        local tile = tileOf(area, 3 * triangle)
        local rate = wet and rateOf(area, triangle) or 1
        local tileBase, merged, rateList = base[tile], area.mesh[tile].merged, wet and area.mesh[tile].rate
        oweFrom(owed, x, y)
        for number = 1, polygonAround(area, triangle, wet, polygon) do
            local triangleHere = polygon.triangle[number]
            if number > 1 then
                reachGoals(triangleHere, x, y, cost, parent, rate, owed)
                comparisonWork = comparisonWork + 32 * POLYGON_TRIANGLE_WORK
            end
            local mask, bit = merged and byte(merged, triangleHere - tileBase / 3) or 0, 1
            for tileEdge = 3 * triangleHere - 2 - tileBase, 3 * triangleHere - tileBase do
                local linkCount = edgeLinks(area, tile, tileEdge, behindBuffer)
                local inside = mask % (2 * bit) >= bit
                if inside and rateList then
                    inside = rateList[(behindBuffer[2] + 2 - (behindBuffer[2] + 2) % 3) / 3 - tileBase / 3] == rate
                end
                comparisonWork = comparisonWork + (inside and 0 or PUSH_WORK * linkCount)
                for n = 0, inside and -1 or linkCount - 1 do
                    local entry = 6 * n
                    pushState(behindBuffer[entry + 1], behindBuffer[entry + 3], behindBuffer[entry + 4], behindBuffer[entry + 5],
                            behindBuffer[entry + 6], x, y, cost, 0, 1, parent, rate)
                end
                bit = 2 * bit
            end
            local dropsHere = dropEntry.at[triangleHere]
            for n = 1, dropsHere and #dropsHere or 0 do
                local drop = dropsHere[n]
                if not isSlopeWay[drop] then
                    local length = distance(x, y, dropEntry.x[drop], dropEntry.y[drop])
                    queueDrop(drop, cost + rate * length + dropCost[drop], parent,
                            mostOwed > 0 and owedAfter(owed, rate, length, mostOwed) or 0)
                end
            end
            for n = 1, steep and borderNodes(area, triangleHere, borderNodeList) or 0 do
                local length = distance(x, y, borderNodeList.x[n], borderNodeList.y[n])
                relaxNode(borderNodeList.id[n], borderNodeList.x[n], borderNodeList.y[n], cost + rate * length, parent,
                        mostOwed > 0 and owedAfter(owed, rate, length, mostOwed) or 0)
            end
        end
    end
    local function standAt(triangle, x, y, cost, state)
        local rate = wet and rateOf(area, triangle) or 1
        cost = cost + chargeOf(state, rate)
        local leanX, leanY, leanLimit
        if steep then
            leanX, leanY, leanLimit = leanOf(area, triangle)
        end
        local owed = mostOwed > 0 and owedAfter(stateOwed[state], rate, 0, mostOwed) or 0
        reachGoals(triangle, x, y, cost, state, rate, owed, leanX, leanY, leanLimit)
        spreadFrom(triangle, x, y, cost, state, owed)
    end
    local function crossNode(node, x, y, cost, state)
        crossSlopeEdge(area, (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE, x, y, backward, nodeCrossing)
        for n = 1, nodeCrossing.legs do
            local costThere, owed = cost + nodeCrossing.d[n], 0
            if mostOwed > 0 then
                costThere = costThere + chargeOf(state, nodeCrossing.rate[n])
                owed = owedAfter(stateOwed[state], nodeCrossing.rate[n], nodeCrossing.d[n], mostOwed)
            end
            relaxNode(nodeCrossing.id[n], nodeCrossing.x[n], nodeCrossing.y[n], costThere, state, owed)
        end
        for n = 1, nodeCrossing.hosts do
            local triangle = nodeCrossing.host[n]
            local atFoot = goalFoot.under and goalFoot.under[triangle]
            local leanX, leanY, leanLimit
            if atFoot or triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]) then
                leanX, leanY, leanLimit = leanOf(area, triangle)
            end
            local rate = (atFoot or triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]))
                    and wet and rateOf(area, triangle) or 1
            if (triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]))
                    and coneAdmits(leanX, leanY, leanLimit, x, y, goalX, goalY, backward) then
                local wayCost = cost + rate * distance(x, y, goalX, goalY) + chargeOf(state, rate)
                if wayCost < bestCost then
                    bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, false, false
                end
            end
            if atFoot and coneAdmits(leanX, leanY, leanLimit, x, y, goalFoot.x, goalFoot.y, backward) then
                local wayCost = cost + rate * distance(x, y, goalFoot.x, goalFoot.y) + goalFoot.far + chargeOf(state, rate)
                        + chargeOfFoot(stateOwed[state], rate, x, y)
                if wayCost < bestCost then
                    bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, false, true
                end
            end
        end
        local legCount = nodeCrossing.legs
        for n = 1, nodeCrossing.lands do
            standAt(nodeCrossing.land[n], x, y, cost, state)
        end
        return legCount
    end

    local function relaxBorderNodes(triangle, rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll, rate, rateBehind,
            state, owed)
        local count = borderNodes(area, triangle, borderNodeList)
        for n = 1, count do
            local nodeCost, owedThere = costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll,
                    borderNodeList.x[n], borderNodeList.y[n], rate, rateBehind, owed)
            relaxNode(borderNodeList.id[n], borderNodeList.x[n], borderNodeList.y[n], nodeCost, state, owedThere)
        end
        comparisonWork = comparisonWork + 8 * count
    end
    local function takeNodeDropOrGoal(state, halfPortal, budget)
        if halfPortal <= -SLOPE_NODE_BASE then
            if statePartLow[state] then
                budget = budget - STALE_STATE_WORK
            else
                statePartLow[state] = true
                budget = budget - 1 - crossNode(-halfPortal - SLOPE_NODE_BASE, stateRootX[state], stateRootY[state], stateCost[state],
                        state) / 4 - comparisonWork / 32
                comparisonWork = 0
            end
            if budget <= 0 then
                budget = yield()
            end
        else
            if statePartLow[state] then
                budget = budget - STALE_STATE_WORK
            else
                statePartLow[state] = true
                standAt(dropExit.t[-halfPortal], stateRootX[state], stateRootY[state], stateCost[state], state)
                budget = budget - 1 - comparisonWork / 32
                comparisonWork = 0
            end
            if budget <= 0 then
                budget = yield()
            end
        end
        return budget
    end
    local function beginCall(triangle, x, y, budget, costLimit)
        goalTriangle, goalX, goalY = triangle, x, y
        bestCost, bestState, bestTriangle = costLimit or huge, false, false
        wet, steep, leastRate = area.wet, area.steep, area.least or 1
        trianglesBesideGoal = steep and goalTriangle and trianglesBeside(area, goalTriangle, goalX, goalY)
        if stateCount == 0 then
            mostOwed = backward and wet and MOUNT_COST or 0
        end
        goalFoot.under, goalFoot.used = nil, false
        if steep and goalTriangle and leanOf(area, goalTriangle) then
            local footEdge, footX, footY, footDistance = slopeFoot(area, goalTriangle, goalX, goalY, not backward)
            if footEdge then
                goalFoot.under, goalFoot.x, goalFoot.y, goalFoot.far, goalFoot.node = trianglesBeside(area, goalTriangle, footX, footY),
                        footX, footY, (wet and rateOf(area, goalTriangle) or 1) * footDistance,
                        TURN_POINTS_PER_EDGE * footEdge + GOAL_FOOT_TURN_POINT
                goalFoot.slow = mostOwed > 0 and endsMount(rateOf(area, goalTriangle))
            end
        end
        if stateCount == 0 then
            steerX, steerY = goalX, goalY
            spreadFrom(startTriangle, startX, startY, 0, 0,
                    owedAfter(goesOn and mostOwed or 0, wet and rateOf(area, startTriangle) or 1, 0, mostOwed))
        elseif goalTriangle then
            local wayCost, state, statesLooked = bestArrival(goalTriangle, goalX, goalY)
            if wayCost < bestCost then
                bestCost, bestState, bestTriangle = wayCost, state, not (steep and leanOf(area, goalTriangle)) and goalTriangle
            end
            if trianglesBesideGoal then
                for otherTriangle in pairs(trianglesBesideGoal) do
                    local wayCost, state, moreLooked = bestArrival(otherTriangle, goalX, goalY)
                    statesLooked = statesLooked + moreLooked
                    if wayCost < bestCost then
                        bestCost, bestState, bestTriangle = wayCost, state, not leanOf(area, otherTriangle) and otherTriangle
                    end
                end
            end
            if goalFoot.under then
                for otherTriangle in pairs(goalFoot.under) do
                    local wayCost, state, moreLooked = bestArrival(otherTriangle, goalFoot.x, goalFoot.y, true)
                    statesLooked = statesLooked + moreLooked
                    if wayCost + goalFoot.far < bestCost then
                        bestCost, bestState, bestTriangle, goalFoot.used = wayCost + goalFoot.far, state,
                                not leanOf(area, otherTriangle) and otherTriangle, true
                    end
                end
            end
            budget = budget - statesLooked / 4
            if budget <= 0 then
                budget = yield()
            end
            if heapSize > 0 and heapPriority[1] < bestCost + leastRate * distance(goalX, goalY, steerX, steerY) then
                steerX, steerY = goalX, goalY
                budget = steerQueue(budget)
            end
        end
        return budget, trianglesBesideGoal
    end

    local function findShoreTurns(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, partLow, partHigh, rate, rateBehind,
            owed)
        local partWidth = distance(partRightX, partRightY, partLeftX, partLeftY)
        local bestTurn = 0
        if steerX then
            bestTurn = cheapestBend(partRightX, partRightY, partLeftX, partLeftY, 0, 1, rootX, rootY, rate, steerX, steerY, rateBehind)
        elseif partWidth > 0 then
            bestTurn = positionOnLine(partRightX, partRightY, partLeftX, partLeftY, rootX, rootY)
            bestTurn = bestTurn < 0 and 0 or bestTurn > 1 and 1 or bestTurn
        end
        local pieces = partWidth / SHORE_TURN_SPACING
        pieces = pieces - pieces % 1 + (pieces % 1 > 0 and 1 or 0)
        if pieces > 32 then
            pieces = 32
        end
        local shoreTurnCount = 0
        for number = -1, pieces do
            local position = number < 0 and bestTurn or number == pieces and 1 or number / pieces
            if number < 0 or (position ~= bestTurn and (number > 0 or partWidth > 0)) then
                local turnX, turnY = partRightX + position * (partLeftX - partRightX), partRightY + position * (partLeftY - partRightY)
                if position <= 0 then
                    turnX, turnY = partRightX, partRightY
                elseif position >= 1 then
                    turnX, turnY = partLeftX, partLeftY
                end
                shoreTurnCount = shoreTurnCount + 1
                shoreTurns.x[shoreTurnCount], shoreTurns.y[shoreTurnCount], shoreTurns.c[shoreTurnCount],
                        shoreTurns.s[shoreTurnCount] = turnX, turnY, cost + rate * distance(rootX, rootY, turnX, turnY),
                        partLow + (partHigh - partLow) * position
                if mostOwed > 0 then
                    local owedThere = owedAfter(owed, rate, distance(rootX, rootY, turnX, turnY), mostOwed)
                    if endsMount(rateBehind) then
                        shoreTurns.c[shoreTurnCount] = shoreTurns.c[shoreTurnCount] + owedThere
                    end
                    shoreTurns.owed[shoreTurnCount] = owedAfter(owedThere, rateBehind, 0, mostOwed)
                end
            end
        end
        return shoreTurnCount
    end
    local function chargeAtEdge(state, rate, rateBehind, rootX, rootY, x, y)
        if mostOwed == 0 then
            return 0
        end
        local owed = owedAfter(oweFromRoot(state, rate, rootX, rootY), rate, distance(rootX, rootY, x, y), mostOwed)
        oweFrom(owedAfter(owed, rateBehind, 0, mostOwed), x, y)
        return endsMount(rateBehind) and owed or 0
    end
    local function leaveByEntryEdge(state, tile, edgeBehind, ownEdge, rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY,
            rate, rateBehind)
        local px, py, qx, qy
        local partFrom, partTo
        for n = 0, edgeLinks(area, tile, edgeBehind - base[tile], linkBuffer) - 1 do
            local entry = 6 * n
            if linkBuffer[entry + 2] ~= ownEdge then
                local linkRightX, linkRightY, linkLeftX, linkLeftY = linkBuffer[entry + 3], linkBuffer[entry + 4], linkBuffer[entry + 5],
                        linkBuffer[entry + 6]
                if not px then
                    px, py, qx, qy = edgeEnds(area, edgeBehind)
                    partFrom, partTo = positionOnLine(px, py, qx, qy, partRightX, partRightY),
                            positionOnLine(px, py, qx, qy, partLeftX, partLeftY)
                    if partFrom > partTo then
                        partFrom, partTo = partTo, partFrom
                    end
                end
                local linkFrom, linkTo = positionOnLine(px, py, qx, qy, linkRightX, linkRightY),
                        positionOnLine(px, py, qx, qy, linkLeftX, linkLeftY)
                local low, high = linkFrom > partFrom and linkFrom or partFrom, linkTo < partTo and linkTo or partTo
                if high >= low - 1e-9 then
                    if high < low then
                        high = low
                    end
                    local bestTurn = shortestTouch(px, py, qx, qy, low, high, rootX, rootY, steerX or rootX, steerY or rootY)
                    local pieces = (high - low) * distance(px, py, qx, qy) / FORK_TURN_SPACING
                    pieces = pieces - pieces % 1 + (pieces % 1 > 0 and 1 or 0)
                    if pieces > 32 then
                        pieces = 32
                    end
                    for number = -1, pieces do
                        local position = number < 0 and bestTurn or number == pieces and high or low + (high - low) * number / pieces
                        if number < 0 or (position ~= bestTurn and (number > 0 or high > low)) then
                            local linkPosition = (position - linkFrom) / (linkTo - linkFrom)
                            local turnX, turnY = linkRightX + linkPosition * (linkLeftX - linkRightX),
                                    linkRightY + linkPosition * (linkLeftY - linkRightY)
                            if linkPosition <= 0 then
                                linkPosition, turnX, turnY = 0, linkRightX, linkRightY
                            elseif linkPosition >= 1 then
                                linkPosition, turnX, turnY = 1, linkLeftX, linkLeftY
                            end
                            pushState(linkBuffer[entry + 1], linkRightX, linkRightY, linkLeftX, linkLeftY, turnX, turnY,
                                    cost + rate * distance(rootX, rootY, turnX, turnY)
                                    + chargeAtEdge(state, rate, rateBehind, rootX, rootY, turnX, turnY), linkPosition, linkPosition,
                                    state, rateBehind)
                        end
                    end
                elseif linkTo < partFrom then
                    local partEndX, partEndY = px + partFrom * (qx - px), py + partFrom * (qy - py)
                    pushState(linkBuffer[entry + 1], linkRightX, linkRightY, linkLeftX, linkLeftY, linkLeftX, linkLeftY,
                            cost + rate * distance(rootX, rootY, partEndX, partEndY) + rateBehind
                            * distance(partEndX, partEndY, linkLeftX, linkLeftY)
                            + chargeAtEdge(state, rate, rateBehind, rootX, rootY, partEndX, partEndY), 1, 1, state, rateBehind)
                else
                    local partEndX, partEndY = px + partTo * (qx - px), py + partTo * (qy - py)
                    pushState(linkBuffer[entry + 1], linkRightX, linkRightY, linkLeftX, linkLeftY, linkRightX, linkRightY,
                            cost + rate * distance(rootX, rootY, partEndX, partEndY) + rateBehind
                            * distance(partEndX, partEndY, linkRightX, linkRightY)
                            + chargeAtEdge(state, rate, rateBehind, rootX, rootY, partEndX, partEndY), 0, 0, state, rateBehind)
                end
            end
        end
    end
    local function chainTo(strip, turnSpots, stripCount, standCount, target)
        for number = 1, standCount do
            local polygonSize = polygonAround(area, stands[number], wet, polygon)
            for found = 1, polygonSize do
                if polygon.triangle[found] == target then
                    local first = stripCount + 1
                    while found > 1 do
                        stripCount = stripCount + 1
                        strip[stripCount], turnSpots[stripCount] = polygon.entry[found] * LINKS_PER_EDGE, false
                        found = polygon.parent[found]
                    end
                    for n = 0, (stripCount - first - 1) / 2 do
                        strip[first + n], strip[stripCount - n] = strip[stripCount - n], strip[first + n]
                    end
                    return stripCount
                end
            end
        end
        error("the states of a search do not give the triangles of its way", 0)
    end
    local function stripOfWay()
        local statePortals, stateSpots, wayStates = {}, {}, 0
        local state, shoreTurn = bestState, nil
        while state ~= 0 do
            wayStates = wayStates + 1
            statePortals[wayStates], stateSpots[wayStates] = stateHalfPortal[state], shoreTurn
                    or (stateHalfPortal[state] > 0 and statePartLow[state] == statePartHigh[state] and statePartLow[state])
            shoreTurn = stateShoreTurn[state]
            state = stateParent[state]
        end
        local strip, turnSpots, stripCount = {}, {}, 0
        local standCount = 0
        if not (steep and leanOf(area, startTriangle)) then
            stands[1], standCount = startTriangle, 1
        end
        for number = wayStates, 0, -1 do
            local halfPortal = statePortals[number]
            local target = bestTriangle
            if halfPortal and halfPortal > 0 then
                local ownEdge = (halfPortal - halfPortal % LINKS_PER_EDGE) / LINKS_PER_EDGE
                target = (ownEdge + 2 - (ownEdge + 2) % 3) / 3
            elseif halfPortal and halfPortal > -SLOPE_NODE_BASE then
                target = dropEntry.t[-halfPortal]
            elseif halfPortal then
                local node = -halfPortal - SLOPE_NODE_BASE
                local nodeEdge = (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE
                target = (nodeEdge + 2 - (nodeEdge + 2) % 3) / 3
                target = not leanOf(area, target) and target
            end
            if target and not (standCount == 1 and stands[1] == target) then
                stripCount = chainTo(strip, turnSpots, stripCount, standCount, target)
            end
            if halfPortal then
                stripCount = stripCount + 1
                strip[stripCount], turnSpots[stripCount] = halfPortal, stateSpots[number]
                standCount = 0
            end
            if halfPortal and halfPortal > 0 then
                local _, _, _, _, edgeBehind = portalOf(area, halfPortal)
                stands[1], standCount = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3, 1
            elseif halfPortal and halfPortal > -SLOPE_NODE_BASE then
                if not (steep and leanOf(area, dropExit.t[-halfPortal])) then
                    stands[1], standCount = dropExit.t[-halfPortal], 1
                end
            elseif halfPortal then
                local node = -halfPortal - SLOPE_NODE_BASE
                local nodeEdge = (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE
                local tile = tileOf(area, nodeEdge)
                for n = 1, slopeLinkEdges(area, tile, nodeEdge - base[tile], behindBuffer) do
                    local triangle = (behindBuffer[n] + 2 - (behindBuffer[n] + 2) % 3) / 3
                    if not leanOf(area, triangle) then
                        standCount = standCount + 1
                        stands[standCount] = triangle
                    end
                end
            end
        end
        if goalFoot.used then
            stripCount = stripCount + 1
            strip[stripCount], turnSpots[stripCount] = -SLOPE_NODE_BASE - goalFoot.node, false
        end
        return strip, stripCount, turnSpots
    end

    local function releaseCorridor(budget)
        corridor = nil
        if goalX then
            steerX, steerY = goalX, goalY
        end
        local released, releasedCount = deferredStates, deferredCount
        deferredStates, deferredCount = {}, 0
        return steerQueue(budget, released, releasedCount)
    end

    local function narrowToCorridor(cells, budget)
        corridor = cells
        local queued, queuedCount, deferred, earlierCount = heapState, heapSize, deferredStates, deferredCount
        heapPriority, heapState, heapSize, deferredStates, deferredCount = {}, {}, 0, {}, 0
        local inside, count = {}, 0
        for n = 1, queuedCount + earlierCount do
            local state = n <= queuedCount and queued[n] or deferred[n - queuedCount]
            local isIn
            if stateHalfPortal[state] < 0 then
                isIn = cells[corridorKey(stateRootX[state], stateRootY[state])]
            else
                local rx, ry, lx, ly = portalOf(area, stateHalfPortal[state])
                local low, high = statePartLow[state], statePartHigh[state]
                isIn = isPieceInCorridor(cells, rx + low * (lx - rx), ry + low * (ly - ry), rx + high * (lx - rx), ry + high * (ly - ry))
            end
            if isIn then
                count = count + 1
                inside[count] = state
            else
                deferredCount = deferredCount + 1
                deferredStates[deferredCount] = state
            end
            budget = budget - 0.25
            if budget <= 0 then
                budget = yield()
            end
        end
        return steerQueue(budget, inside, count)
    end

    local function go(goalTriangle, goalX, goalY, budget, maxStates, costLimit, resume)
        maxStates = maxStates or MAX_STATES
        local besideGoalBefore = trianglesBesideGoal
        local trianglesBesideGoal
        if resume then
            trianglesBesideGoal = besideGoalBefore
        else
            budget, trianglesBesideGoal = beginCall(goalTriangle, goalX, goalY, budget, costLimit)
        end
        local stateHalfPortal, stateRootX, stateRootY, stateCost, statePartLow, statePartHigh, stateParent, heapPriority, heapState,
                expandedAt, linkBuffer = stateHalfPortal, stateRootX, stateRootY, stateCost, statePartLow, statePartHigh, stateParent,
                heapPriority, heapState, expandedAt, linkBuffer
        local countsMounts = mostOwed > 0
        while heapSize > 0 and heapPriority[1] < bestCost do
            if stateCount > maxStates then
                return nil, 0, budget, nil, stateCount
            end
            local state = heapState[1]
            local lastPriority, lastState = heapPriority[heapSize], heapState[heapSize]
            heapSize = heapSize - 1
            local slot = 1
            while true do
                local childSlot = 2 * slot
                if childSlot > heapSize then
                    break
                end
                if childSlot < heapSize and (heapPriority[childSlot + 1] < heapPriority[childSlot]
                        or (heapPriority[childSlot + 1] == heapPriority[childSlot]
                        and heapState[childSlot + 1] < heapState[childSlot])) then
                    childSlot = childSlot + 1
                end
                if heapPriority[childSlot] > lastPriority or (heapPriority[childSlot] == lastPriority
                        and heapState[childSlot] > lastState) then
                    break
                end
                heapPriority[slot], heapState[slot] = heapPriority[childSlot], heapState[childSlot]
                slot = childSlot
            end
            heapPriority[slot], heapState[slot] = lastPriority, lastState

            local halfPortal = stateHalfPortal[state]
            if halfPortal < 0 then
                budget = takeNodeDropOrGoal(state, halfPortal, budget)
            else
                local expandedOnPage = expandedAt[pageNumber(halfPortal)]
                local expandedHere = expandedOnPage[halfPortal]
                local rootX, rootY, cost, partLow, partHigh = stateRootX[state], stateRootY[state], stateCost[state], statePartLow[state],
                        statePartHigh[state]
                local portalRightX, portalRightY, portalLeftX, portalLeftY, edgeBehind, needsJump = portalOf(area, halfPortal)
                local partRightX, partRightY, partLeftX, partLeftY = portalRightX + partLow * (portalLeftX - portalRightX),
                        portalRightY + partLow * (portalLeftY - portalRightY), portalRightX + partHigh * (portalLeftX - portalRightX),
                        portalRightY + partHigh * (portalLeftY - portalRightY)
                if partLow <= 0 then
                    partRightX, partRightY = portalRightX, portalRightY
                end
                if partHigh >= 1 then
                    partLeftX, partLeftY = portalLeftX, portalLeftY
                end
                budget = budget - 1 - comparisonWork / 32
                comparisonWork = 0
                if budget <= 0 then
                    budget = yield()
                end
                local ownEdge = (halfPortal - halfPortal % LINKS_PER_EDGE) / LINKS_PER_EDGE
                local nextTriangle = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3
                local rate, rateBehind = 1, 1
                if wet then
                    rate, rateBehind = rateOf(area, (ownEdge + 2 - (ownEdge + 2) % 3) / 3), rateOf(area, nextTriangle)
                end
                if countsMounts then
                    oweAtState(state)
                end
                if not expandedHere or not isBeaten(expandedHere, rootX, rootY, cost, partLow, partHigh, partRightX, partRightY, partLeftX,
                        partLeftY, rate) then
                    if expandedHere then
                        expandedHere[#expandedHere + 1] = state
                    else
                        expandedOnPage[halfPortal] = {state}
                    end
                    local seesAll, distanceToRight, distanceToLeft
                    rootX, rootY, cost, seesAll, distanceToRight, distanceToLeft = rootBehind(rootX, rootY, cost, partRightX, partRightY,
                            partLeftX, partLeftY, needsJump, rate)
                    local owed = countsMounts and oweFromRoot(state, rate, rootX, rootY) or 0
                    local portalWidth = distance(portalRightX, portalRightY, portalLeftX, portalLeftY)
                    local turnsAtRight, turnsAtLeft = partLow * portalWidth <= 1e-9, (1 - partHigh) * portalWidth <= 1e-9
                    local shoreTurnCount = 0
                    if rate ~= rateBehind then
                        shoreTurnCount = findShoreTurns(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, partLow, partHigh,
                                rate, rateBehind, owed)
                    end
                    local tile = tileOf(area, edgeBehind)
                    local tileBase, mesh = base[tile], area.mesh[tile]
                    local edge, point, extraLinks, slopeLinks, merged = mesh.edge, mesh.point, mesh.more, mesh.steep, mesh.merged
                    local rateList, crossLinks = wet and mesh.rate, area.cross
                    local shiftX, shiftY = area.ox[tile] - COORDINATE_LIMIT, area.oy[tile] - COORDINATE_LIMIT
                    local walkTop = 2
                    walk[1], walk[2] = nextTriangle, edgeBehind - tileBase
                    while walkTop > 0 do
                        local triangleHere, entryEdge = walk[walkTop - 1], walk[walkTop]
                        walkTop = walkTop - 2
                        if triangleHere == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangleHere]) then
                            local wayCost = costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll, goalX,
                                    goalY, rate, rateBehind, owed)
                            if wayCost < bestCost then
                                bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, triangleHere, false
                            end
                        end
                        if goalFoot.under and goalFoot.under[triangleHere] then
                            local wayCost, owedThere = costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY,
                                    seesAll, goalFoot.x, goalFoot.y, rate, rateBehind, owed)
                            wayCost = wayCost + goalFoot.far + (goalFoot.slow and owedThere or 0)
                            if wayCost < bestCost then
                                bestCost, bestState, bestTriangle, goalFoot.used = wayCost, state, triangleHere, true
                            end
                        end
                        local dropsHere = dropEntry.at[triangleHere]
                        for number = 1, dropsHere and #dropsHere or 0 do
                            local drop = dropsHere[number]
                            if not isSlopeWay[drop] then
                                local entryCost, owedThere = costToPoint(rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY,
                                        seesAll, dropEntry.x[drop], dropEntry.y[drop], rate, rateBehind, owed)
                                queueDrop(drop, entryCost + dropCost[drop], state, owedThere)
                            end
                        end
                        local firstEdge = 3 * triangleHere - 2 - tileBase
                        local edgeValue1, edgeValue2, edgeValue3 = edge[firstEdge], edge[firstEdge + 1], edge[firstEdge + 2]
                        local mask, bit = merged and byte(merged, triangleHere - tileBase / 3) or 0, 1
                        if mask == 0 and steep and (edgeValue1 >= SLOPE_LINK_MARK or edgeValue2 >= SLOPE_LINK_MARK
                                or edgeValue3 >= SLOPE_LINK_MARK or slopeLinks[firstEdge] or slopeLinks[firstEdge + 1]
                                or slopeLinks[firstEdge + 2]) then
                            relaxBorderNodes(triangleHere, rootX, rootY, cost, partRightX, partRightY, partLeftX, partLeftY, seesAll, rate,
                                    rateBehind, state, owed)
                        end
                        local packedPoint = point[edgeValue1 % COORDINATE_SPAN]
                        local y1 = packedPoint % COORDINATE_SPAN
                        local x1 = (packedPoint - y1) / COORDINATE_SPAN + shiftX
                        packedPoint = point[edgeValue2 % COORDINATE_SPAN]
                        local y2 = packedPoint % COORDINATE_SPAN
                        local x2 = (packedPoint - y2) / COORDINATE_SPAN + shiftX
                        packedPoint = point[edgeValue3 % COORDINATE_SPAN]
                        local y3 = packedPoint % COORDINATE_SPAN
                        local x3 = (packedPoint - y3) / COORDINATE_SPAN + shiftX
                        y1, y2, y3 = y1 + shiftY, y2 + shiftY, y3 + shiftY
                        for tileEdge = firstEdge, firstEdge + 2 do
                            local edgeValue, linkRightX, linkRightY, linkLeftX, linkLeftY = edgeValue1, x1, y1, x2, y2
                            if tileEdge == firstEdge + 1 then
                                edgeValue, linkRightX, linkRightY, linkLeftX, linkLeftY = edgeValue2, x2, y2, x3, y3
                            elseif tileEdge > firstEdge then
                                edgeValue, linkRightX, linkRightY, linkLeftX, linkLeftY = edgeValue3, x3, y3, x1, y1
                            end
                            local inside = shoreTurnCount == 0 and mask % (2 * bit) >= bit
                            local isPlain = mask % (2 * bit) >= bit or not (extraLinks[tileEdge] or crossLinks[tileBase + tileEdge])
                            if tileEdge ~= entryEdge then
                                local nextHalfPortal, linkCount = (tileBase + tileEdge) * LINKS_PER_EDGE, 1
                                if not isPlain then
                                    linkCount = edgeLinks(area, tile, tileEdge, linkBuffer)
                                elseif edgeValue < COORDINATE_SPAN or edgeValue >= SLOPE_LINK_MARK then
                                    linkCount = 0
                                end
                                local twin = inside and (edgeValue - edgeValue % (2 * COORDINATE_SPAN)) / (2 * COORDINATE_SPAN)
                                if inside and rateList then
                                    inside = rateList[(twin + 2 - (twin + 2) % 3) / 3] == rateBehind
                                end
                                for n = 0, linkCount - 1 do
                                    if not isPlain then
                                        nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY = linkBuffer[6 * n + 1],
                                                linkBuffer[6 * n + 3], linkBuffer[6 * n + 4], linkBuffer[6 * n + 5], linkBuffer[6 * n + 6]
                                    end
                                    local reaches = shoreTurnCount > 0 or seesAll
                                    if shoreTurnCount > 0 then
                                        for k = 1, inside and 0 or shoreTurnCount do
                                            local countBefore = stateCount
                                            oweFromShore(k)
                                            pushState(nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY, shoreTurns.x[k],
                                                    shoreTurns.y[k], shoreTurns.c[k], 0, 1, state, rateBehind)
                                            if stateCount > countBefore then
                                                stateShoreTurn[stateCount] = shoreTurns.s[k]
                                            end
                                        end
                                    elseif seesAll then
                                        if not inside then
                                            pushState(nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY, rootX, rootY, cost, 0,
                                                    1, state, rateBehind)
                                        end
                                    else
                                        local rightSide0 = (partRightX - rootX) * (linkRightY - rootY) - (partRightY - rootY)
                                                * (linkRightX - rootX)
                                        local rightSide1 = (partRightX - rootX) * (linkLeftY - rootY) - (partRightY - rootY)
                                                * (linkLeftX - rootX)
                                        local leftSide0 = (partLeftX - rootX) * (linkRightY - rootY) - (partLeftY - rootY)
                                                * (linkRightX - rootX)
                                        local leftSide1 = (partLeftX - rootX) * (linkLeftY - rootY) - (partLeftY - rootY)
                                                * (linkLeftX - rootX)
                                        local rightLow, rightHigh = nonNegativePart(rightSide0, rightSide1)
                                        local leftLow, leftHigh = nonNegativePart(-leftSide0, -leftSide1)
                                        local low, high = rightLow > leftLow and rightLow or leftLow, rightHigh < leftHigh and rightHigh
                                                or leftHigh
                                        if high - low > 1e-9 then
                                            reaches = true
                                            if not inside then
                                                pushState(nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY, rootX, rootY, cost,
                                                        low, high, state, rateBehind)
                                            end
                                        end
                                        if turnsAtRight then
                                            low, high = nonNegativePart(-rightSide0, -rightSide1)
                                            if high - low > 1e-9 then
                                                reaches = true
                                                if not inside then
                                                    pushState(nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY, partRightX,
                                                            partRightY, cost + rate * distanceToRight, low, high, state, rateBehind)
                                                end
                                            end
                                        end
                                        if turnsAtLeft then
                                            low, high = nonNegativePart(leftSide0, leftSide1)
                                            if high - low > 1e-9 then
                                                reaches = true
                                                if not inside then
                                                    pushState(nextHalfPortal, linkRightX, linkRightY, linkLeftX, linkLeftY, partLeftX,
                                                            partLeftY, cost + rate * distanceToLeft, low, high, state, rateBehind)
                                                end
                                            end
                                        end
                                    end
                                    if inside and reaches then
                                        walkTop = walkTop + 2
                                        walk[walkTop - 1], walk[walkTop] = tileBase / 3 + (twin + 2 - (twin + 2) % 3) / 3, twin
                                    end
                                end
                            elseif triangleHere == nextTriangle and not isPlain then
                                leaveByEntryEdge(state, tile, edgeBehind, ownEdge, rootX, rootY, cost, partRightX, partRightY, partLeftX,
                                        partLeftY, rate, rateBehind)
                            end
                            bit = 2 * bit
                        end
                        if walkTop > 0 then
                            budget = budget - POLYGON_TRIANGLE_WORK - comparisonWork / 32
                            comparisonWork = 0
                            if budget <= 0 then
                                budget = yield()
                            end
                        end
                    end
                end
            end
        end
        if not bestState then
            return nil, 0, budget, nil, stateCount
        end
        local strip, stripCount, turnSpots = stripOfWay()
        return strip, stripCount, budget, turnSpots, stateCount
    end
    return go, releaseCorridor, narrowToCorridor
end

local pathOfWay

local function newRide(kept, startTriangle)
    if MOUNT_COST == 0 then
        return nil
    end
    local owed = not kept.back and -huge or kept.goesOn and not endsMount(rateOf(kept.area, startTriangle)) and MOUNT_COST or 0
    return {owed = owed, cost = 0, gap = 0, count = 0, ax = {}, ay = {}, bx = {}, by = {}, most = {}}
end

local function rideOn(ride, rate, length, ax, ay, bx, by)
    local charge = endsMount(rate) and ride.owed > 0 and ride.owed or 0
    ride.owed, ride.cost = owedAfter(ride.owed, rate, length, MOUNT_COST), ride.cost + charge
    if not endsMount(rate) then
        ride.gap = ride.gap + length
        return
    end
    local n = ride.count
    if n > 0 and ride.gap <= DETOUR_GAP then
        ride.most[n] = ride.most[n] + ride.gap + charge + rate * length
    else
        n = n + 1
        ride.count, ride.ax[n], ride.ay[n], ride.most[n] = n, ax, ay, DETOUR_SLACK + MOUNT_COST + rate * length
    end
    ride.bx[n], ride.by[n], ride.gap = bx, by, 0
end

local function costOfRide(kept, ride, endsMounted)
    if not ride then
        return 0
    elseif not endsMounted then
        return ride.cost + (ride.owed > 0 and ride.owed or 0)
    end
    return ride.cost + (not kept.back and ride.owed >= 0 and MOUNT_COST or 0)
end

local function stripOfMiddles(area, startTriangle, goalTriangle, startX, startY, goalX, goalY, budget, manyGoals, backward)
    turnPointsLooked = 0
    local bestCost, parentOf = newPagedTable(), newPagedTable()
    local heapPriority, heapHalfPortal, heapCost, heapSize = {}, {}, {}, 0
    local linkBuffer = {}
    local base = area.base
    local dropEntry, dropExit, dropCost, dropCount = area.dropFrom, area.dropTo, area.dropCost, area.drops
    if backward then
        dropEntry, dropExit = dropExit, dropEntry
    end
    local wet, steep, leastRate = area.wet, area.steep, area.least or 1
    local isSlopeWay = area.dropSlope
    local trianglesBesideGoal = steep and goalTriangle and trianglesBeside(area, goalTriangle, goalX, goalY)
    local trianglesAtFoot, goalFootX, goalFootY, goalFootDistance, goalFootNode
    if steep and goalTriangle and leanOf(area, goalTriangle) then
        local footEdge, footX, footY, footDistance = slopeFoot(area, goalTriangle, goalX, goalY, not backward)
        if footEdge then
            trianglesAtFoot, goalFootX, goalFootY, goalFootDistance, goalFootNode = trianglesBeside(area, goalTriangle, footX, footY),
                    footX, footY, (wet and rateOf(area, goalTriangle) or 1) * footDistance,
                    TURN_POINTS_PER_EDGE * footEdge + GOAL_FOOT_TURN_POINT
        end
    end
    local nodeCrossing, pointLegs = newCrossing(), newCrossing()
    local borderNodeList = {id = {}, x = {}, y = {}}

    local function pushHeap(priority, halfPortal, cost)
        heapSize = heapSize + 1
        local slot = heapSize
        while slot > 1 do
            local parentSlot = (slot - slot % 2) / 2
            if heapPriority[parentSlot] <= priority then
                break
            end
            heapPriority[slot], heapHalfPortal[slot], heapCost[slot] = heapPriority[parentSlot], heapHalfPortal[parentSlot],
                    heapCost[parentSlot]
            slot = parentSlot
        end
        heapPriority[slot], heapHalfPortal[slot], heapCost[slot] = priority, halfPortal, cost
    end

    local function relaxNode(node, cost, parent, x, y)
        local nodeHalfPortal = -SLOPE_NODE_BASE - node
        local page = pageNumber(nodeHalfPortal)
        if cost < (bestCost[page][nodeHalfPortal] or huge) then
            bestCost[page][nodeHalfPortal], parentOf[page][nodeHalfPortal] = cost, parent
            pushHeap(manyGoals and cost or cost + leastRate * distance(x, y, goalX, goalY), nodeHalfPortal, cost)
        end
    end
    local function spreadFrom(triangle, x, y, cost, parent, edgeBehind, ownEdge, rate)
        if steep and leanOf(area, triangle) then
            local edgeOn, otherEdgeOn
            for areaEdge = 3 * triangle - 2, 3 * triangle do
                local px, py, qx, qy = edgeEnds(area, areaEdge)
                if isOnEdge(px, py, qx, qy, x, y) then
                    edgeOn, otherEdgeOn = areaEdge, edgeOn
                end
            end
            pointLegs.legs = 0
            addLegs(area, triangle, x, y, backward, pointLegs)
            budget = budget - pointLegs.legs / 8
            for n = 1, pointLegs.legs do
                relaxNode(pointLegs.id[n], cost + pointLegs.d[n], parent, pointLegs.x[n], pointLegs.y[n])
            end
            if parent == 0 then
                if edgeOn then
                    relaxNode(TURN_POINTS_PER_EDGE * edgeOn + PLACE_TURN_POINT, cost, parent, x, y)
                end
                if otherEdgeOn then
                    relaxNode(TURN_POINTS_PER_EDGE * otherEdgeOn + PLACE_TURN_POINT, cost, parent, x, y)
                end
                local footEdge, footX, footY, footDistance = slopeFoot(area, triangle, x, y, backward)
                if footEdge then
                    relaxNode(TURN_POINTS_PER_EDGE * footEdge + PLACE_FOOT_TURN_POINT, cost + rate * footDistance, parent, footX, footY)
                end
            end
            return
        end
        local tile = tileOf(area, 3 * triangle)
        local firstEdge = 3 * triangle - 2 - base[tile]
        for tileEdge = firstEdge, firstEdge + 2 do
            for n = 0, edgeLinks(area, tile, tileEdge, linkBuffer) - 1 do
                local entry = 6 * n
                local nextHalfPortal = linkBuffer[entry + 1]
                if not (base[tile] + tileEdge == edgeBehind and linkBuffer[entry + 2] == ownEdge) then
                    local page = pageNumber(nextHalfPortal)
                    local costBefore = bestCost[page][nextHalfPortal] or huge
                    if costBefore ~= -huge then
                        local middleX, middleY = (linkBuffer[entry + 3] + linkBuffer[entry + 5]) / 2,
                                (linkBuffer[entry + 4] + linkBuffer[entry + 6]) / 2
                        local nextCost = cost + rate * distance(x, y, middleX, middleY)
                        if nextCost < costBefore then
                            bestCost[page][nextHalfPortal], parentOf[page][nextHalfPortal] = nextCost, parent
                            pushHeap(manyGoals and nextCost or nextCost + leastRate * distance(middleX, middleY, goalX, goalY),
                                    nextHalfPortal, nextCost)
                        end
                    end
                end
            end
        end
        local dropsHere = dropEntry.at[triangle]
        for n = 1, dropsHere and #dropsHere or 0 do
            local drop = dropsHere[n]
            local nextCost = cost + rate * distance(x, y, dropEntry.x[drop], dropEntry.y[drop]) + dropCost[drop]
            local page = pageNumber(-drop)
            if (manyGoals or not isSlopeWay[drop]) and nextCost < (bestCost[page][-drop] or huge) then
                bestCost[page][-drop], parentOf[page][-drop] = nextCost, parent
                pushHeap(manyGoals and nextCost or nextCost + leastRate * distance(dropExit.x[drop], dropExit.y[drop], goalX, goalY),
                        -drop, nextCost)
            end
        end
        for n = 1, steep and not manyGoals and borderNodes(area, triangle, borderNodeList) or 0 do
            relaxNode(borderNodeList.id[n], cost + rate * distance(x, y, borderNodeList.x[n], borderNodeList.y[n]), parent,
                    borderNodeList.x[n], borderNodeList.y[n])
        end
    end
    spreadFrom(startTriangle, startX, startY, 0, 0, nil, nil, wet and rateOf(area, startTriangle) or 1)
    local function stripTo(halfPortal)
        local strip, count = {}, 0
        while halfPortal ~= 0 do
            count = count + 1
            strip[count] = halfPortal
            halfPortal = parentOf[pageNumber(halfPortal)][halfPortal]
        end
        for n = 1, (count - count % 2) / 2 do
            strip[n], strip[count + 1 - n] = strip[count + 1 - n], strip[n]
        end
        return strip, count
    end
    local goalCost, goalParent, goalOverFoot = huge, 0, false
    local function relaxGoal(goal, total, halfPortal)
        if not manyGoals.found[goal] and total < (manyGoals.best[goal] or huge) then
            manyGoals.best[goal], manyGoals.from[goal] = total, halfPortal
            pushHeap(total, -dropCount - goal, total)
        end
    end
    local function standAt(triangle, x, y, cost, halfPortal, edgeBehind, ownEdge)
        local rate = wet and rateOf(area, triangle) or 1
        local leanX, leanY, leanLimit
        if steep then
            leanX, leanY, leanLimit = leanOf(area, triangle)
        end
        if (triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]))
                and (not leanX or coneAdmits(leanX, leanY, leanLimit, x, y, goalX, goalY, backward)) then
            local total = cost + rate * distance(x, y, goalX, goalY)
            if total < goalCost then
                goalCost, goalParent, goalOverFoot = total, halfPortal, false
                pushHeap(total, 0, total)
            end
        end
        if trianglesAtFoot and trianglesAtFoot[triangle] and (not leanX
                or coneAdmits(leanX, leanY, leanLimit, x, y, goalFootX, goalFootY, backward)) then
            local total = cost + rate * distance(x, y, goalFootX, goalFootY) + goalFootDistance
            if total < goalCost then
                goalCost, goalParent, goalOverFoot = total, halfPortal, true
                pushHeap(total, 0, total)
            end
        end
        local goalsHere = manyGoals and manyGoals.at[triangle]
        for number = 1, goalsHere and #goalsHere or 0 do
            local goal = goalsHere[number]
            if not leanX or coneAdmits(leanX, leanY, leanLimit, x, y, manyGoals.x[goal], manyGoals.y[goal], backward) then
                relaxGoal(goal, cost + rate * distance(x, y, manyGoals.x[goal], manyGoals.y[goal]), halfPortal)
            end
        end
        spreadFrom(triangle, x, y, cost, halfPortal, edgeBehind, ownEdge, rate)
    end
    while heapSize > 0 do
        local halfPortal, cost = heapHalfPortal[1], heapCost[1]
        local lastPriority, lastHalfPortal, lastCost = heapPriority[heapSize], heapHalfPortal[heapSize], heapCost[heapSize]
        heapSize = heapSize - 1
        local slot = 1
        while true do
            local childSlot = 2 * slot
            if childSlot > heapSize then
                break
            end
            if childSlot < heapSize and heapPriority[childSlot + 1] < heapPriority[childSlot] then
                childSlot = childSlot + 1
            end
            if heapPriority[childSlot] >= lastPriority then
                break
            end
            heapPriority[slot], heapHalfPortal[slot], heapCost[slot] = heapPriority[childSlot], heapHalfPortal[childSlot],
                    heapCost[childSlot]
            slot = childSlot
        end
        heapPriority[slot], heapHalfPortal[slot], heapCost[slot] = lastPriority, lastHalfPortal, lastCost
        budget, turnPointsLooked = budget - 0.25 - turnPointsLooked / 32, 0
        if budget <= 0 then
            budget = yield()
        end
        if halfPortal == 0 then
            local strip, count = stripTo(goalParent)
            if goalOverFoot then
                count = count + 1
                strip[count] = -SLOPE_NODE_BASE - goalFootNode
            end
            return strip, count, budget
        elseif halfPortal <= -SLOPE_NODE_BASE then
            if bestCost[pageNumber(halfPortal)][halfPortal] ~= -huge then
                bestCost[pageNumber(halfPortal)][halfPortal] = -huge
                local node = -halfPortal - SLOPE_NODE_BASE
                local x, y = nodePoint(area, node, startX, startY, backward)
                crossSlopeEdge(area, (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE, x, y, backward, nodeCrossing)
                budget = budget - 1 - nodeCrossing.legs / 4
                if budget <= 0 then
                    budget = yield()
                end
                for n = 1, nodeCrossing.legs do
                    relaxNode(nodeCrossing.id[n], cost + nodeCrossing.d[n], halfPortal, nodeCrossing.x[n], nodeCrossing.y[n])
                end
                for n = 1, nodeCrossing.hosts do
                    local triangle = nodeCrossing.host[n]
                    local leanX, leanY, leanLimit = leanOf(area, triangle)
                    local rate = wet and rateOf(area, triangle) or 1
                    if (triangle == goalTriangle or (trianglesBesideGoal and trianglesBesideGoal[triangle]))
                            and coneAdmits(leanX, leanY, leanLimit, x, y, goalX, goalY, backward) then
                        local total = cost + rate * distance(x, y, goalX, goalY)
                        if total < goalCost then
                            goalCost, goalParent, goalOverFoot = total, halfPortal, false
                            pushHeap(total, 0, total)
                        end
                    end
                    if trianglesAtFoot and trianglesAtFoot[triangle] and coneAdmits(leanX, leanY, leanLimit, x, y, goalFootX, goalFootY,
                            backward) then
                        local total = cost + rate * distance(x, y, goalFootX, goalFootY) + goalFootDistance
                        if total < goalCost then
                            goalCost, goalParent, goalOverFoot = total, halfPortal, true
                            pushHeap(total, 0, total)
                        end
                    end
                    local goalsHere = manyGoals and manyGoals.at[triangle]
                    for number = 1, goalsHere and #goalsHere or 0 do
                        local goal = goalsHere[number]
                        if coneAdmits(leanX, leanY, leanLimit, x, y, manyGoals.x[goal], manyGoals.y[goal], backward) then
                            relaxGoal(goal, cost + rate * distance(x, y, manyGoals.x[goal], manyGoals.y[goal]), halfPortal)
                        end
                    end
                end
                for n = 1, nodeCrossing.lands do
                    standAt(nodeCrossing.land[n], x, y, cost, halfPortal)
                end
            end
        elseif halfPortal < -dropCount then
            local goal = -halfPortal - dropCount
            if not manyGoals.found[goal] then
                local strip, count = stripTo(manyGoals.from[goal])
                local ride = newRide(manyGoals)
                local route
                route, budget = pathOfWay(area, strip, count, nil, startX, startY, manyGoals.x[goal], manyGoals.y[goal], budget, backward,
                        manyGoals.t[goal], ride)
                manyGoals.found[goal] = route.cost + costOfRide(manyGoals, ride, manyGoals.mounted[goal])
                manyGoals.want = manyGoals.want - 1
                if manyGoals.want == 0 then
                    return nil, 0, budget
                end
            end
        elseif bestCost[pageNumber(halfPortal)][halfPortal] ~= -huge then
            bestCost[pageNumber(halfPortal)][halfPortal] = -huge
            budget = budget - 1
            if budget <= 0 then
                budget = yield()
            end
            local x, y, triangle, edgeBehind, ownEdge
            if halfPortal < 0 then
                x, y, triangle = dropExit.x[-halfPortal], dropExit.y[-halfPortal], dropExit.t[-halfPortal]
            else
                local portalRightX, portalRightY, portalLeftX, portalLeftY, needsJump
                portalRightX, portalRightY, portalLeftX, portalLeftY, edgeBehind, needsJump = portalOf(area, halfPortal)
                x, y = (portalRightX + portalLeftX) / 2, (portalRightY + portalLeftY) / 2
                ownEdge = (halfPortal - halfPortal % LINKS_PER_EDGE) / LINKS_PER_EDGE
                triangle = (edgeBehind + 2 - (edgeBehind + 2) % 3) / 3
                if needsJump then
                    cost = cost + JUMP
                end
            end
            standAt(triangle, x, y, cost, halfPortal, edgeBehind, ownEdge)
        end
    end
    return nil, 0, budget
end

local function funnel(startX, startY, goalX, goalY, portalLeftX, portalLeftY, portalRightX, portalRightY, firstPortal, lastPortal, pathX,
        pathY, pathPortal, pointCount, budget)
    local countBefore = pointCount
    local apexX, apexY, apexPortal = startX, startY, firstPortal - 1
    local leftX, leftY, leftPortal, rightX, rightY, rightPortal = startX, startY, apexPortal, startX, startY, apexPortal
    local current = firstPortal
    local savedLeftX, savedLeftY, savedRightX, savedRightY = portalLeftX[lastPortal + 1], portalLeftY[lastPortal + 1],
            portalRightX[lastPortal + 1], portalRightY[lastPortal + 1]
    portalLeftX[lastPortal + 1], portalLeftY[lastPortal + 1], portalRightX[lastPortal + 1], portalRightY[lastPortal + 1] = goalX, goalY,
            goalX, goalY
    while current <= lastPortal + 1 do
        local thisLeftX, thisLeftY, thisRightX, thisRightY = portalLeftX[current], portalLeftY[current], portalRightX[current],
                portalRightY[current]
        local apexMoved = false
        local passesThrough
        do
            local ux, uy, vx, vy = thisLeftX - apexX, thisLeftY - apexY, thisRightX - apexX, thisRightY - apexY
            local crossProduct = ux * vy - uy * vx
            passesThrough = ux * vx + uy * vy < 0 and crossProduct * crossProduct <= 1e-18 * (ux * ux + uy * uy) * (vx * vx + vy * vy)
        end
        if not passesThrough and (rightX - apexX) * (thisRightY - apexY) - (rightY - apexY) * (thisRightX - apexX) >= 0 then
            if (apexX == rightX and apexY == rightY) or (leftX - apexX) * (thisRightY - apexY) - (leftY - apexY)
                    * (thisRightX - apexX) <= 0 then
                rightX, rightY, rightPortal = thisRightX, thisRightY, current
            else
                pointCount = pointCount + 1
                pathX[pointCount], pathY[pointCount], pathPortal[pointCount] = leftX, leftY, leftPortal
                apexX, apexY, apexPortal = leftX, leftY, leftPortal
                apexMoved = true
            end
        end
        if not passesThrough and not apexMoved and (leftX - apexX) * (thisLeftY - apexY) - (leftY - apexY) * (thisLeftX - apexX) <= 0 then
            if (apexX == leftX and apexY == leftY) or (rightX - apexX) * (thisLeftY - apexY) - (rightY - apexY)
                    * (thisLeftX - apexX) >= 0 then
                leftX, leftY, leftPortal = thisLeftX, thisLeftY, current
            else
                pointCount = pointCount + 1
                pathX[pointCount], pathY[pointCount], pathPortal[pointCount] = rightX, rightY, rightPortal
                apexX, apexY, apexPortal = rightX, rightY, rightPortal
                apexMoved = true
            end
        end
        if not apexMoved and (leftX ~= apexX or leftY ~= apexY) and (rightX ~= apexX or rightY ~= apexY) then
            local ux, uy, vx, vy = leftX - apexX, leftY - apexY, rightX - apexX, rightY - apexY
            local leftSquared, rightSquared = ux * ux + uy * uy, vx * vx + vy * vy
            local crossProduct = ux * vy - uy * vx
            if crossProduct * crossProduct <= 1e-18 * leftSquared * rightSquared and ux * vx + uy * vy > 0 then
                pointCount = pointCount + 1
                if leftSquared <= rightSquared then
                    pathX[pointCount], pathY[pointCount], pathPortal[pointCount] = leftX, leftY, leftPortal
                    apexX, apexY, apexPortal = leftX, leftY, leftPortal
                else
                    pathX[pointCount], pathY[pointCount], pathPortal[pointCount] = rightX, rightY, rightPortal
                    apexX, apexY, apexPortal = rightX, rightY, rightPortal
                end
                apexMoved = true
            end
        end
        if apexMoved then
            leftX, leftY, leftPortal, rightX, rightY, rightPortal = apexX, apexY, apexPortal, apexX, apexY, apexPortal
            current = apexPortal + 1
        else
            current = current + 1
        end
        budget = budget - 0.25
        if budget <= 0 then
            budget = yield()
        end
    end
    portalLeftX[lastPortal + 1], portalLeftY[lastPortal + 1], portalRightX[lastPortal + 1], portalRightY[lastPortal + 1] = savedLeftX,
            savedLeftY, savedRightX, savedRightY
    if pointCount == countBefore or pathX[pointCount] ~= goalX or pathY[pointCount] ~= goalY then
        pointCount = pointCount + 1
        pathX[pointCount], pathY[pointCount] = goalX, goalY
    end
    pathPortal[pointCount] = lastPortal + 1
    return pointCount, budget
end

local function blankRoute()
    return {found = true, n = 0, x = {}, y = {}, tile = {}, triangle = {}, marks = 0, markX = {}, markY = {}, markAt = {}, markJump = {},
            markTile = {}, markTriangle = {},
            stops = 0, stopX = {}, stopY = {}, stopAt = {}, stopTile = {}, stopTriangle = {}, drops = 0, dropAt = {}, dropJump = {},
                    dropTall = {}, dropLift = {}, dropDive = {}, dropLine = {}, insides = 0, insideFrom = {}, insideTo = {},
            insideGoesOn = false, waterAtStart = 0, waterAtEnd = 0, onlyWater = true}
end

local function straightRoute(area, tile, triangle, ax, ay, bx, by)
    local areaTriangle = area.base[tile] / 3 + triangle
    local route = blankRoute()
    route.n, route.length = 2, distance(ax, ay, bx, by)
    route.cost = rateOf(area, areaTriangle) * route.length
    local recordInside, finishInside = insideRecorder(route)
    recordInside(surroundingsOf(area, areaTriangle), 0)
    finishInside(route.length)
    route.x[1], route.y[1], route.x[2], route.y[2] = ax, ay, bx, by
    route.tile[1], route.triangle[1], route.tile[2], route.triangle[2] = tile, triangle, tile, triangle
    return route
end

local function pathThroughStrip(area, strip, count, turnSpots, startX, startY, goalX, goalY, budget, ride)
    local portalLeftX, portalLeftY, portalRightX, portalRightY, edgeBehind, jump, portalKind, rateAfter = {}, {}, {}, {}, {}, {}, {}, {}
    local wet = area.wet
    local firstEdge = (strip[1] - strip[1] % LINKS_PER_EDGE) / LINKS_PER_EDGE
    rateAfter[0] = wet and rateOf(area, (firstEdge + 2 - (firstEdge + 2) % 3) / 3) or 1
    for k = 1, count do
        portalRightX[k], portalRightY[k], portalLeftX[k], portalLeftY[k], edgeBehind[k], jump[k] = portalOf(area, strip[k])
        portalKind[k] = 0
        rateAfter[k] = wet and rateOf(area, (edgeBehind[k] + 2 - (edgeBehind[k] + 2) % 3) / 3) or 1
        budget = budget - 0.5
        if budget <= 0 then
            budget = yield()
        end
    end
    local joins = {}
    local k = 1
    while k <= count do
        local nextHalfPortal = strip[k + 1]
        if k < count and (nextHalfPortal - nextHalfPortal % LINKS_PER_EDGE) / LINKS_PER_EDGE == edgeBehind[k] then
            local px, py, qx, qy = edgeEnds(area, edgeBehind[k])
            local inFrom, inTo = positionOnLine(px, py, qx, qy, portalRightX[k], portalRightY[k]),
                    positionOnLine(px, py, qx, qy, portalLeftX[k], portalLeftY[k])
            if inFrom > inTo then
                inFrom, inTo = inTo, inFrom
            end
            local outFrom, outTo = positionOnLine(px, py, qx, qy, portalRightX[k + 1], portalRightY[k + 1]),
                    positionOnLine(px, py, qx, qy, portalLeftX[k + 1], portalLeftY[k + 1])
            local low, high = outFrom > inFrom and outFrom or inFrom, outTo < inTo and outTo or inTo
            local join = {at = k, span = 2, before = rateAfter[k - 1], after = rateAfter[k + 1], px = px, py = py, qx = qx, qy = qy}
            if high >= low - 1e-9 then
                if high < low then
                    high = low
                end
                local position = (low + high) / 2
                local spot = turnSpots and turnSpots[k + 1]
                if spot then
                    position = positionOnLine(px, py, qx, qy, portalRightX[k + 1] + spot * (portalLeftX[k + 1] - portalRightX[k + 1]),
                            portalRightY[k + 1] + spot * (portalLeftY[k + 1] - portalRightY[k + 1]))
                    if position < low then
                        position = low
                    elseif position > high then
                        position = high
                    end
                end
                join.low, join.high, join.t = low, high, position
            elseif outTo < inFrom then
                join.inX, join.inY, join.outX, join.outY = px + inFrom * (qx - px), py + inFrom * (qy - py), portalLeftX[k + 1],
                        portalLeftY[k + 1]
            else
                join.inX, join.inY, join.outX, join.outY = px + inTo * (qx - px), py + inTo * (qy - py), portalRightX[k + 1],
                        portalRightY[k + 1]
            end
            joins[#joins + 1] = join
            portalKind[k], portalKind[k + 1] = 1, 1
            k = k + 2
        elseif rateAfter[k] ~= rateAfter[k - 1] then
            joins[#joins + 1] = {at = k, span = 1, before = rateAfter[k - 1], after = rateAfter[k], px = portalRightX[k],
                    py = portalRightY[k], qx = portalLeftX[k], qy = portalLeftY[k],
                                 low = 0, high = 1, t = turnSpots and turnSpots[k] or 0.5}
            k = k + 1
        else
            k = k + 1
        end
    end

    local pathX, pathY, pathPortal, pointCount
    for pass = 1, MAX_JOIN_PASSES do
        pathX, pathY, pathPortal, pointCount = {startX}, {startY}, {0}, 1
        local firstPortal, ax, ay = 1, startX, startY
        for j = 1, #joins + 1 do
            local join = joins[j]
            local lastPortal, bx, by = count, goalX, goalY
            if join then
                lastPortal = join.at - 1
                if join.t then
                    join.inX, join.inY = join.px + join.t * (join.qx - join.px), join.py + join.t * (join.qy - join.py)
                    join.outX, join.outY = join.inX, join.inY
                end
                bx, by = join.inX, join.inY
            end
            pointCount, budget = funnel(ax, ay, bx, by, portalLeftX, portalLeftY, portalRightX, portalRightY, firstPortal, lastPortal,
                    pathX, pathY, pathPortal, pointCount, budget)
            join = joins[j]
            if join then
                join.last = pointCount
                if join.t == nil then
                    pointCount = pointCount + 1
                    pathX[pointCount], pathY[pointCount], pathPortal[pointCount] = join.outX, join.outY, join.at + 1
                else
                    pathPortal[pointCount] = join.at + join.span - 1
                end
                firstPortal, ax, ay = join.at + join.span, join.outX, join.outY
            end
        end
        local largestMove = 0
        for j = 1, pass < MAX_JOIN_PASSES and #joins or 0 do
            local join = joins[j]
            if join.t then
                local pointBefore, pointAfter = join.last - 1, join.last + 1
                local position
                if join.before == join.after then
                    position = shortestTouch(join.px, join.py, join.qx, join.qy, join.low, join.high, pathX[pointBefore],
                            pathY[pointBefore], pathX[pointAfter], pathY[pointAfter])
                else
                    position = cheapestBend(join.px, join.py, join.qx, join.qy, join.low, join.high, pathX[pointBefore],
                            pathY[pointBefore], join.before, pathX[pointAfter], pathY[pointAfter], join.after)
                end
                local move = abs(position - join.t) * distance(join.px, join.py, join.qx, join.qy)
                if move > largestMove then
                    largestMove = move
                end
                join.t = position
            end
        end
        if largestMove < 1e-7 then
            break
        end
    end

    local route = blankRoute()
    local routeX, routeY, routePoints = route.x, route.y, 1
    routeX[1], routeY[1] = startX, startY
    local lastX, lastY = startX, startY
    local function ownerOf(areaEdge)
        local tile = tileOf(area, areaEdge)
        return tile, (areaEdge - area.base[tile] + 2 - (areaEdge - area.base[tile] + 2) % 3) / 3
    end
    route.tile[1], route.triangle[1] = ownerOf((strip[1] - strip[1] % LINKS_PER_EDGE) / LINKS_PER_EDGE)
    local length, jumps, cost = 0, 0, 0
    local recordInside, finishInside = insideRecorder(route)
    recordInside(surroundingsOf(area, (firstEdge + 2 - (firstEdge + 2) % 3) / 3), 0)
    for point = 2, pointCount do
        for portal = pathPortal[point - 1] + 1, pathPortal[point] do
            if portal <= count and jump[portal] then
                jumps = jumps + 1
            end
            if portal <= count then
                local crossX, crossY = pathX[point], pathY[point]
                local insidePiece = portalKind[portal] == 0 and portal < pathPortal[point]
                if insidePiece then
                    local ex, ey = portalLeftX[portal] - portalRightX[portal], portalLeftY[portal] - portalRightY[portal]
                    local side0 = ex * (pathY[point - 1] - portalRightY[portal]) - ey * (pathX[point - 1] - portalRightX[portal])
                    local side1 = ex * (pathY[point] - portalRightY[portal]) - ey * (pathX[point] - portalRightX[portal])
                    local fraction = side0 == side1 and 0 or side0 / (side0 - side1)
                    if fraction < 0 then
                        fraction = 0
                    elseif fraction > 1 then
                        fraction = 1
                    end
                    crossX, crossY = pathX[point - 1] + fraction * (pathX[point] - pathX[point - 1]),
                            pathY[point - 1] + fraction * (pathY[point] - pathY[point - 1])
                end
                recordInside(surroundingsOf(area, (edgeBehind[portal] + 2 - (edgeBehind[portal] + 2) % 3) / 3),
                        length + distance(routeX[routePoints], routeY[routePoints], crossX, crossY))
                if jump[portal] or strip[portal] % LINKS_PER_EDGE >= FIRST_TILE_LINE_LINK then
                    local markCount = route.marks + 1
                    route.marks = markCount
                    route.markX[markCount], route.markY[markCount], route.markAt[markCount], route.markJump[markCount] = crossX, crossY,
                            routePoints, jump[portal]
                    route.markTile[markCount], route.markTriangle[markCount] = ownerOf(edgeBehind[portal])
                end
                if insidePiece and distance(crossX, crossY, lastX, lastY) >= STOP_SPACING
                        and distance(crossX, crossY, pathX[point], pathY[point]) >= STOP_SPACING / 2 then
                    local stopCount = route.stops + 1
                    route.stops = stopCount
                    route.stopX[stopCount], route.stopY[stopCount], route.stopAt[stopCount] = crossX, crossY, routePoints
                    route.stopTile[stopCount], route.stopTriangle[stopCount] = ownerOf(edgeBehind[portal])
                    lastX, lastY = crossX, crossY
                end
            end
        end
        if pathX[point] ~= routeX[routePoints] or pathY[point] ~= routeY[routePoints] then
            local stepLength = distance(pathX[point], pathY[point], routeX[routePoints], routeY[routePoints])
            length, cost = length + stepLength, cost + rateAfter[pathPortal[point - 1]] * stepLength
            if ride then
                rideOn(ride, rateAfter[pathPortal[point - 1]], stepLength, routeX[routePoints], routeY[routePoints], pathX[point],
                        pathY[point])
            end
            routePoints = routePoints + 1
            routeX[routePoints], routeY[routePoints] = pathX[point], pathY[point]
            route.tile[routePoints],
                    route.triangle[routePoints] = ownerOf(edgeBehind[pathPortal[point] <= count and pathPortal[point] or count])
            lastX, lastY = pathX[point], pathY[point]
        end
    end
    finishInside(length)
    route.n, route.length, route.cost = routePoints, length, cost + JUMP * jumps
    for k = 1, route.marks do
        if route.markAt[k] >= routePoints and routePoints > 1 then
            route.markAt[k] = routePoints - 1
        end
    end
    return route, budget
end

function pathOfWay(area, strip, count, turnSpots, startX, startY, goalX, goalY, budget, backward, goalTriangle, ride)
    local firstNegative = 1
    while firstNegative <= count and strip[firstNegative] > 0 do
        firstNegative = firstNegative + 1
    end
    if firstNegative > count then
        return pathThroughStrip(area, strip, count, turnSpots, startX, startY, goalX, goalY, budget, ride)
    end
    local dropEntry, dropExit = area.dropFrom, area.dropTo
    if backward then
        dropEntry, dropExit = dropExit, dropEntry
    end
    local route = blankRoute()
    local length, cost = 0, 0
    local firstOfPiece, ax, ay = 1, startX, startY
    local startsAtLastPoint = false
    for k = firstNegative, count + 1 do
        local negated = k <= count and strip[k] < 0 and -strip[k]
        if negated or k > count then
            local drop = negated and negated < SLOPE_NODE_BASE and negated
            local bx, by, triangle = goalX, goalY, goalTriangle
            if drop then
                bx, by, triangle = dropEntry.x[drop], dropEntry.y[drop], dropEntry.t[drop]
            elseif negated then
                local node = negated - SLOPE_NODE_BASE
                bx, by = nodePoint(area, node, startX, startY, backward, goalX, goalY)
                local areaEdge = (node - node % TURN_POINTS_PER_EDGE) / TURN_POINTS_PER_EDGE
                triangle = (areaEdge + 2 - (areaEdge + 2) % 3) / 3
                if node % TURN_POINTS_PER_EDGE == GOAL_FOOT_TURN_POINT and k == firstOfPiece and k > 1
                        and -strip[k - 1] < SLOPE_NODE_BASE then
                    triangle = dropExit.t[-strip[k - 1]]
                end
            elseif k == firstOfPiece and -strip[k - 1] < SLOPE_NODE_BASE then
                triangle = dropExit.t[-strip[k - 1]]
            end
            local pieceRoute
            if k > firstOfPiece then
                local pieceStrip, pieceSpots = {}, {}
                for n = firstOfPiece, k - 1 do
                    pieceStrip[n - firstOfPiece + 1], pieceSpots[n - firstOfPiece + 1] = strip[n], turnSpots and turnSpots[n]
                end
                pieceRoute, budget = pathThroughStrip(area, pieceStrip, k - firstOfPiece, pieceSpots, ax, ay, bx, by, budget,
                        ride)
            else
                local tile = tileOf(area, 3 * triangle)
                pieceRoute = straightRoute(area, tile, triangle - area.base[tile] / 3, ax, ay, bx, by)
                if ax == bx and ay == by then
                    pieceRoute.n = 1
                elseif ride then
                    rideOn(ride, rateOf(area, triangle), pieceRoute.length, ax, ay, bx, by)
                end
                budget = budget - 0.5
                if budget <= 0 then
                    budget = yield()
                end
            end
            local skip = startsAtLastPoint and route.n > 0 and 1 or 0
            local pointsBefore = route.n - skip
            if skip == 1 and area.steep and leanOf(area, area.base[route.tile[pointsBefore + 1]] / 3 + route.triangle[pointsBefore + 1])
                and not leanOf(area, area.base[pieceRoute.tile[1]] / 3 + pieceRoute.triangle[1]) then
                route.tile[pointsBefore + 1], route.triangle[pointsBefore + 1] = pieceRoute.tile[1], pieceRoute.triangle[1]
            end
            for point = 1 + skip, pieceRoute.n do
                route.x[pointsBefore + point], route.y[pointsBefore + point], route.tile[pointsBefore + point],
                        route.triangle[pointsBefore + point] = pieceRoute.x[point], pieceRoute.y[point], pieceRoute.tile[point],
                        pieceRoute.triangle[point]
            end
            for m = 1, pieceRoute.marks do
                local target = route.marks + m
                route.markX[target], route.markY[target], route.markAt[target], route.markJump[target] = pieceRoute.markX[m],
                        pieceRoute.markY[m], pointsBefore + pieceRoute.markAt[m], pieceRoute.markJump[m]
                route.markTile[target], route.markTriangle[target] = pieceRoute.markTile[m], pieceRoute.markTriangle[m]
            end
            for m = 1, pieceRoute.stops do
                local target = route.stops + m
                route.stopX[target], route.stopY[target], route.stopAt[target] = pieceRoute.stopX[m], pieceRoute.stopY[m],
                        pointsBefore + pieceRoute.stopAt[m]
                route.stopTile[target], route.stopTriangle[target] = pieceRoute.stopTile[m], pieceRoute.stopTriangle[m]
            end
            Search.addInsidesOf(route, pieceRoute, length)
            route.n, route.marks, route.stops = pointsBefore + pieceRoute.n, route.marks + pieceRoute.marks, route.stops + pieceRoute.stops
            length, cost = length + pieceRoute.length, cost + pieceRoute.cost
            if drop then
                route.drops = route.drops + 1
                route.dropAt[route.drops], route.dropJump[route.drops], route.dropLine[route.drops] = route.n, area.dropJump[drop],
                        area.dropLine[drop]
                route.dropTall[route.drops], route.dropLift[route.drops] = area.dropTall[drop], area.dropLift[drop]
                route.dropDive[route.drops] = area.dropDive[drop]
                ax, ay = dropExit.x[drop], dropExit.y[drop]
                length, cost = length + distance(bx, by, ax, ay), cost + area.dropCost[drop]
                startsAtLastPoint = false
            else
                ax, ay = bx, by
                startsAtLastPoint = true
            end
            firstOfPiece = k + 1
        end
    end
    route.length, route.cost = length, cost
    for k = 1, route.marks do
        if route.markAt[k] >= route.n then
            route.markAt[k] = route.n - 1
        end
    end
    return route, budget
end

function Search.reach(area, triangle, budget, backward, extraParts, x, y)
    budget = prepareLeans(area, prepareRates(area, budget or huge))
    local partOf, reached
    partOf, budget = connectedParts(area.mesh[1], budget)
    if not (x and area.steep and leanOf(area, triangle)) then
        x, y = nil, nil
    end
    reached, budget = reachedParts(area, partOf[triangle], backward, triangle, budget, extraParts, x, y)
    return reached, budget
end

local function straightIsWay(area, triangle, ax, ay, bx, by, backward)
    local leanX, leanY, leanLimit = leanOf(area, triangle)
    return not leanX or coneAdmits(leanX, leanY, leanLimit, ax, ay, bx, by, backward)
end

function Search.lengths(area, startTile, startTileTriangle, startX, startY, goals, budget, backward)
    budget = prepareLeans(area, prepareRates(area, budget or huge))
    local startTriangle = area.base[startTile] / 3 + startTileTriangle
    local partOf, reached
    if area.tiles == 1 then
        partOf, budget = connectedParts(area.mesh[1], budget)
        reached, budget = reachedParts(area, partOf[startTileTriangle], backward, startTileTriangle, budget)
    end
    local manyGoals = {at = {}, x = {}, y = {}, t = {}, want = 0, found = {}, best = {}, from = {}, mounted = {}, back = backward}
    local function putGoal(triangle, index)
        local goalsHere = manyGoals.at[triangle]
        if not goalsHere then
            goalsHere = {}
            manyGoals.at[triangle] = goalsHere
        end
        goalsHere[#goalsHere + 1] = index
    end
    local function addGoal(index, goalTriangle, x, y, mounted)
        if mounted == nil then
            mounted = backward
        end
        local trianglesBesideGoal = trianglesBeside(area, goalTriangle, x, y)
        local reachable = not reached or reached[partOf[goalTriangle]]
        if trianglesBesideGoal and reached then
            for otherTriangle in pairs(trianglesBesideGoal) do
                reachable = reachable or reached[partOf[otherTriangle]]
            end
        end
        if (goalTriangle == startTriangle or (trianglesBesideGoal and trianglesBesideGoal[startTriangle]))
                and (not area.steep or straightIsWay(area, startTriangle, startX, startY, x, y, backward)) then
            local ride, rate, length = newRide(manyGoals), rateOf(area, startTriangle), distance(startX, startY, x, y)
            if ride then
                rideOn(ride, rate, length, startX, startY, x, y)
            end
            manyGoals.found[index] = rate * length + costOfRide(manyGoals, ride, mounted)
        elseif not reachable then
            manyGoals.found[index] = false
        else
            putGoal(goalTriangle, index)
            if trianglesBesideGoal then
                for otherTriangle in pairs(trianglesBesideGoal) do
                    putGoal(otherTriangle, index)
                end
            end
            manyGoals.x[index], manyGoals.y[index], manyGoals.t[index], manyGoals.mounted[index] = x, y, goalTriangle, mounted
            manyGoals.want = manyGoals.want + 1
        end
    end
    local feet, goalCount = {}, #goals
    for index = 1, #goals do
        local goal = goals[index]
        local goalTriangle = area.base[goal[1]] / 3 + goal[2]
        addGoal(index, goalTriangle, goal[3], goal[4], goal[5])
        if area.steep and not manyGoals.found[index] and leanOf(area, goalTriangle) then
            local footEdge, footX, footY, footDistance = slopeFoot(area, goalTriangle, goal[3], goal[4], not backward)
            if footEdge then
                goalCount = goalCount + 1
                feet[goalCount] = {index, (area.wet and rateOf(area, goalTriangle) or 1) * footDistance}
                addGoal(goalCount, goalTriangle, footX, footY, goal[5])
            end
        end
    end
    local _
    if manyGoals.want > 0 then
        _, _, budget = stripOfMiddles(area, startTriangle, nil, startX, startY, nil, nil, budget, manyGoals, backward)
    end
    local lengths = {}
    for index = 1, #goals do
        lengths[index] = manyGoals.found[index] or false
    end
    for footGoal, footWay in pairs(feet) do
        local index, length = footWay[1], manyGoals.found[footGoal] and manyGoals.found[footGoal] + footWay[2]
        if length and not (lengths[index] and lengths[index] <= length) then
            lengths[index] = length
        end
    end
    return lengths, budget
end

function Search.corridor(xs, ys, count, width, budget)
    local corridor = {}
    budget = budget or huge
    local reach = width + CORRIDOR_CELL * 0.7072
    for k = 1, count - 1 do
        local ax, ay, bx, by = xs[k], ys[k], xs[k + 1], ys[k + 1]
        local ex, ey = bx - ax, by - ay
        local lengthSquared = ex * ex + ey * ey
        for cellX = floor((math.min(ax, bx) - width) / CORRIDOR_CELL), floor((math.max(ax, bx) + width) / CORRIDOR_CELL) do
            for cellY = floor((math.min(ay, by) - width) / CORRIDOR_CELL), floor((math.max(ay, by) + width) / CORRIDOR_CELL) do
                local px, py = (cellX + 0.5) * CORRIDOR_CELL, (cellY + 0.5) * CORRIDOR_CELL
                local along = lengthSquared > 0 and ((px - ax) * ex + (py - ay) * ey) / lengthSquared or 0
                if along < 0 then
                    along = 0
                elseif along > 1 then
                    along = 1
                end
                if distance(px, py, ax + along * ex, ay + along * ey) <= reach then
                    corridor[cellX * CORRIDOR_KEY_SPAN + cellY] = true
                end
                budget = budget - 0.125
            end
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    return corridor, budget
end

local function widenRoundSlowGround(corridor, ride, budget)
    local added = false
    for n = 1, ride.count do
        local ax, ay, bx, by, most = ride.ax[n], ride.ay[n], ride.bx[n], ride.by[n], ride.most[n]
        local middleX, middleY = (ax + bx) / 2, (ay + by) / 2
        for cellX = floor((middleX - most / 2) / CORRIDOR_CELL), floor((middleX + most / 2) / CORRIDOR_CELL) do
            for cellY = floor((middleY - most / 2) / CORRIDOR_CELL), floor((middleY + most / 2) / CORRIDOR_CELL) do
                local key, x, y = cellX * CORRIDOR_KEY_SPAN + cellY, (cellX + 0.5) * CORRIDOR_CELL, (cellY + 0.5) * CORRIDOR_CELL
                if not corridor[key] and distance(x, y, ax, ay) + distance(x, y, bx, by) <= most then
                    corridor[key], added = true, true
                end
            end
            budget = budget - most / CORRIDOR_CELL / 16
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    return added, budget
end

function Search.widenCorridor(corridor, minX, minY, maxX, maxY)
    for cellX = floor(minX / CORRIDOR_CELL) - 1, floor(maxX / CORRIDOR_CELL) + 1 do
        for cellY = floor(minY / CORRIDOR_CELL) - 1, floor(maxY / CORRIDOR_CELL) + 1 do
            corridor[cellX * CORRIDOR_KEY_SPAN + cellY] = true
        end
    end
end

function Search.keep(area, tile, triangle, x, y, backward, corridor, goesOn)
    local kept = {area = area, tile = tile, triangle = triangle, x = x, y = y, states = 0, back = backward, corridor = corridor,
            goesOn = goesOn}
    kept.go, kept.release, kept.narrow = statesFrom(area, area.base[tile] / 3 + triangle, x, y, backward, corridor, goesOn)
    return kept
end

function Search.narrow(kept, corridor, budget)
    kept.corridor = corridor
    return kept.narrow(corridor, budget)
end

function Search.from(kept, goalTile, goalTileTriangle, goalX, goalY, budget, maxStates, resume, costLimit)
    local area, startX, startY = kept.area, kept.x, kept.y
    budget = prepareLeans(area, prepareRates(area, budget or huge))
    local startTriangle, goalTriangle = area.base[kept.tile] / 3 + kept.triangle, area.base[goalTile] / 3 + goalTileTriangle
    if startTriangle == goalTriangle and straightIsWay(area, startTriangle, startX, startY, goalX, goalY, kept.back) then
        return straightRoute(area, goalTile, goalTileTriangle, startX, startY, goalX, goalY), budget
    end
    local trianglesBesideGoal = trianglesBeside(area, goalTriangle, goalX, goalY)
    if trianglesBesideGoal and trianglesBesideGoal[startTriangle] and straightIsWay(area, startTriangle, startX, startY, goalX, goalY,
            kept.back) then
        return straightRoute(area, kept.tile, kept.triangle, startX, startY, goalX, goalY), budget
    end
    local trianglesAtFoot, shortRoute
    if area.steep and leanOf(area, goalTriangle) then
        local footEdge, footX, footY, footDistance = slopeFoot(area, goalTriangle, goalX, goalY, not kept.back)
        trianglesAtFoot = footEdge and trianglesBeside(area, goalTriangle, footX, footY)
        if trianglesAtFoot and trianglesAtFoot[startTriangle] and straightIsWay(area, startTriangle, startX, startY, footX, footY,
                kept.back) then
            shortRoute = straightRoute(area, kept.tile, kept.triangle, startX, startY, footX, footY)
            shortRoute.x[3], shortRoute.y[3], shortRoute.tile[3], shortRoute.triangle[3] = goalX, goalY, goalTile, goalTileTriangle
            local ride = newRide(kept, startTriangle)
            if ride then
                rideOn(ride, rateOf(area, startTriangle), shortRoute.length, startX, startY, footX, footY)
                rideOn(ride, rateOf(area, goalTriangle), footDistance, footX, footY, goalX, goalY)
            end
            shortRoute.n, shortRoute.length, shortRoute.cost = 3, shortRoute.length + footDistance,
                    shortRoute.cost + rateOf(area, goalTriangle) * footDistance + costOfRide(kept, ride, kept.back)
        end
    end
    if area.tiles == 1 then
        local partOf, reached
        partOf, budget = connectedParts(area.mesh[1], budget)
        reached, budget = reachedParts(area, partOf[kept.triangle], kept.back, kept.triangle, budget)
        local reachable = reached[partOf[goalTileTriangle]]
        for n = 1, 2 do
            local beside = n == 1 and trianglesBesideGoal or n == 2 and trianglesAtFoot
            if beside then
                for otherTriangle in pairs(beside) do
                    reachable = reachable or reached[partOf[otherTriangle]]
                end
            end
        end
        if not reachable and area.steep and leanOf(area, goalTriangle) then
            reachable, budget = slopeGoalLinked(area, reached, kept, goalTileTriangle, goalX, goalY, budget)
        end
        if not reachable then
            return {found = false}, budget
        end
    end
    local strip, count, turnSpots
    if kept.busy then
        kept.go, kept.release, kept.narrow = statesFrom(area, startTriangle, startX, startY, kept.back, kept.corridor, kept.goesOn)
        kept.stopTriangle = nil
    end
    resume = resume and kept.stopTriangle == goalTriangle and kept.stopX == goalX and kept.stopY == goalY
    kept.busy = true
    local go, release = kept.go, kept.release
    if kept.corridor and not kept.corridor[corridorKey(goalX, goalY)] then
        kept.corridor = nil
        budget = release(budget)
    end
    strip, count, budget, turnSpots, kept.states = go(goalTriangle, goalX, goalY, budget, maxStates,
            shortRoute and shortRoute.cost or costLimit, resume)
    if not strip and kept.corridor and kept.states <= (maxStates or MAX_STATES) then
        kept.corridor = nil
        budget = release(budget)
        strip, count, budget, turnSpots, kept.states = go(goalTriangle, goalX, goalY, budget, maxStates, shortRoute and shortRoute.cost,
                true)
    end
    kept.busy = false
    if not strip and maxStates and kept.states > maxStates then
        kept.stopTriangle, kept.stopX, kept.stopY = goalTriangle, goalX, goalY
    else
        kept.stopTriangle = nil
    end
    local usedSecond = not strip and not maxStates and not shortRoute and not costLimit
    if usedSecond then
        strip, count, budget = stripOfMiddles(area, startTriangle, goalTriangle, startX, startY, goalX, goalY, budget, nil, kept.back)
    end
    if not strip then
        return shortRoute or {found = false}, budget
    end
    local function routeOf(strip, count, turnSpots)
        local ride = newRide(kept, startTriangle)
        local route
        route, budget = pathOfWay(area, strip, count, turnSpots, startX, startY, goalX, goalY, budget, kept.back, goalTriangle, ride)
        route.cost = route.cost + costOfRide(kept, ride, kept.back)
        return route, ride
    end
    local route, ride = routeOf(strip, count, turnSpots)
    if kept.corridor and not usedSecond and kept.states <= (maxStates or MAX_STATES) and canCostLessOutsideCorridor(route) then
        local continues = true
        kept.busy = true
        if ride and SWIM >= FOOT_SWIM and not Search.avoiding() then
            continues, budget = widenRoundSlowGround(kept.corridor, ride, budget)
            if continues then
                budget = kept.narrow(kept.corridor, budget)
            end
        else
            kept.corridor = nil
            budget = release(budget)
        end
        if continues then
            strip, count, budget, turnSpots, kept.states = go(goalTriangle, goalX, goalY, budget, maxStates, nil, true)
            local cheaperRoute = strip and routeOf(strip, count, turnSpots)
            if cheaperRoute and cheaperRoute.cost < route.cost then
                route = cheaperRoute
            end
        end
        kept.busy = false
    end
    route.second = usedSecond
    return route, budget
end

function Search.path(area, startTile, startTileTriangle, startX, startY, goalTile, goalTileTriangle, goalX, goalY, budget)
    return Search.from(Search.keep(area, startTile, startTileTriangle, startX, startY), goalTile, goalTileTriangle, goalX, goalY, budget)
end

local _, addon = ...
if type(addon) == "table" then
    addon.Wayfind = Search
end
return Search
