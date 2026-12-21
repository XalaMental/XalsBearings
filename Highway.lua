local _, addon = ...
local Route, Search = addon.Course, addon.Wayfind

local YD = 60
local MOST_TIME_FACTOR = 1.25
local LEAST_WALK_LENGTH = 150 * YD
local LEAST_OFF_ROAD_SAVED = 60 * YD
local MOST_EXTRA_AVOIDED = 20 * YD
local OFF_ROAD_DETOUR_FACTOR = 1.2
local OFF_ROAD_WEIGHTS = {6, 4, 3, 2.5, 2, 1.75, 1.5, 1.25}
local MOST_ERROR_FACTOR, ESTIMATE_MARGIN, SIMILAR_COST_FACTOR = 1.15, 0.98, 1.05
local KEPT_OFF_ROAD_WEIGHT = OFF_ROAD_WEIGHTS[1]
local MAX_MEASURED_ENDS = 6
local MOST_START_COST, MOST_GOAL_COST = 2500 * YD, 1000 * YD
local EXACT_DISTANCE = 530 * YD
local ON_ROAD_DISTANCE = 8 * YD
local BESIDE_LINE_DISTANCE, NEAR_GOAL_LENGTH = 30 * YD, 60 * YD
local ON_ROAD_SAMPLE_LENGTH = 10 * YD
local GRID_CELL = 80 * YD
local SAME_PLACE_DISTANCE = YD
local NODE_FIELDS, LINK_FIELDS = 4, 3
local huge = math.huge

local Roads = {}
addon.Highway = Roads

local function distance(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

local function distanceToSegment(x, y, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local square = dx * dx + dy * dy
    local part = square > 0 and math.max(0, math.min(1, ((x - ax) * dx + (y - ay) * dy) / square)) or 0
    return distance(x, y, ax + part * dx, ay + part * dy)
end

local function spend(budget, work)
    budget = budget - work
    if budget <= 0 then
        budget = coroutine.yield()
    end
    return budget
end

local networksByMap = {}
local function networkOf(map, budget)
    local data = BearingsRoads and BearingsRoads[map]
    if not data or networksByMap[map] then
        return data and networksByMap[map], budget
    end
    local nodes, links, cells = {}, {}, {}
    for offset = 1, #data.nodes, NODE_FIELDS do
        local number = #nodes + 1
        nodes[number] = {x = data.nodes[offset], y = data.nodes[offset + 1], key = data.nodes[offset + 2],
                triangle = data.nodes[offset + 3], ends = data.ends[number], links = {}}
        budget = spend(budget, 0.125)
    end
    for offset = 1, #data.links, LINK_FIELDS do
        local number = #links + 1
        local from, to = nodes[data.links[offset]], nodes[data.links[offset + 1]]
        local link = {from = from, to = to, isGap = data.links[offset + 2] == 1, x = {from.x}, y = {from.y}, length = 0}
        local between = data.lines[number] or {}
        for k = 1, #between, 2 do
            link.x[#link.x + 1], link.y[#link.y + 1] = between[k], between[k + 1]
        end
        link.x[#link.x + 1], link.y[#link.y + 1] = to.x, to.y
        for k = 2, #link.x do
            link.length = link.length + distance(link.x[k - 1], link.y[k - 1], link.x[k], link.y[k])
        end
        links[number] = link
        from.links[#from.links + 1], to.links[#to.links + 1] = link, link
        if not link.isGap then
            local cell = math.floor((from.x + to.x) / 2 / GRID_CELL) .. " " .. math.floor((from.y + to.y) / 2 / GRID_CELL)
            cells[cell] = cells[cell] or {}
            table.insert(cells[cell], link)
        end
        budget = spend(budget, 0.5)
    end
    networksByMap[map] = {nodes = nodes, links = links, cells = cells}
    return networksByMap[map], budget
end

function Roads.forget()
    networksByMap = {}
end

local function isOnRoad(network, x, y)
    local cellX, cellY = math.floor(x / GRID_CELL), math.floor(y / GRID_CELL)
    for nearX = cellX - 1, cellX + 1 do
        for nearY = cellY - 1, cellY + 1 do
            for _, link in ipairs(network.cells[nearX .. " " .. nearY] or {}) do
                for k = 2, #link.x do
                    if distanceToSegment(x, y, link.x[k - 1], link.y[k - 1], link.x[k], link.y[k]) <= ON_ROAD_DISTANCE then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function lengthOffRoad(network, way, budget)
    local offRoad = 0
    for i = 2, way.n do
        local ax, ay, bx, by = way.x[i - 1], way.y[i - 1], way.x[i], way.y[i]
        local length = distance(ax, ay, bx, by)
        local samples = math.ceil(length / ON_ROAD_SAMPLE_LENGTH)
        for k = 1, samples do
            local part = (k - 0.5) / samples
            if not isOnRoad(network, ax + part * (bx - ax), ay + part * (by - ay)) then
                offRoad = offRoad + length / samples
            end
            budget = spend(budget, 0.5)
        end
    end
    return offRoad, budget
end

local function pushEntry(heap, cost, node)
    local at = #heap + 1
    while at > 1 do
        local above = (at - at % 2) / 2
        if heap[above].cost <= cost then
            break
        end
        heap[at], at = heap[above], above
    end
    heap[at] = {cost = cost, node = node}
end

local function pullEntry(heap)
    local top, last = heap[1], table.remove(heap)
    local count, at = #heap, 1
    if count == 0 then
        return top
    end
    while 2 * at <= count do
        local below = 2 * at
        if below < count and heap[below + 1].cost < heap[below].cost then
            below = below + 1
        end
        if heap[below].cost >= last.cost then
            break
        end
        heap[at], at = heap[below], below
    end
    heap[at] = last
    return top
end

local function offRoadCost(roadEnd, node, measuredOnly)
    return roadEnd.costs[node] or (measuredOnly and huge or roadEnd.errorFactor * (roadEnd.estimates[node] or huge))
end

local function roadChain(nodesInReach, start, goal, mostCost, weight, measuredOnly, budget)
    local best, length, offRoad, linkTo, done, heap = {}, {}, {}, {}, {}, {}
    for node in pairs(nodesInReach) do
        local cost = offRoadCost(start, node, measuredOnly)
        if cost < mostCost then
            best[node], length[node], offRoad[node] = weight * cost, cost, cost
            pushEntry(heap, best[node], node)
        end
        budget = spend(budget, 0.0625)
    end
    local leastCost, last = huge, nil
    while heap[1] and heap[1].cost < leastCost do
        local node = pullEntry(heap).node
        if not done[node] then
            done[node] = true
            local costFromRoad = offRoadCost(goal, node, measuredOnly)
            local cost = best[node] + weight * costFromRoad
            if linkTo[node] and cost < leastCost and length[node] + costFromRoad <= mostCost then
                leastCost, last = cost, node
            end
            for _, link in ipairs(node.links) do
                local other = link.from == node and link.to or link.from
                local otherCost = best[node] + link.length * (link.isGap and weight or 1)
                if nodesInReach[other] and length[node] + link.length < mostCost and otherCost < (best[other] or huge) then
                    best[other], linkTo[other] = otherCost, link
                    length[other], offRoad[other] = length[node] + link.length, offRoad[node] + (link.isGap and link.length or 0)
                    pushEntry(heap, otherCost, other)
                end
            end
        end
        budget = spend(budget, 1)
    end
    if not last then
        return nil, budget
    end
    local costFromRoad = offRoadCost(goal, last, measuredOnly)
    local chain = {nodes = {last}, links = {}, length = length[last] + costFromRoad, offRoad = offRoad[last] + costFromRoad}
    while linkTo[chain.nodes[1]] do
        local link, node = linkTo[chain.nodes[1]], chain.nodes[1]
        table.insert(chain.links, 1, link)
        table.insert(chain.nodes, 1, link.from == node and link.to or link.from)
    end
    return chain, budget
end

local function weightedCost(chain)
    return chain.length + (KEPT_OFF_ROAD_WEIGHT - 1) * chain.offRoad
end

local function bestChain(nodesInReach, start, goal, mostCost, measuredOnly, budget)
    local best
    for _, weight in ipairs(OFF_ROAD_WEIGHTS) do
        local chain
        chain, budget = roadChain(nodesInReach, start, goal, mostCost, weight, measuredOnly, budget)
        if chain and not (best and weightedCost(best) <= weightedCost(chain)) then
            best = chain
        end
    end
    return best, budget
end

local LIST_FIELDS = {jumps = {"jumpX", "jumpY"}, talls = {"tallX", "tallY"}, lifts = {"liftX", "liftY"},
        falls = {"fallX", "fallY", "landX", "landY", "fallLine"}}

local function newWay()
    local way = {found = true, n = 0, x = {}, y = {}, triangles = {}, triangleKeys = {}, near = 0, length = 0, cost = 0, liftSteps = {},
            drawnLength = 0, insides = 0, insideFrom = {}, insideTo = {}}
    for count, names in pairs(LIST_FIELDS) do
        way[count] = 0
        for _, name in ipairs(names) do
            way[name] = {}
        end
    end
    return way
end

local function addPoint(way, x, y, triangle, key)
    local count = way.n
    if count > 0 and way.x[count] == x and way.y[count] == y then
        return
    end
    if count > 0 then
        way.drawnLength = way.drawnLength + distance(way.x[count], way.y[count], x, y)
    end
    way.n = count + 1
    way.x[way.n], way.y[way.n], way.triangles[way.n], way.triangleKeys[way.n] = x, y, triangle or false, key or false
end

local function addWay(way, piece, isCoarse)
    local isExactSoFar = not isCoarse and way.near == way.n
    addPoint(way, piece.x[1], piece.y[1], piece.triangles[1], piece.triangleKeys[1])
    for k = 1, piece.insides do
        Search.addInside(way, way.drawnLength + piece.insideFrom[k], way.drawnLength + piece.insideTo[k])
    end
    for i = 1, piece.n do
        addPoint(way, piece.x[i], piece.y[i], piece.triangles[i], piece.triangleKeys[i])
        if isExactSoFar and i == piece.near then
            way.near = way.n
        end
    end
    for count, names in pairs(LIST_FIELDS) do
        for k = 1, piece[count] do
            for _, name in ipairs(names) do
                way[name][way[count] + k] = piece[name][k]
            end
        end
        way[count] = way[count] + piece[count]
    end
    for _, step in ipairs(piece.liftSteps) do
        way.liftSteps[#way.liftSteps + 1] = step
    end
    way.length, way.cost = way.length + piece.length, way.cost + piece.cost
end

local function addLink(way, link, from)
    local isExactSoFar = way.near == way.n
    local first, last, step = 1, #link.x, 1
    if link.from ~= from then
        first, last, step = last, first, -1
    end
    for k = first, last, step do
        local node = k == 1 and link.from or k == #link.x and link.to or nil
        addPoint(way, link.x[k], link.y[k], node and node.triangle, node and node.key)
    end
    way.length, way.cost = way.length + link.length, way.cost + link.length
    if isExactSoFar then
        way.near = way.n
    end
end

local function remountCost(piece)
    return piece.cost > piece.length + YD and Search.PACE > 1 and Search.MOUNT or 0
end

local function joinedWay(chain, first, toRoad, fromRoad, endsCoarse)
    local way = newWay()
    addWay(way, toRoad)
    way.cost = way.cost + remountCost(toRoad)
    way.chain, way.firstNode, way.nodeAt, way.costAt = chain, first, {way.n}, {way.cost}
    for k = first, #chain.links do
        addLink(way, chain.links[k], chain.nodes[k])
        way.nodeAt[#way.nodeAt + 1], way.costAt[#way.costAt + 1] = way.n, way.cost
    end
    addWay(way, fromRoad, endsCoarse)
    way.cost = way.cost + remountCost(fromRoad)
    way.onRoads = true
    return way
end
local function wayAlong(chain, first, from, to, planBetween, budget)
    local entry, exit = chain.nodes[first], chain.nodes[#chain.nodes]
    local toRoad, fromRoad
    toRoad, budget = planBetween(from, entry, budget)
    if not (toRoad.found and toRoad.cost) then
        return nil, budget
    end
    fromRoad, budget = planBetween(exit, to, budget)
    if not (fromRoad.found and fromRoad.cost) then
        return nil, budget
    end
    return joinedWay(chain, first, toRoad, fromRoad), budget, toRoad, fromRoad
end
local function exactWay(chain, first, from, to, toRoad, fromRoad, planBetween, budget)
    local entry, exit = chain.nodes[first], chain.nodes[#chain.nodes]
    toRoad, budget = planBetween(from, entry, budget, toRoad)
    local endsCoarse = distance(from.x, from.y, exit.x, exit.y) > EXACT_DISTANCE
    if not endsCoarse then
        fromRoad, budget = planBetween(exit, to, budget, fromRoad)
    end
    if not (toRoad.found and toRoad.cost and fromRoad.found and fromRoad.cost) then
        return nil, budget
    end
    return joinedWay(chain, first, toRoad, fromRoad, endsCoarse), budget
end
local function isSameGoal(choice, to)
    return choice.to.key == to.key and distance(choice.to.x, choice.to.y, to.x, to.y) <= SAME_PLACE_DISTANCE
end

function Roads.cost_walked(line, here)
    local alongBefore, costBefore = 0, 0
    for k = 1, #line.nodeAt + 1 do
        local along, cost = line.along[line.nodeAt[k] or line.n], line.costAt[k] or line.cost
        if here < along then
            return costBefore + (cost - costBefore) * (here - alongBefore) / (along - alongBefore)
        end
        alongBefore, costBefore = along, cost
    end
    return line.cost
end

local function nodesPassed(chain, trip)
    local line = trip and trip.line
    if not (line and line.chain == chain) then
        return 0
    end
    local passed = line.firstNode - 1
    for k, at in ipairs(line.nodeAt) do
        if at <= trip.at then
            passed = line.firstNode + k - 1
        end
    end
    return passed
end

local function nodeToJoin(chain, passed, from, to, fastestLength, budget)
    local offRoadRate = KEPT_OFF_ROAD_WEIGHT * OFF_ROAD_DETOUR_FACTOR
    local exit = chain.nodes[#chain.nodes]
    local wayFromExit = offRoadRate * distance(exit.x, exit.y, to.x, to.y)
    local first, leastCost, wayOnRoads = nil, KEPT_OFF_ROAD_WEIGHT * fastestLength, 0
    for k = #chain.links, passed + 1, -1 do
        local node, link = chain.nodes[k], chain.links[k]
        wayOnRoads = wayOnRoads + link.length * (link.isGap and KEPT_OFF_ROAD_WEIGHT or 1)
        local cost = offRoadRate * distance(from.x, from.y, node.x, node.y) + wayOnRoads + wayFromExit
        if cost < leastCost then
            first, leastCost = k, cost
        end
        budget = spend(budget, 0.125)
    end
    return first, budget
end

local function keptWay(chain, trip, from, to, fastestLength, mostCost, planBetween, budget)
    local passed, first = nodesPassed(chain, trip), nil
    if passed >= #chain.nodes then
        return nil, budget
    elseif trip and trip.line.chain == chain and trip.strayed <= BESIDE_LINE_DISTANCE and fastestLength > NEAR_GOAL_LENGTH then
        first = passed + 1
    else
        first, budget = nodeToJoin(chain, passed, from, to, fastestLength, budget)
    end
    if not first then
        return nil, budget
    end
    local way, toRoad, fromRoad
    way, budget, toRoad, fromRoad = wayAlong(chain, first, from, to, planBetween, budget)
    if way then
        way, budget = exactWay(chain, first, from, to, toRoad, fromRoad, planBetween, budget)
    end
    return way and way.cost <= mostCost and way, budget
end

function Roads.available()
    return BearingsRoads ~= nil
end

function Roads.way(map, from, to, fastest, choice, trip, planner, budget)
    local planBetween, costsTo = planner.between, planner.costs_to
    local network
    network, budget = networkOf(map, budget)
    if choice and not isSameGoal(choice, to) then
        choice = nil
    end
    local function keepFastest()
        return fastest, {to = to}, budget
    end
    if not (network and fastest.found) then
        return fastest, choice, budget
    end
    local mostCost = MOST_TIME_FACTOR * (not Search.avoiding() and fastest.cost or fastest.length)
    local function avoidsAsMuch(way)
        local avoided, avoidedByFastest
        avoided, budget = planner.avoided_length(way, budget)
        avoidedByFastest, budget = planner.avoided_length(fastest, budget)
        return avoided <= avoidedByFastest + MOST_EXTRA_AVOIDED
    end
    local fastestOffRoad
    local function savesOffRoad(way)
        local offRoad
        offRoad, budget = lengthOffRoad(network, way, budget)
        return offRoad <= fastestOffRoad - LEAST_OFF_ROAD_SAVED
    end
    if choice then
        local way
        local tripCost = trip and trip.costLeft or mostCost
        if trip and trip.strayed > BESIDE_LINE_DISTANCE then
            tripCost = tripCost - 2 * trip.strayed
        end
        if choice.chain then
            way, budget = keptWay(choice.chain, trip, from, to, fastest.length, tripCost, planBetween, budget)
            way = way and avoidsAsMuch(way) and way
            if way then
                way.mostCost, way.strayed = trip and trip.costLeft or mostCost, trip and trip.strayed or 0
            end
        end
        return way or fastest, way and choice or {to = to}, budget
    end
    if fastest.length < LEAST_WALK_LENGTH then
        return keepFastest()
    end
    local nodesInReach = {}
    for _, node in ipairs(network.nodes) do
        if distance(from.x, from.y, node.x, node.y) + distance(node.x, node.y, to.x, to.y) <= mostCost then
            nodesInReach[node] = true
        end
        budget = spend(budget, 0.0625)
    end
    if not next(nodesInReach) then
        return keepFastest()
    end
    fastestOffRoad, budget = lengthOffRoad(network, fastest, budget)
    if fastestOffRoad <= LEAST_OFF_ROAD_SAVED then
        return keepFastest()
    end
    local start, goal, measuredEnds = {ways = {}, costs = {}, errorFactor = 1}, {ways = {}, costs = {}, errorFactor = 1}, 0
    start.estimates, budget = costsTo(from, false, nodesInReach, math.min(mostCost, MOST_START_COST), budget)
    goal.estimates, budget = costsTo(to, true, nodesInReach, math.min(mostCost, MOST_GOAL_COST), budget)
    local function measure(roadEnd, node)
        local way
        if roadEnd == start then
            way, budget = planBetween(from, node, budget)
        else
            way, budget = planBetween(node, to, budget)
        end
        local isWay = way.found and way.cost
        measuredEnds = measuredEnds + 1
        roadEnd.ways[node], roadEnd.costs[node] = isWay and way or false, isWay and way.cost + remountCost(way) or huge
        if isWay then
            roadEnd.errorFactor = math.max(roadEnd.errorFactor, math.min(roadEnd.costs[node] / roadEnd.estimates[node], MOST_ERROR_FACTOR))
        end
    end
    while true do
        local chain
        chain, budget = bestChain(nodesInReach, start, goal, mostCost, true, budget)
        if measuredEnds < MAX_MEASURED_ENDS then
            local estimated
            estimated, budget = bestChain(nodesInReach, start, goal, ESTIMATE_MARGIN * mostCost, false, budget)
            if estimated and not (chain and weightedCost(chain) <= SIMILAR_COST_FACTOR * weightedCost(estimated)) then
                chain = estimated
            end
        end
        if not chain or chain.offRoad > fastestOffRoad - LEAST_OFF_ROAD_SAVED then
            return keepFastest()
        end
        local entry, exit = chain.nodes[1], chain.nodes[#chain.nodes]
        local toRoad, fromRoad = start.ways[entry], goal.ways[exit]
        if toRoad and fromRoad then
            local way = joinedWay(chain, 1, toRoad, fromRoad)
            if not (savesOffRoad(way) and avoidsAsMuch(way)) then
                return keepFastest()
            end
            way, budget = exactWay(chain, 1, from, to, toRoad, fromRoad, planBetween, budget)
            if way and way.cost <= mostCost and savesOffRoad(way) and avoidsAsMuch(way) then
                way.mostCost = mostCost
                return way, {to = to, chain = chain}, budget
            end
            return keepFastest()
        end
        if toRoad == nil then
            measure(start, entry)
        end
        if fromRoad == nil then
            measure(goal, exit)
        end
    end
end
