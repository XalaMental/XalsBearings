local sqrt, huge = math.sqrt, math.huge
local yield = coroutine.yield
local byte = string.byte

local _, addon = ...
local PackReader, GateReader, Search, FarReader = addon.Unpack, addon.Doorway, addon.Wayfind, addon.Distant

local SIZE = 32000
local COORDINATE_SPAN, COORDINATE_LIMIT = 67108864, 33554432
local SLOPE_LINK_MARK = 281474976710656
local UNZIP_FAILED_MESSAGE = "a text of the data does not unpack with the zlib of the client"
local MAX_WALK_TRIANGLES = 300
local MAX_JOIN_TRIANGLES = 32
local ROUND_WALK_WORK = 40
local ON_FLOOR_DISTANCE = 6
local GOAL_FLOOR_SLACK = 60
local STAY_ON_FLOOR_DISTANCE = 60
local MAX_FOLLOW_STEP_DISTANCE = 5 * 60
local MAX_HELD_LOOKS = 15
local DROP_LEAVE_DISTANCE = 10 * 60
local LIFT_RIDE_CALLS = 10
local FIRST_KIND_WORTH = 1e9
local PART_WORTH_STEP = 2097152
local PORTAL_FLOOR_WORTH = 1048576
local TRAIL_POINTS = 1000
local TRAIL_POINT_SPACING = 60
local TRAIL_RESTART_DISTANCE = 20 * 60
local MAX_TRAIL_TILES = 4
local MAX_TRAIL_MISSES = 5
local MIN_EXTRA_TRAIL_POINTS = 5
local MAX_GOAL_FLOORS = 3
local SPAWN_CELL, SPAWN_CELLS_ACROSS, SPAWN_ROW_LENGTH = 4 * 60, 134, 6
local DIGITS, FIRST_DIGIT = 57, 35
local GOAL_FLOOR_RANGE = 5 * 60
local KNOWN_PLACE_RANGE = 5 * 60
local AT_KNOWN_PLACE_RANGE = 60
local NODES_PER_TILE = 1048576
local ON_FOOT = 524288
local START_NODE, GOAL_NODE = 1, 2
local TILES_PER_MAP = 4096
local MAX_KEPT_MESHES = 6
local MAX_COST_GOAL_LENGTHS = 12
local MAX_RECENT_MESHES = 8
local MAX_WARM_BYTES = 500000
local WARM_TILES = {0, 0, 1, 0, 0, 1, 1, 1, -1, 0, 0, -1, -1, 1, 1, -1}
local MAX_KEPT_GATE_TILES = 64
local FAR_READ_COST = 100
local NODES_PER_FAR_READ_COST = 2400
local GROUP_LIMIT = 131072
local MAX_KEPT_STATES = 100000
local FIRST_PART_CORRIDOR_WIDTH = 60 * 60
local MAX_GOAL_TILE_STATES = 500000
local FULL_PLAN_LENGTH_AHEAD = 60 * 60
local MAX_EARLY_AREA_STATES = 30000
local FULL_PLAN_DISTANCE_FROM_LINE = 50 * 60
local DIVE_MARK_GAP = 20 * 60
local ROOT_LEAD_LENGTH = 200 * 60
local RECORDS_PER_PART = 128
local UNITS_PER_END_COST = 60
local CHUNK_SIZE = SIZE / 16
local AVOIDED_SAMPLE_LENGTH, AREAS_WORK = 10 * 60, 4

local Route = {AHEAD = FULL_PLAN_LENGTH_AHEAD, pauses = false}

local function pauseInJob()
    if Route.pauses then
        yield()
    end
end

local function pauseAfterPart(record)
    if record % RECORDS_PER_PART == 0 and Route.pauses then
        yield()
    end
end

function Route.shared()
    return setmetatable({}, {__mode = "v"})
end

local function readerResult(ok, ...)
    if ok then
        return ...
    end
    local report = Route.refused_data
    if report then
        report((...))
    end
    error((...), 0)
end

local function unzipped(text)
    local zlib = C_EncodingUtil and C_EncodingUtil.DecompressString
    local method = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Zlib
    local ok, bytes = false, nil
    if zlib and method then
        ok, bytes = pcall(zlib, text, method)
    end
    if not ok or type(bytes) ~= "string" then
        return readerResult(false, UNZIP_FAILED_MESSAGE)
    end
    return bytes
end

function Route.new(source, coarse, noKeptSearch)
    return {source = source, coarse = coarse, noKeptSearch = noKeptSearch, tiles = {}, read = 0, clock = 0, meshes = 0,
            trail = {n = 0, x = {}, y = {}}, heightRuns = {}}
end

function Route.height(self, key, triangle)
    local blob = self.source.heights and self.source.heights(key)
    if not blob then
        return nil
    end
    local runs = self.heightRuns[key]
    if not runs then
        local ok
        ok, blob = pcall(unzipped, blob)
        if not ok then
            self.heightRuns[key] = {n = 0}
            return nil
        end
        local a, b, c = byte(blob, 1, 3)
        local count = (a * 256 + b) * 256 + c
        runs = {n = count, first = {}, count = {}, at = {}, blob = blob}
        local at = 4 + 5 * count
        for i = 1, count do
            local p = 5 * i - 1
            local f1, f2, f3, c1, c2 = byte(blob, p, p + 4)
            runs.first[i], runs.count[i], runs.at[i] = (f1 * 256 + f2) * 256 + f3, c1 * 256 + c2, at
            at = at + 3 * (c1 * 256 + c2)
        end
        self.heightRuns[key] = runs
    end
    local low, high = 1, runs.n
    while low <= high do
        local middle = low + high
        middle = (middle - middle % 2) / 2
        local first = runs.first[middle]
        if triangle < first then
            high = middle - 1
        elseif triangle >= first + runs.count[middle] then
            low = middle + 1
        else
            local p = runs.at[middle] + 3 * (triangle - first)
            local l1, l2, span = byte(runs.blob, p, p + 2)
            local bottom = (l1 * 256 + l2 - 32768) / 2
            return bottom, bottom + span / 2
        end
    end
    return nil
end

function Route.cleared(self)
    self.near, self.kept, self.costGoals, self.keptStart, self.keptEarly = nil, nil, nil, nil, nil
end

function Route.place_lengths(self, lengths)
    local kept = {costGoals = self.costGoals, keptStart = self.keptStart, keptEarly = self.keptEarly}
    if lengths then
        self.costGoals, self.keptStart, self.keptEarly = lengths.costGoals, lengths.keptStart, lengths.keptEarly
    end
    return kept
end

local function isPlanFor(plan, place)
    return plan and plan.key == place.key and plan.triangle == place.triangle and plan.x == place.x and plan.y == place.y
end

function Route.goal_search(self)
    return {near = self.near, kept = self.kept}
end

function Route.take_goal_search(self, goalSearch)
    self.near, self.kept = goalSearch.near, goalSearch.kept
end

function Route.rated(self, again)
    self.near, self.kept, self.stand, self.costGoals, self.keptStart, self.keptEarly = nil, nil, nil, nil, nil, nil
    if again then
        self.tiles, self.read, self.meshes, self.down = {}, 0, 0, nil
    end
    for _, tile in pairs(self.tiles) do
        if tile then
            tile.area = nil
        end
    end
end

local readHighDrops, skipWaterDrops = false, false
function Route.drops(high, dry)
    readHighDrops, skipWaterDrops = high and true or false, dry and true or false
end

local function disableWaterDrops(gateData)
    for drop in pairs(gateData.dw) do
        gateData.et[drop], gateData.ex[drop], gateData.ey[drop] = gateData.dt[drop], gateData.dx[drop], gateData.dy[drop]
    end
end

local function fall_cost(cost, kind)
    if kind % 2 == 1 then
        return cost * Search.PACE
    elseif kind == 2 then
        return cost - Search.LEAP + Search.JUMP
    end
    return cost
end

function Route.key(x, y)
    return (31 - (y - y % SIZE) / SIZE) * 64 + 31 - (x - x % SIZE) / SIZE
end

function Route.corner(key)
    local by = key % 64
    return (31 - by) * SIZE, (31 - (key - by) / 64) * SIZE
end

local function tileAcross(key, side)
    local by = key % 64
    local bx = (key - by) / 64
    if side == 0 then
        by = by + 1
    elseif side == 1 then
        by = by - 1
    elseif side == 2 then
        bx = bx + 1
    else
        bx = bx - 1
    end
    if bx < 0 or bx > 63 or by < 0 or by > 63 then
        return nil
    end
    return bx * 64 + by
end

local function rowName(side, group, otherGroup, from)
    return ((side * GROUP_LIMIT + group) * GROUP_LIMIT + otherGroup) * 32768 + from
end

local function readGates(bytes, farOnly)
    local readStep = GateReader.start(unzipped(bytes), readHighDrops, farOnly)
    pauseInJob()
    local gateData = readerResult(pcall(readStep))
    while not gateData do
        pauseInJob()
        gateData = readerResult(pcall(readStep))
    end
    pauseInJob()
    return gateData
end

local function needsRead(tile, farOnly)
    return tile == nil or (tile and tile.far and not farOnly)
end

local function tileAt(self, key, farOnly)
    local tiles = self.tiles
    local tile = tiles[key]
    if needsRead(tile, farOnly) then
        local bytes = self.source.gates(key)
        tile = false
        if bytes then
            local g = readGates(bytes, farOnly)
            if farOnly then
                self.spent = (self.spent or 0) + math.max(1, (g.rows + g.points) / NODES_PER_FAR_READ_COST)
            end
            if skipWaterDrops and g.dw and next(g.dw) then
                disableWaterDrops(g)
            end
            tile = {key = key, gates = g, rows = g.rows, far = g.far}
            tile.cx, tile.cy = Route.corner(key)
            local nodeCount = g.rows + g.points
            local firstNeighbor, neighbors, footLengths, edgeHeats = {}, {}, {}, {}
            for i = 1, nodeCount + 1 do
                firstNeighbor[i] = 0
            end
            for e = 1, g.edges do
                firstNeighbor[g.a[e] + 1], firstNeighbor[g.b[e] + 1] = firstNeighbor[g.a[e] + 1] + 1, firstNeighbor[g.b[e] + 1] + 1
                pauseAfterPart(e)
            end
            firstNeighbor[1] = 1
            for i = 2, nodeCount + 1 do
                firstNeighbor[i] = firstNeighbor[i] + firstNeighbor[i - 1]
            end
            local filled = {}
            for e = 1, g.edges do
                local a, b = g.a[e], g.b[e]
                footLengths[firstNeighbor[a] + (filled[a] or 0)], footLengths[firstNeighbor[b] + (filled[b] or 0)] = g.ef[e], g.ef[e]
                local heat = g.eh and g.eh[e] and Search.LAVA or 1
                edgeHeats[firstNeighbor[a] + (filled[a] or 0)], edgeHeats[firstNeighbor[b] + (filled[b] or 0)] = heat, heat
                neighbors[firstNeighbor[a] + (filled[a] or 0)], filled[a] = b, (filled[a] or 0) + 1
                neighbors[firstNeighbor[b] + (filled[b] or 0)], filled[b] = a, (filled[b] or 0) + 1
                pauseAfterPart(e)
            end
            tile.first, tile.at, tile.foot, tile.heat = firstNeighbor, neighbors, footLengths, edgeHeats
            local jumpNeighbors = {}
            for j = 1, g.jumps do
                local a, b = g.ja[j], g.jb[j]
                jumpNeighbors[a], jumpNeighbors[b] = jumpNeighbors[a] or {}, jumpNeighbors[b] or {}
                jumpNeighbors[a][#jumpNeighbors[a] + 1], jumpNeighbors[b][#jumpNeighbors[b] + 1] = b, a
                pauseAfterPart(j)
            end
            tile.over = jumpNeighbors
            local swimNeighbors, swimHeats = {}, {}
            for e = 1, g.swims do
                local a, b = g.sa[e], g.sb[e]
                local heat = g.sh and g.sh[e] and Search.LAVA or 1
                swimNeighbors[a], swimNeighbors[b] = swimNeighbors[a] or {}, swimNeighbors[b] or {}
                swimHeats[a], swimHeats[b] = swimHeats[a] or {}, swimHeats[b] or {}
                swimNeighbors[a][#swimNeighbors[a] + 1], swimNeighbors[b][#swimNeighbors[b] + 1] = b, a
                swimHeats[a][#swimHeats[a] + 1], swimHeats[b][#swimHeats[b] + 1] = heat, heat
                pauseAfterPart(e)
            end
            tile.wet, tile.wetHeat = swimNeighbors, swimHeats
            local dropsFrom, leapEnds, tallEnds, liftOrDiveEnds = {}, {}, {}, {}
            for d = 1, g.falls do
                if not (skipWaterDrops and g.fw and g.fw[d]) then
                    local dropList = dropsFrom[g.fa[d]] or {}
                    dropsFrom[g.fa[d]] = dropList
                    local jump = g.fj and g.fj[d]
                    dropList[#dropList + 1], dropList[#dropList + 2], dropList[#dropList + 3] = g.fb[d], g.fc[d],
                            g.fl and g.fl[d] and 1 or jump and 2 or g.fd and g.fd[d] and 3 or g.fs[d] and 4
                                    or g.fr[d] and 5 or 0
                    if jump then
                        leapEnds[g.fa[d]] = leapEnds[g.fa[d]] or {}
                        leapEnds[g.fa[d]][g.fb[d]] = true
                    end
                    if g.fz and g.fz[d] then
                        tallEnds[g.fa[d]] = tallEnds[g.fa[d]] or {}
                        tallEnds[g.fa[d]][g.fb[d]] = true
                    end
                    if g.fl and g.fl[d] or g.fd and g.fd[d] then
                        liftOrDiveEnds[g.fa[d]] = liftOrDiveEnds[g.fa[d]] or {}
                        liftOrDiveEnds[g.fa[d]][g.fb[d]] = g.fd and g.fd[d] and "dive" or "lift"
                    end
                end
                pauseAfterPart(d)
            end
            tile.fall, tile.leap, tile.tall, tile.liftOrDive = dropsFrom, leapEnds, tallEnds, liftOrDiveEnds
            local rowByName = {}
            for i = 1, g.rows do
                if g.group[i] >= GROUP_LIMIT or g.other[i] >= GROUP_LIMIT then
                    error("a tile has more groups than the route can number", 0)
                end
                rowByName[rowName(g.side[i], g.group[i], g.other[i], g.from[i])] = i
                pauseAfterPart(i)
            end
            tile.row = rowByName
        end
        if not needsRead(tiles[key], farOnly) then
            return tiles[key]
        end
        tiles[key] = tile
        self.read = self.read + (tile and 1 or 0)
    end
    return tile
end

local function nodePoint(tile, node)
    local gateData = tile.gates
    if node > tile.rows then
        return tile.cx + gateData.x[node - tile.rows], tile.cy + gateData.y[node - tile.rows]
    end
    local side = gateData.side[node]
    local lineCoordinate, middle = side % 2 == 1 and SIZE or 0, (gateData.from[node] + gateData.to[node]) / 2
    if side < 2 then
        return tile.cx + lineCoordinate, tile.cy + middle
    end
    return tile.cx + middle, tile.cy + lineCoordinate
end

local function twinRow(self, tile, row)
    local gateData = tile.gates
    local side = gateData.side[row]
    local otherKey = tileAcross(tile.key, side)
    local otherTile = otherKey and tileAt(self, otherKey, true)
    if not otherTile then
        return nil
    end
    local otherRow = otherTile.row[rowName(side % 2 == 0 and side + 1 or side - 1, gateData.other[row], gateData.group[row],
            gateData.from[row])]
    if not otherRow or otherTile.gates.to[otherRow] ~= gateData.to[row] or otherTile.gates.jump[otherRow] ~= gateData.jump[row] then
        error("the gate data of two tiles do not agree", 0)
    end
    return otherTile, otherRow
end

local function chunkClassesOf(self, key)
    local areas = self.source.areas
    local classRuns = areas and areas.tiles[key]
    if not classRuns then
        return nil
    end
    local chunkClasses, chunkCount = {}, 0
    for offset = 1, #classRuns - 1, 2 do
        local repeats, classIndex = byte(classRuns, offset, offset + 1)
        for _ = 0, repeats do
            chunkCount = chunkCount + 1
            chunkClasses[chunkCount] = classIndex + 1
        end
    end
    if chunkCount ~= 256 then
        error("the areas of a tile do not have 256 chunks: the data is damaged", 0)
    end
    return chunkClasses, areas.classes
end

local function extraCostsOf(self, tile)
    if not Search.avoiding() and Search.PACE <= 1 then
        return false, false
    end
    if tile.rated ~= Search.RATED then
        local chunks, classes = chunkClassesOf(self, tile.key)
        local extraCosts, groundCosts = false, false
        if chunks then
            extraCosts, groundCosts = Search.chunks(chunks, classes)
        end
        tile.more, tile.ground, tile.rated = extraCosts, groundCosts, Search.RATED
    end
    return tile.more, tile.ground
end

local function isPlainTile(self, key)
    local plainTiles = self.plainTiles
    if not plainTiles or plainTiles.rated ~= Search.RATED then
        plainTiles = {rated = Search.RATED}
        self.plainTiles = plainTiles
    end
    local plain = plainTiles[key]
    if plain == nil then
        local chunks, classes = chunkClassesOf(self, key)
        plain = not (chunks and Search.chunks(chunks, classes))
        plainTiles[key] = plain
    end
    return plain
end

function Route.plain(self, xs, ys, key)
    if not (Search.avoiding() and self.source.areas) then
        return true
    end
    if key then
        return isPlainTile(self, key)
    end
    local minX, maxX, minY, maxY = huge, -huge, huge, -huge
    for i = 1, #xs do
        minX, maxX = math.min(minX, xs[i]), math.max(maxX, xs[i])
        minY, maxY = math.min(minY, ys[i]), math.max(maxY, ys[i])
    end
    for tileX = math.floor(minX / SIZE), math.floor(maxX / SIZE) do
        for tileY = math.floor(minY / SIZE), math.floor(maxY / SIZE) do
            if not isPlainTile(self, (31 - tileY) * 64 + 31 - tileX) then
                return false
            end
        end
    end
    return true
end

local recentMeshes = {}
local forgottenTables = setmetatable({}, {__mode = "k"})

local function useSharedMesh(shared, key, decodedMesh)
    local mesh = shared and shared[key] or decodedMesh
    if not (mesh and shared) then
        return mesh
    end
    shared[key] = mesh
    if forgottenTables[shared] then
        return mesh
    end
    for i = #recentMeshes, 1, -1 do
        if recentMeshes[i] == mesh then
            table.remove(recentMeshes, i)
            break
        end
    end
    recentMeshes[#recentMeshes + 1] = mesh
    if #recentMeshes > MAX_RECENT_MESHES then
        table.remove(recentMeshes, 1)
    end
    return mesh
end

function Route.unhold()
    for i = #recentMeshes, 1, -1 do
        recentMeshes[i] = nil
    end
end

function Route.forget(shared)
    if not shared then
        return
    end
    forgottenTables[shared] = true
    local meshesOfMap = {}
    for _, mesh in pairs(shared) do
        meshesOfMap[mesh] = true
    end
    for i = #recentMeshes, 1, -1 do
        if meshesOfMap[recentMeshes[i]] then
            table.remove(recentMeshes, i)
        end
    end
end

local function readMesh(self, tile, tilesToKeep, budget)
    self.clock = self.clock + 1
    tile.used = self.clock
    if tile.mesh == nil then
        local bytes = self.source.map(tile.key)
        if not bytes then
            tile.mesh = false
            return nil, budget
        end
        local mesh = useSharedMesh(self.source.shared, tile.key)
        if not mesh then
            local reading = self.reading
            local readStep = reading and reading.key == tile.key and reading.step
            if not readStep then
                readStep = readerResult(pcall(PackReader.start, bytes, self.source.marks and self.source.marks(tile.key)))
                self.reading = {key = tile.key, step = readStep}
            end
            local function readPart(partBudget)
                local ok, result = pcall(readStep, partBudget)
                if not ok then
                    self.reading = nil
                end
                return readerResult(ok, result)
            end
            mesh = readPart(budget)
            while not mesh do
                budget = yield()
                mesh = readPart(budget)
            end
            if mesh.refusedMarks and Route.refused_data then
                Route.refused_data(mesh.refusedMarks)
            end
            local _
            _, budget = Search.rims(mesh, budget)
            if budget < huge then
                budget = 1
            end
            mesh.chunks, mesh.classes = chunkClassesOf(self, tile.key)
            mesh = useSharedMesh(self.source.shared, tile.key, mesh)
        end
        if self.reading and self.reading.key == tile.key then
            self.reading = nil
        end
        if tile.mesh then
            return tile.mesh, budget
        end
        tile.mesh = mesh
        if self.tiles[tile.key] ~= tile then
            return mesh, budget
        end
        self.meshes = self.meshes + 1
        while self.meshes > MAX_KEPT_MESHES do
            local oldestTile
            for _, otherTile in pairs(self.tiles) do
                if otherTile and otherTile.mesh and not tilesToKeep[otherTile.key]
                        and (not oldestTile or otherTile.used < oldestTile.used) then
                    oldestTile = otherTile
                end
            end
            if not oldestTile then
                break
            end
            oldestTile.mesh, oldestTile.area, oldestTile.worth = nil, nil, nil
            self.meshes = self.meshes - 1
            if self.near and self.near.number[oldestTile.key] then
                self.near = nil
            end
            if self.keptEarly and self.keptEarly.area.number[oldestTile.key] then
                self.keptEarly = nil
            end
        end
    end
    return tile.mesh or nil, budget
end

local function areaOf(self, tile, tilesToKeep, budget)
    local mesh
    mesh, budget = readMesh(self, tile, tilesToKeep, budget)
    if not mesh then
        return nil, budget
    end
    if not tile.area then
        local area, ratesOfArea = Search.area(), Search.RATED
        Search.add(area, mesh, tile.cx, tile.cy)
        budget = Search.drops(area, 1, tile.gates, budget)
        if Search.RATED ~= ratesOfArea or tile.mesh ~= mesh then
            return area, budget
        end
        tile.area = tile.area or area
    end
    return tile.area, budget
end

local function distance(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end

local function distanceToTriangle(mesh, triangle, x, y)
    local edges, points = mesh.edge, mesh.point
    local edgeBase = 3 * triangle - 3
    local q1, q2, q3 = points[edges[edgeBase + 1] % COORDINATE_SPAN], points[edges[edgeBase + 2] % COORDINATE_SPAN],
            points[edges[edgeBase + 3] % COORDINATE_SPAN]
    local y1, y2, y3 = q1 % COORDINATE_SPAN, q2 % COORDINATE_SPAN, q3 % COORDINATE_SPAN
    local x1, x2, x3 = (q1 - y1) / COORDINATE_SPAN - COORDINATE_LIMIT, (q2 - y2) / COORDINATE_SPAN - COORDINATE_LIMIT,
            (q3 - y3) / COORDINATE_SPAN - COORDINATE_LIMIT
    y1, y2, y3 = y1 - COORDINATE_LIMIT, y2 - COORDINATE_LIMIT, y3 - COORDINATE_LIMIT
    if (x2 - x1) * (y - y1) - (y2 - y1) * (x - x1) >= 0 and (x3 - x2) * (y - y2) - (y3 - y2) * (x - x2) >= 0
        and (x1 - x3) * (y - y3) - (y1 - y3) * (x - x3) >= 0 then
        return 0, x, y
    end
    local leastDistance, nearestX, nearestY = huge, x, y
    for k = 1, 3 do
        local ax, ay, cx, cy = x1, y1, x2, y2
        if k == 2 then
            ax, ay, cx, cy = x2, y2, x3, y3
        elseif k == 3 then
            ax, ay, cx, cy = x3, y3, x1, y1
        end
        local ex, ey = cx - ax, cy - ay
        local fraction = ((x - ax) * ex + (y - ay) * ey) / (ex * ex + ey * ey)
        if fraction < 0 then
            fraction = 0
        elseif fraction > 1 then
            fraction = 1
        end
        local nx, ny = ax + fraction * ex, ay + fraction * ey
        local d = distance(x, y, nx, ny)
        if d < leastDistance then
            leastDistance, nearestX, nearestY = d, nx, ny
        end
    end
    return leastDistance, nearestX, nearestY
end

local function triangleCenter(mesh, triangle)
    local edges, points = mesh.edge, mesh.point
    local edgeBase = 3 * triangle - 3
    local q1, q2, q3 = points[edges[edgeBase + 1] % COORDINATE_SPAN], points[edges[edgeBase + 2] % COORDINATE_SPAN],
            points[edges[edgeBase + 3] % COORDINATE_SPAN]
    local y1, y2, y3 = q1 % COORDINATE_SPAN, q2 % COORDINATE_SPAN, q3 % COORDINATE_SPAN
    return ((q1 - y1) + (q2 - y2) + (q3 - y3)) / COORDINATE_SPAN / 3 - COORDINATE_LIMIT, (y1 + y2 + y3) / 3 - COORDINATE_LIMIT
end

local function pieceOf(mesh, triangle)
    local firstTriangle, low, high = mesh.first, 1, mesh.pieces
    while low < high do
        local middle = low + high + 1
        middle = (middle - middle % 2) / 2
        if firstTriangle[middle] <= triangle then
            low = middle
        else
            high = middle - 1
        end
    end
    return low
end

local function linkOfEdge(edgeValue)
    if edgeValue >= SLOPE_LINK_MARK then
        edgeValue = edgeValue - SLOPE_LINK_MARK
    end
    return (edgeValue - edgeValue % COORDINATE_SPAN) / COORDINATE_SPAN
end

local function triangleOfLink(link)
    local edgeNumber = (link - link % 2) / 2
    return (edgeNumber + 2 - (edgeNumber + 2) % 3) / 3, link % 2 == 1
end

local function findTriangleRound(mesh, triangle, lx, ly, walkLimit, noSlopeLinks, stayDistance, groundOnly)
    local edges, extraLinks, slopeLinks = mesh.edge, mesh.more, mesh.steep
    local visited, queue, queueIndex = {[triangle] = true}, {triangle}, 1
    local nearTriangle, nearDistance, nearX, nearY = nil, ON_FLOOR_DISTANCE, 0, 0
    local stayTriangle, stayGap, stayX, stayY = nil, stayDistance or 0, 0, 0
    local slopeTriangle
    local pieceTurn = mesh.turn
    local function addLinked(link)
        local linked = triangleOfLink(link)
        if not visited[linked] then
            visited[linked] = true
            queue[#queue + 1] = linked
        end
    end
    while queueIndex <= #queue and queueIndex <= MAX_WALK_TRIANGLES do
        local current = queue[queueIndex]
        queueIndex = queueIndex + 1
        local gap, nx, ny = distanceToTriangle(mesh, current, lx, ly)
        if (groundOnly or gap <= ON_FLOOR_DISTANCE) and pieceTurn[pieceOf(mesh, current)] >= 0 then
            if gap == 0 and not groundOnly then
                slopeTriangle = slopeTriangle or current
            elseif not (groundOnly or slopeTriangle or nearTriangle) then
                nearTriangle, nearX, nearY = current, nx, ny
            end
        elseif gap == 0 then
            return current, lx, ly
        elseif gap <= nearDistance then
            nearTriangle, nearDistance, nearX, nearY = current, gap, nx, ny
        elseif gap < stayGap and pieceTurn[pieceOf(mesh, current)] < 0 then
            stayTriangle, stayGap, stayX, stayY = current, gap, nx, ny
        end
        local lastEdge = ((walkLimit and gap > walkLimit) or (slopeTriangle and gap > ON_FLOOR_DISTANCE)) and 0 or 3 * current
        for e = 3 * current - 2, lastEdge do
            local edgeValue = edges[e]
            if edgeValue >= SLOPE_LINK_MARK then
                if not noSlopeLinks then
                    addLinked(linkOfEdge(edgeValue))
                end
            elseif edgeValue >= COORDINATE_SPAN then
                addLinked(linkOfEdge(edgeValue))
                local linkList = extraLinks[e]
                for n = 1, linkList and #linkList or 0 do
                    addLinked(linkList[n])
                end
            end
            local slopeList = not noSlopeLinks and slopeLinks[e]
            if type(slopeList) == "table" then
                for n = 1, #slopeList do
                    addLinked(slopeList[n])
                end
            elseif slopeList then
                addLinked(slopeList)
            end
        end
    end
    if slopeTriangle and not (nearTriangle and nearDistance < ON_FLOOR_DISTANCE) then
        return slopeTriangle, lx, ly
    end
    if nearTriangle then
        return nearTriangle, nearX, nearY
    end
    return stayTriangle, stayX, stayY
end

local function findTriangleRoundNear(mesh, triangle, lx, ly, walkLimit, noSlopeLinks)
    walkLimit = walkLimit > MAX_FOLLOW_STEP_DISTANCE and walkLimit or MAX_FOLLOW_STEP_DISTANCE
    local foundTriangle, nx, ny = findTriangleRound(mesh, triangle, lx, ly, walkLimit, noSlopeLinks)
    return foundTriangle, nx, ny, walkLimit
end

local function highestKindBesideSlope(mesh, slopeTriangle, kindOfTriangle)
    local edges, extraLinks, slopeLinks, pieceTurn = mesh.edge, mesh.more, mesh.steep, mesh.turn
    local visited, queue, queueIndex, highestKind = {[slopeTriangle] = true}, {slopeTriangle}, 1, -1
    local function addLinked(link)
        local linked = triangleOfLink(link)
        if not visited[linked] then
            visited[linked] = true
            queue[#queue + 1] = linked
        end
    end
    while queueIndex <= #queue and queueIndex <= MAX_WALK_TRIANGLES do
        local current = queue[queueIndex]
        queueIndex = queueIndex + 1
        if pieceTurn[pieceOf(mesh, current)] < 0 then
            local kind = kindOfTriangle(current)
            highestKind = kind > highestKind and kind or highestKind
        else
            for e = 3 * current - 2, 3 * current do
                local edgeValue = edges[e]
                if edgeValue >= COORDINATE_SPAN then
                    addLinked(linkOfEdge(edgeValue))
                    local linkList = edgeValue < SLOPE_LINK_MARK and extraLinks[e]
                    for n = 1, linkList and #linkList or 0 do
                        addLinked(linkList[n])
                    end
                end
                local slopeList = slopeLinks[e]
                if type(slopeList) == "table" then
                    for n = 1, #slopeList do
                        addLinked(slopeList[n])
                    end
                elseif slopeList then
                    addLinked(slopeList)
                end
            end
        end
    end
    return highestKind
end

local function layerOf(mesh, triangle)
    return mesh.layer[pieceOf(mesh, triangle)]
end

function Route.follow(self, x, y, last, walkLimit, noSlopeLinks, stayDistance)
    local key = Route.key(x, y)
    local tile = self.tiles[key]
    local mesh = tile and tile.mesh
    if not mesh then
        return nil
    end
    local lx, ly = x - tile.cx, y - tile.cy
    local startTriangle = last.triangle
    if last.key ~= key then
        local lastTile = self.tiles[last.key]
        local side
        for s = 0, 3 do
            if tileAcross(last.key, s) == key then
                side = s
            end
        end
        if not (lastTile and lastTile.mesh and side) then
            return nil
        end
        local ax, ay, bx, by = last.x - lastTile.cx, last.y - lastTile.cy, x - lastTile.cx, y - lastTile.cy
        if side >= 2 then
            ax, ay, bx, by = ay, ax, by, bx
        end
        local lineCoordinate = side % 2 == 1 and SIZE or 0
        local crossing = by
        if (ax - lineCoordinate) * (bx - lineCoordinate) < 0 then
            crossing = ay + (by - ay) * (lineCoordinate - ax) / (bx - ax)
        end
        local gateReach = distance(last.x, last.y, x, y)
        gateReach = (gateReach < MAX_FOLLOW_STEP_DISTANCE and gateReach or MAX_FOLLOW_STEP_DISTANCE) + ON_FLOOR_DISTANCE
        local group, gateData = layerOf(lastTile.mesh, last.triangle), lastTile.gates
        local leastGap
        startTriangle = nil
        for i = 1, lastTile.rows do
            if gateData.side[i] == side and gateData.group[i] == group then
                local gatePlace = crossing < gateData.from[i] and gateData.from[i] or crossing > gateData.to[i] and gateData.to[i]
                        or crossing
                local gap = gatePlace < crossing and crossing - gatePlace or gatePlace - crossing
                if gap <= gateReach and (not leastGap or gap < leastGap) then
                    local triangle = Search.rimTriangle(mesh, side % 2 == 0 and side + 1 or side - 1, gateData.other[i], gatePlace)
                    if triangle then
                        startTriangle, leastGap = triangle, gap
                    end
                end
            end
        end
        if not startTriangle then
            return nil
        end
    end
    local triangle, nx, ny
    if walkLimit then
        triangle, nx, ny = findTriangleRound(mesh, startTriangle, lx, ly, walkLimit, noSlopeLinks)
    else
        local usedLimit
        triangle, nx, ny, usedLimit = findTriangleRoundNear(mesh, startTriangle, lx, ly, distance(last.x, last.y, x, y), noSlopeLinks)
        if not triangle and last.key == key and usedLimit == MAX_FOLLOW_STEP_DISTANCE then
            for side = 0, 3 do
                local lineCoordinate = side % 2 == 1 and SIZE or 0
                local lastOffset, pointOffset = last.x - tile.cx - lineCoordinate, lx - lineCoordinate
                if side >= 2 then
                    lastOffset, pointOffset = last.y - tile.cy - lineCoordinate, ly - lineCoordinate
                end
                if lastOffset >= -MAX_FOLLOW_STEP_DISTANCE and lastOffset <= MAX_FOLLOW_STEP_DISTANCE
                        and pointOffset >= -MAX_FOLLOW_STEP_DISTANCE and pointOffset <= MAX_FOLLOW_STEP_DISTANCE then
                    local behindLine = lineCoordinate == 0 and -1 or SIZE + 1
                    for attempt = 1, 2 do
                        local behindX, behindY = x, y
                        if attempt == 2 then
                            behindX, behindY = (last.x + x) / 2, (last.y + y) / 2
                        end
                        if side >= 2 then
                            behindY = tile.cy + behindLine
                        else
                            behindX = tile.cx + behindLine
                        end
                        local placeBehind = Route.follow(self, behindX, behindY, last, 2 * MAX_FOLLOW_STEP_DISTANCE, noSlopeLinks)
                        local placeBack = placeBehind and Route.follow(self, x, y, placeBehind, 2 * MAX_FOLLOW_STEP_DISTANCE, noSlopeLinks)
                        if placeBack then
                            return placeBack
                        end
                    end
                end
            end
        end
    end
    if not triangle and stayDistance then
        local stayWalkLimit = walkLimit or distance(last.x, last.y, x, y)
        stayWalkLimit = stayWalkLimit > MAX_FOLLOW_STEP_DISTANCE and stayWalkLimit or MAX_FOLLOW_STEP_DISTANCE
        triangle, nx, ny = findTriangleRound(mesh, startTriangle, lx, ly, stayWalkLimit, noSlopeLinks, stayDistance)
    end
    if not triangle then
        return nil
    end
    return {x = nx + tile.cx, y = ny + tile.cy, key = key, triangle = triangle, steep = mesh.turn[pieceOf(mesh, triangle)] >= 0 or nil}
end

function Route.seen(self, x, y)
    local trail = self.trail
    local pointCount = trail.n
    if pointCount > 0 then
        local d = distance(trail.x[pointCount], trail.y[pointCount], x, y)
        if d < TRAIL_POINT_SPACING then
            return
        elseif d > TRAIL_RESTART_DISTANCE then
            trail.x, trail.y, pointCount = {}, {}, 0
        elseif pointCount == 2 * TRAIL_POINTS then
            local keptX, keptY = {}, {}
            for k = 1, TRAIL_POINTS do
                keptX[k], keptY[k] = trail.x[TRAIL_POINTS + k], trail.y[TRAIL_POINTS + k]
            end
            trail.x, trail.y, pointCount = keptX, keptY, TRAIL_POINTS
        end
    end
    trail.n, trail.x[pointCount + 1], trail.y[pointCount + 1] = pointCount + 1, x, y
end

local function floorOfTrail(self, floors, x, y, budget)
    local newest
    for k = self.trail.n, 1, -1 do
        if distance(self.trail.x[k], self.trail.y[k], x, y) <= TRAIL_POINT_SPACING then
            newest = k
            break
        end
    end
    if #floors < 2 or not newest then
        return floors[1], budget
    end
    local trailX, trailY = {}, {}
    for k = 1, newest do
        trailX[k], trailY[k] = self.trail.x[k], self.trail.y[k]
    end
    local tilesToKeep, tileCount = {[floors[1].key] = true}, 1
    for k = newest, 1, -1 do
        local key = Route.key(trailX[k], trailY[k])
        if not tilesToKeep[key] then
            if tileCount == MAX_TRAIL_TILES then
                break
            end
            tilesToKeep[key], tileCount = true, tileCount + 1
            local tile = tileAt(self, key)
            if tile then
                local _
                _, budget = readMesh(self, tile, tilesToKeep, budget)
            end
        end
    end
    local walkPlaces, walkPoints, walkMisses, activeWalks = {}, {}, {}, #floors
    for i = 1, #floors do
        walkPlaces[i], walkPoints[i], walkMisses[i] = floors[i], 0, 0
    end
    local trailIndex = newest
    while trailIndex >= 1 and activeWalks >= 1 do
        if activeWalks == 1 then
            local mostOfOthers, pointsOfActive = 0, 0
            for i = 1, #floors do
                if walkPlaces[i] then
                    pointsOfActive = walkPoints[i]
                elseif walkPoints[i] > mostOfOthers then
                    mostOfOthers = walkPoints[i]
                end
            end
            if pointsOfActive >= mostOfOthers + MIN_EXTRA_TRAIL_POINTS then
                break
            end
        end
        for i = 1, #floors do
            if walkPlaces[i] then
                local nextPlace = Route.follow(self, trailX[trailIndex], trailY[trailIndex], walkPlaces[i],
                        distance(walkPlaces[i].x, walkPlaces[i].y, trailX[trailIndex], trailY[trailIndex]) + TRAIL_POINT_SPACING, true)
                if nextPlace then
                    walkPlaces[i], walkPoints[i], walkMisses[i] = nextPlace, walkPoints[i] + 1, 0
                elseif walkMisses[i] == MAX_TRAIL_MISSES then
                    walkPlaces[i], activeWalks = nil, activeWalks - 1
                else
                    walkMisses[i] = walkMisses[i] + 1
                end
            end
        end
        trailIndex = trailIndex - 1
        budget = budget - 1 - activeWalks
        if budget <= 0 then
            budget = yield()
        end
    end
    local bestFloor = 1
    for i = 2, #floors do
        if walkPoints[i] > walkPoints[bestFloor] then
            bestFloor = i
        end
    end
    if walkPoints[bestFloor] < walkPoints[1] + MIN_EXTRA_TRAIL_POINTS then
        bestFloor = 1
    end
    return floors[bestFloor], budget
end

function Route.keeps_place(last, x, y, timesLost)
    return timesLost <= MAX_HELD_LOOKS and distance(x, y, last.x, last.y) <= MAX_FOLLOW_STEP_DISTANCE
end

function Route.land(self, x, y, last, line, timesLost)
    local tile = self.tiles[last.key]
    local mesh, gateData = tile and tile.mesh, tile and tile.gates
    if not (mesh and gateData) or Route.key(x, y) ~= last.key then
        return nil
    end
    local lx, ly = x - tile.cx, y - tile.cy
    for k = 1, line.falls or 0 do
        local startX, startY, endX, endY = line.fallX[k] - tile.cx, line.fallY[k] - tile.cy, line.landX[k] - tile.cx,
                line.landY[k] - tile.cy
        local spanX, spanY = line.landX[k] - line.fallX[k], line.landY[k] - line.fallY[k]
        local spanSquared = spanX * spanX + spanY * spanY
        local fraction = last.steep and spanSquared > 0 and ((last.x - line.fallX[k]) * spanX + (last.y - line.fallY[k]) * spanY)
                / spanSquared or 0
        fraction = fraction < 0 and 0 or fraction > 1 and 1 or fraction
        local startDistance = distance(line.fallX[k], line.fallY[k], last.x, last.y)
        local pieceDistance = distance(line.fallX[k] + fraction * spanX, line.fallY[k] + fraction * spanY, last.x, last.y)
        if pieceDistance <= 3 * DROP_LEAVE_DISTANCE then
            for drop = 1, gateData.drops do
                local dropDistance = gateData.dd and gateData.dd[drop] and startDistance or pieceDistance
                if gateData.dx[drop] == startX and gateData.dy[drop] == startY and gateData.ex[drop] == endX and gateData.ey[drop] == endY
                        and not gateData.ds[drop]
                    and (gateData.dl[drop] and timesLost >= LIFT_RIDE_CALLS and dropDistance <= 3 * DROP_LEAVE_DISTANCE
                            or not gateData.dl[drop] and dropDistance <= DROP_LEAVE_DISTANCE) then
                    local triangle, nx, ny = findTriangleRoundNear(mesh, gateData.et[drop], lx, ly, distance(endX, endY, lx, ly))
                    if not triangle then
                        triangle, nx, ny = findTriangleRound(mesh, gateData.et[drop], lx, ly)
                    end
                    if triangle then
                        return {x = nx + tile.cx, y = ny + tile.cy, key = last.key, triangle = triangle,
                                steep = mesh.turn[pieceOf(mesh, triangle)] >= 0 or nil}
                    end
                end
            end
        end
    end
    return nil
end

local function rowParts(tile, mesh, trianglePart)
    local layerTriangle, rowPart, rowTriangle = {}, {}, {}
    for piece = 1, mesh.pieces do
        layerTriangle[mesh.layer[piece]] = mesh.first[piece]
    end
    for i = 1, tile.rows do
        local triangle = layerTriangle[tile.gates.group[i]]
        rowPart[i], rowTriangle[i] = triangle and trianglePart[triangle], triangle
    end
    return rowPart, rowTriangle
end

local function groundSets(self)
    if not self.down then
        local grounds = self.source.grounds
        self.groundTables = {grounds, grounds and readHighDrops and grounds.high or nil}
        self.down, self.main = {}, {}
        for _, reach in ipairs(self.groundTables) do
            for i = 1, #reach.down do
                self.down[reach.down[i]] = true
            end
            for i = 1, #reach.main do
                self.main[reach.main[i]] = true
            end
        end
    end
    return self.down, self.main, self.groundTables
end

local function groundsReachedFrom(self, fromGrounds)
    local downSet, mainSet, groundTables = groundSets(self)
    if #groundTables == 0 then
        return fromGrounds
    end
    local reached, reachesMain = {}, false
    for ground in pairs(fromGrounds) do
        reached[ground] = true
        reachesMain = reachesMain or ground == 0 or downSet[ground]
        for _, reach in ipairs(groundTables) do
            local reachedList = reach.to[ground]
            for i = 1, reachedList and #reachedList or 0 do
                reached[reachedList[i]] = true
            end
        end
    end
    if reachesMain then
        reached[0] = true
        for ground in pairs(mainSet) do
            reached[ground] = true
        end
    end
    return reached
end

local function reachableParts(self, tile, mesh, trianglePart, start, budget)
    local startTile = tileAt(self, start.key)
    local tilesToKeep = {[tile.key] = true, [start.key] = true}
    local startArea
    startArea, budget = areaOf(self, startTile, tilesToKeep, budget)
    local startGrounds, reachable = {}, {}
    if startArea then
        local startMesh = startArea.mesh[1]
        local startTrianglePart, reachedParts
        startTrianglePart, budget = Search.parts(startMesh, budget)
        reachedParts, budget = Search.reach(startArea, start.triangle, budget, nil, nil, start.x, start.y)
        local startRowPart = rowParts(startTile, startMesh, startTrianglePart)
        for i = 1, startTile.rows do
            if startRowPart[i] and reachedParts[startRowPart[i]] then
                startGrounds[startTile.gates.ground[i]] = true
            end
        end
        startGrounds = groundsReachedFrom(self, startGrounds)
        if startTile == tile then
            for part in pairs(reachedParts) do
                reachable[part] = true
            end
        end
    end
    local rowPart, rowTriangle = rowParts(tile, mesh, trianglePart)
    local seedTriangle
    for i = 1, tile.rows do
        if rowPart[i] and startGrounds[tile.gates.ground[i]] and not reachable[rowPart[i]] then
            reachable[rowPart[i]] = true
            seedTriangle = seedTriangle or rowTriangle[i]
        end
    end
    return reachable, budget, seedTriangle
end

local function widenReachable(self, tile, reachable, seedTriangle, start, budget)
    local area
    area, budget = areaOf(self, tile, {[tile.key] = true, [start.key] = true}, budget)
    if not area then
        return false, budget
    end
    local partList = {}
    for part in pairs(reachable) do
        partList[#partList + 1] = part
    end
    table.sort(partList)
    local signature = table.concat(partList, " ")
    if not (area.wide and area.wide.sign == signature) then
        local reachedParts
        reachedParts, budget = Search.reach(area, seedTriangle, budget, false, reachable)
        area.wide = {sign = signature, seen = reachedParts}
    end
    local grew = false
    for part in pairs(area.wide.seen) do
        grew = grew or not reachable[part]
        reachable[part] = true
    end
    return grew, budget
end

local function isWater(mesh, triangle)
    return mesh.swim[pieceOf(mesh, triangle)] and true or false
end

local function isLava(mesh, triangle)
    return mesh.lava and mesh.lava[pieceOf(mesh, triangle)] and true or false
end

local function groundLinkAcross(mesh, edge, wet, hot)
    local edgeValue = mesh.edge[edge]
    if edgeValue < COORDINATE_SPAN or edgeValue >= SLOPE_LINK_MARK or mesh.more[edge] or mesh.steep[edge] then
        return nil
    end
    local linked, jump = triangleOfLink(linkOfEdge(edgeValue))
    if jump or mesh.turn[pieceOf(mesh, linked)] >= 0 or isWater(mesh, linked) ~= wet or isLava(mesh, linked) ~= hot then
        return nil
    end
    return linked
end

local function walkStraight(mesh, triangle, px, py, qx, qy, wet, hot)
    local edges, points = mesh.edge, mesh.point
    for _ = 1, MAX_WALK_TRIANGLES do
        local edgeBase = 3 * triangle - 3
        local exitEdge, exitAt, exitBeyond
        for k = 1, 3 do
            local a, b = points[edges[edgeBase + k] % COORDINATE_SPAN], points[edges[edgeBase + k % 3 + 1] % COORDINATE_SPAN]
            local ay, by = a % COORDINATE_SPAN, b % COORDINATE_SPAN
            local ax, bx = (a - ay) / COORDINATE_SPAN - COORDINATE_LIMIT, (b - by) / COORDINATE_SPAN - COORDINATE_LIMIT
            ay, by = ay - COORDINATE_LIMIT, by - COORDINATE_LIMIT
            local startSide = (bx - ax) * (py - ay) - (by - ay) * (px - ax)
            local endSide = (bx - ax) * (qy - ay) - (by - ay) * (qx - ax)
            if endSide < 0 then
                local at = startSide > 0 and startSide / (startSide - endSide) or 0
                local beyond = endSide / distance(ax, ay, bx, by)
                if not exitAt or at < exitAt or at == exitAt and beyond < exitBeyond then
                    exitEdge, exitAt, exitBeyond = edgeBase + k, at, beyond
                end
            end
        end
        if not exitEdge then
            return triangle
        end
        triangle = groundLinkAcross(mesh, exitEdge, wet, hot)
        if not triangle then
            return nil
        end
    end
    return nil
end

local function groundJoinsAtPoint(mesh, first, goal, x, y, wet, hot)
    local visited, queue, queueIndex = {[first] = true}, {first}, 1
    while queueIndex <= #queue and queueIndex <= MAX_JOIN_TRIANGLES do
        local current = queue[queueIndex]
        queueIndex = queueIndex + 1
        if current == goal then
            return true
        end
        for e = 3 * current - 2, 3 * current do
            local linked = groundLinkAcross(mesh, e, wet, hot)
            if linked and not visited[linked] and distanceToTriangle(mesh, linked, x, y) <= ON_FLOOR_DISTANCE then
                visited[linked] = true
                queue[#queue + 1] = linked
            end
        end
    end
    return false
end

function Route.straight(self, place, line, swims)
    local tile = self and self.tiles[place.key]
    local mesh = tile and tile.mesh
    local k = line.at + 1
    local goal = k <= line.n and line.triangles and line.triangles[k]
    if not mesh or not goal or line.triangleKeys[k] ~= place.key or goal > mesh.triangles then
        return false
    end
    local wet, hot = isWater(mesh, place.triangle), isLava(mesh, place.triangle)
    local qx, qy = line.x[k] - tile.cx, line.y[k] - tile.cy
    if swims and not wet or mesh.turn[pieceOf(mesh, place.triangle)] >= 0 or mesh.turn[pieceOf(mesh, goal)] >= 0
            or isWater(mesh, goal) ~= wet or isLava(mesh, goal) ~= hot or distanceToTriangle(mesh, goal, qx, qy) > ON_FLOOR_DISTANCE then
        return false
    end
    local reached = walkStraight(mesh, place.triangle, place.x - tile.cx, place.y - tile.cy, qx, qy, wet, hot)
    return reached ~= nil and distanceToTriangle(mesh, reached, qx, qy) <= ON_FLOOR_DISTANCE
            and groundJoinsAtPoint(mesh, reached, goal, qx, qy, wet, hot)
end

local function crossingDistance(side, partFrom, partTo, x, y)
    local across, along = x - (side == 1 and SIZE or 0), y
    if side >= 2 then
        across, along = y - (side == 3 and SIZE or 0), x
    end
    local nearest = along < partFrom and partFrom or along > partTo and partTo or along
    return sqrt(across * across + (along - nearest) * (along - nearest))
end

function Route.on_floor(self, place, goal)
    local goalTile = self.tiles[goal.key]
    local goalMesh = goalTile and goalTile.mesh
    if not goalMesh or goal.triangle > goalMesh.triangles then
        return true
    end
    local reach = distance(place.x, place.y, goal.x, goal.y) + GOAL_FLOOR_SLACK
    local visited, queueKeys, queueTriangles = {}, {}, {}
    local function addTriangle(key, triangle, tile)
        local seen = visited[key]
        if not seen then
            seen = {}
            visited[key] = seen
        end
        if not seen[triangle] and distanceToTriangle(tile.mesh, triangle, goal.x - tile.cx, goal.y - tile.cy) <= reach then
            seen[triangle] = true
            queueKeys[#queueKeys + 1], queueTriangles[#queueTriangles + 1] = key, triangle
        end
    end
    local startTile = self.tiles[place.key]
    if not (startTile and startTile.mesh) or place.triangle > startTile.mesh.triangles then
        return false
    end
    addTriangle(place.key, place.triangle, startTile)
    local queueIndex = 1
    while queueIndex <= #queueKeys and queueIndex <= MAX_WALK_TRIANGLES do
        local key, current = queueKeys[queueIndex], queueTriangles[queueIndex]
        queueIndex = queueIndex + 1
        if key == goal.key and current == goal.triangle then
            return true
        end
        local tile = self.tiles[key]
        local mesh = tile.mesh
        local edges, extraLinks = mesh.edge, mesh.more
        for e = 3 * current - 2, 3 * current do
            local edgeValue = edges[e]
            if edgeValue >= COORDINATE_SPAN then
                if edgeValue < SLOPE_LINK_MARK then
                    local linkList = extraLinks[e]
                    for n = 0, linkList and #linkList or 0 do
                        local linked, jump = triangleOfLink(n == 0 and linkOfEdge(edgeValue) or linkList[n])
                        if not jump then
                            addTriangle(key, linked, tile)
                        end
                    end
                end
            elseif tile.gates then
                local side, lineFrom, lineTo = Search.rimOfEdge(mesh, current, e)
                local nextKey = side and tileAcross(key, side)
                local nextTile = nextKey and self.tiles[nextKey]
                if nextTile and nextTile.mesh then
                    if lineFrom > lineTo then
                        lineFrom, lineTo = lineTo, lineFrom
                    end
                    local gateData, group = tile.gates, layerOf(mesh, current)
                    for i = 1, tile.rows do
                        local low, high = gateData.from[i], gateData.to[i]
                        if low > high then
                            low, high = high, low
                        end
                        low, high = low > lineFrom and low or lineFrom, high < lineTo and high or lineTo
                        if gateData.side[i] == side and gateData.group[i] == group and not gateData.jump[i] and low < high then
                            local opposite = side % 2 == 0 and side + 1 or side - 1
                            local nextRims = Search.rims(nextTile.mesh, huge)[opposite + 1][gateData.other[i]]
                            for entry = 1, nextRims and #nextRims or 0, 3 do
                                local rimFrom, rimTo = nextRims[entry + 1], nextRims[entry + 2]
                                if rimFrom > rimTo then
                                    rimFrom, rimTo = rimTo, rimFrom
                                end
                                local partFrom, partTo = rimFrom > low and rimFrom or low, rimTo < high and rimTo or high
                                if partFrom < partTo and crossingDistance(side, partFrom, partTo, goal.x - tile.cx, goal.y - tile.cy)
                                        <= reach then
                                    local tileEdge = nextRims[entry]
                                    addTriangle(nextKey, (tileEdge + 2 - (tileEdge + 2) % 3) / 3, nextTile)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return false
end

local function spawnFloorNumber(rows, at)
    local high, middle, low = rows:byte(at, at + 2)
    return ((high - FIRST_DIGIT) * DIGITS + middle - FIRST_DIGIT) * DIGITS + low - FIRST_DIGIT
end

local function spawnFloorAt(rows, lx, ly)
    local cell = math.floor(lx / SPAWN_CELL) * SPAWN_CELLS_ACROSS + math.floor(ly / SPAWN_CELL)
    local low, high = 0, #rows / SPAWN_ROW_LENGTH - 1
    while low <= high do
        local middle = math.floor((low + high) / 2)
        local rowCell = spawnFloorNumber(rows, middle * SPAWN_ROW_LENGTH + 1)
        if rowCell == cell then
            return spawnFloorNumber(rows, middle * SPAWN_ROW_LENGTH + 4)
        elseif rowCell < cell then
            low = middle + 1
        else
            high = middle - 1
        end
    end
end

local function placeOnSpawnFloor(mesh, places, rows, lx, ly)
    local triangle = rows and spawnFloorAt(rows, lx, ly)
    if not triangle or triangle > mesh.triangles then
        return nil
    end
    local reach = math.max(distanceToTriangle(mesh, triangle, lx, ly), ON_FLOOR_DISTANCE)
    local walkTriangle = findTriangleRound(mesh, triangle, lx, ly, reach, true)
    local piece, walkPiece = pieceOf(mesh, triangle), walkTriangle and pieceOf(mesh, walkTriangle)
    local isFirstLava, walkPlace = isLava(mesh, places[1].triangle), nil
    for _, place in ipairs(places) do
        local placePiece = pieceOf(mesh, place.triangle)
        if isLava(mesh, place.triangle) == isFirstLava then
            if placePiece == piece then
                return place
            elseif placePiece == walkPiece then
                walkPlace = place
            end
        end
    end
    return walkPlace
end

local function placeOnFloors(self, x, y, last, reach, budget, start, wet, avoid, skip, steep, allows, atThing)
    budget = budget or huge
    local key = Route.key(x, y)
    local tile = tileAt(self, key)
    if not tile then
        return nil, budget
    end
    local mesh
    mesh, budget = readMesh(self, tile, {[key] = true}, budget)
    if not mesh then
        return nil, budget
    end
    local lx, ly = x - tile.cx, y - tile.cy
    local lastFloorPlace = last and Route.follow(self, x, y, last, nil, nil, STAY_ON_FLOOR_DISTANCE)
    local excludedPlace
    if lastFloorPlace and (wet == nil or isWater(mesh, lastFloorPlace.triangle) == (wet and true or false)) then
        if not allows or allows(lastFloorPlace.key, lastFloorPlace.triangle) then
            return lastFloorPlace, budget
        end
        excludedPlace = lastFloorPlace
    end
    local trianglePart
    trianglePart, budget = Search.parts(mesh, budget)
    local partWorth = tile.worth
    if not partWorth then
        local gateData = tile.gates
        local rowPart, downSet, mainSet = rowParts(tile, mesh, trianglePart), groundSets(self)
        local reachesMain, reachedFromMain, hasGate = {}, {}, {}
        for i = 1, tile.rows do
            local part, ground = rowPart[i], gateData.ground[i]
            if part then
                hasGate[part] = true
                reachesMain[part] = reachesMain[part] or ground == 0 or downSet[ground] or false
                reachedFromMain[part] = reachedFromMain[part] or ground == 0 or mainSet[ground] or false
            end
        end
        local changed = true
        while changed do
            changed = false
            for drop = 1, gateData.drops do
                local fromPart, toPart = trianglePart[gateData.dt[drop]], trianglePart[gateData.et[drop]]
                if reachesMain[toPart] and reachesMain[fromPart] == nil then
                    reachesMain[fromPart], changed = true, true
                end
                if reachedFromMain[fromPart] and reachedFromMain[toPart] == nil then
                    reachedFromMain[toPart], changed = true, true
                end
            end
        end
        partWorth = {}
        for part, triangleCount in pairs(mesh.sizes) do
            local firstKind = reachesMain[part] and (hasGate[part] or reachedFromMain[part])
            partWorth[part] = triangleCount + (firstKind and 2 or reachedFromMain[part] and 1 or 0) * PART_WORTH_STEP
        end
        tile.worth = partWorth
        budget = budget - #partWorth / 256
    end
    local reachable, seedTriangle
    if start then
        reachable, budget, seedTriangle = reachableParts(self, tile, mesh, trianglePart, start, budget)
    end
    local startPart = start and start.key == key and trianglePart[start.triangle]
    if reachable then
        local gateData, changed = tile.gates, true
        while changed do
            changed = false
            for drop = 1, gateData.drops do
                local fromPart, toPart = trianglePart[gateData.dt[drop]], trianglePart[gateData.et[drop]]
                if (reachable[fromPart] or fromPart == startPart) and not reachable[toPart] and toPart ~= startPart then
                    reachable[toPart], changed = true, true
                end
            end
        end
    end
    local bestTriangle, mostWorth, nearestTriangle, nearestDistance, nearestX, nearestY
    local bestReachable, mostReachableWorth, nearReachable, nearReachableDistance, nearReachableX, nearReachableY
    local slopeTriangle, nearSlopeTriangle, nearSlopeDistance, nearSlopeX, nearSlopeY
    local floorsHere, floorsBeside
    local pieceSwims, pieceTurn, firstTriangle, edges, points = mesh.swim, mesh.turn, mesh.first, mesh.edge, mesh.point
    wet = wet and true or false
    local isPortalFloor = {}
    for _, triangle in ipairs(self.source.portals and self.source.portals(key) or {}) do
        if triangle <= mesh.triangles then
            isPortalFloor[pieceOf(mesh, triangle)] = true
        end
    end
    local function kindOfTriangle(triangle)
        return math.floor(partWorth[trianglePart[triangle]] / PART_WORTH_STEP)
    end
    local function scanTriangles()
        bestTriangle, mostWorth, nearestTriangle, nearestDistance, nearestX, nearestY = nil, 0, nil, reach, 0, 0
        bestReachable, mostReachableWorth, nearReachable, nearReachableDistance, nearReachableX, nearReachableY = nil, 0, nil, huge, 0, 0
        slopeTriangle, nearSlopeTriangle, nearSlopeDistance, nearSlopeX, nearSlopeY = nil, nil, reach, 0, 0
        floorsHere, floorsBeside = {}, {}
        local lowPoint, highPoint, lowY, highY
        local function limitScan()
            local range = math.max(reach, reachable and math.max(nearReachableDistance, GOAL_FLOOR_RANGE) or 0) + 1
            lowPoint, highPoint = (lx - range + COORDINATE_LIMIT) * COORDINATE_SPAN, (lx + range + COORDINATE_LIMIT + 1) * COORDINATE_SPAN
            lowY, highY = ly - range + COORDINATE_LIMIT, ly + range + COORDINATE_LIMIT
        end
        limitScan()
        local piece = 1
        for triangle = 1, mesh.triangles do
            while triangle >= firstTriangle[piece + 1] do
                piece = piece + 1
            end
            local edge, gap, nx, ny = 3 * triangle, huge, 0, 0
            local point1, point2, point3 = points[edges[edge - 2] % COORDINATE_SPAN], points[edges[edge - 1] % COORDINATE_SPAN],
                    points[edges[edge] % COORDINATE_SPAN]
            if (point1 >= lowPoint or point2 >= lowPoint or point3 >= lowPoint)
                    and (point1 <= highPoint or point2 <= highPoint or point3 <= highPoint) then
                local y1, y2, y3 = point1 % COORDINATE_SPAN, point2 % COORDINATE_SPAN, point3 % COORDINATE_SPAN
                if (y1 >= lowY or y2 >= lowY or y3 >= lowY) and (y1 <= highY or y2 <= highY or y3 <= highY) then
                    gap, nx, ny = distanceToTriangle(mesh, triangle, lx, ly)
                end
            end
            if pieceTurn[piece] >= 0 then
                if gap == 0 then
                    slopeTriangle = slopeTriangle or triangle
                elseif gap <= nearSlopeDistance then
                    nearSlopeTriangle, nearSlopeDistance, nearSlopeX, nearSlopeY = triangle, gap, nx, ny
                end
            else
                local part = trianglePart[triangle]
                local kindWorth = pieceSwims[piece] == wet and FIRST_KIND_WORTH or 0
                local floorWorth = partWorth[part] + (isPortalFloor[piece] and PORTAL_FLOOR_WORTH or 0)
                if gap == 0 then
                    if floorWorth + kindWorth > mostWorth then
                        bestTriangle, mostWorth = triangle, floorWorth + kindWorth
                    end
                    if not start and not floorsHere[piece] then
                        floorsHere[piece] = {triangle = triangle, value = floorWorth, fits = kindWorth}
                    end
                elseif gap <= nearestDistance then
                    nearestTriangle, nearestDistance, nearestX, nearestY = triangle, gap, nx, ny
                end
                if reachable and (reachable[part] or part == startPart) and not (avoid and avoid[part]) then
                    if gap == 0 then
                        local worth = (part == startPart and 2 * FIRST_KIND_WORTH or floorWorth) + kindWorth
                        if worth > mostReachableWorth then
                            bestReachable, mostReachableWorth = triangle, worth
                        end
                        if not floorsHere[piece] then
                            floorsHere[piece] = {triangle = triangle, value = worth, fits = kindWorth}
                        end
                    else
                        if gap < nearReachableDistance then
                            nearReachable, nearReachableDistance, nearReachableX, nearReachableY = triangle, gap, nx, ny
                            limitScan()
                        end
                        if gap <= GOAL_FLOOR_RANGE and not (floorsBeside[piece] and floorsBeside[piece].d <= gap) then
                            floorsBeside[piece] = {triangle = triangle, d = gap, x = nx, y = ny, fits = kindWorth}
                        end
                    end
                end
            end
            budget = budget - 0.25
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    scanTriangles()
    if seedTriangle and not bestReachable then
        local grew
        grew, budget = widenReachable(self, tile, reachable, seedTriangle, start, budget)
        if grew then
            scanTriangles()
        end
    end
    local knownTriangle, atKnownPlace, shiftTriangle, shiftX, shiftY, fromWalk
    local floorRows = start and self.source.floors and self.source.floors(key)
    if floorRows then
        local rowRange = KNOWN_PLACE_RANGE
        for i = 1, #floorRows, 3 do
            local rowDistance = distance(floorRows[i], floorRows[i + 1], lx, ly)
            if rowDistance <= AT_KNOWN_PLACE_RANGE then
                atKnownPlace, rowRange = true, AT_KNOWN_PLACE_RANGE
            end
        end
        local floorsClash, nearestRowDistance
        for i = 1, #floorRows, 3 do
            local triangle, rowDistance = floorRows[i + 2], distance(floorRows[i], floorRows[i + 1], lx, ly)
            if rowDistance <= rowRange and triangle <= mesh.triangles then
                local floorHere = floorsHere[pieceOf(mesh, triangle)]
                if not floorHere then
                    local triangleGap = distanceToTriangle(mesh, triangle, lx, ly)
                    local walkTriangle = findTriangleRound(mesh, triangle, lx, ly, triangleGap > ON_FLOOR_DISTANCE and triangleGap
                            or ON_FLOOR_DISTANCE, true)
                    floorHere = walkTriangle and distanceToTriangle(mesh, walkTriangle, lx, ly) == 0
                            and floorsHere[pieceOf(mesh, walkTriangle)] or nil
                    fromWalk = fromWalk or floorHere ~= nil
                    budget = budget - ROUND_WALK_WORK
                    if budget <= 0 then
                        budget = yield()
                    end
                end
                if not floorHere then
                    local part = trianglePart[triangle]
                    if atKnownPlace and (not nearestRowDistance or rowDistance < nearestRowDistance) and reachable
                            and (reachable[part] or part == startPart) and not (avoid and avoid[part]) then
                        shiftTriangle, nearestRowDistance = triangle, rowDistance
                    end
                elseif knownTriangle and knownTriangle ~= floorHere.triangle then
                    floorsClash = true
                else
                    knownTriangle = floorHere.triangle
                end
            end
        end
        if floorsClash then
            knownTriangle, shiftTriangle = nil, nil
        elseif knownTriangle then
            shiftTriangle = nil
        elseif shiftTriangle then
            local _
            _, shiftX, shiftY = distanceToTriangle(mesh, shiftTriangle, lx, ly)
        end
    end
    local function floorPlaces(chosenTriangle)
        local chosenPiece = pieceOf(mesh, chosenTriangle)
        local places, others = {{x = x, y = y, key = key, triangle = chosenTriangle, part = trianglePart[chosenTriangle]}}, {}
        for otherPiece, floor in pairs(floorsHere) do
            if otherPiece ~= chosenPiece and floor.fits == floorsHere[chosenPiece].fits then
                floor.piece = otherPiece
                others[#others + 1] = floor
            end
        end
        table.sort(others, function(a, b)
            if a.value ~= b.value then
                return a.value > b.value
            end
            return a.piece < b.piece
        end)
        for i = 1, #others do
            places[i + 1] = {x = x, y = y, key = key, triangle = others[i].triangle, part = trianglePart[others[i].triangle]}
        end
        return places
    end
    local function placeFromFloors(places, mostFloors)
        local isNext, allSkipped
        if skip then
            local skippedPieces, remaining = {}, {}
            for _, skipped in ipairs(skip) do
                if skipped.key == key then
                    skippedPieces[pieceOf(mesh, skipped.triangle)] = true
                end
            end
            for i = 1, #places do
                if not skippedPieces[pieceOf(mesh, places[i].triangle)] then
                    remaining[#remaining + 1] = places[i]
                end
            end
            isNext, allSkipped = #remaining > 0 and #remaining < #places, #remaining == 0 and #places > 1
            if #remaining > 0 then
                places = remaining
            end
        end
        local place = places[1]
        place.next, place.all = isNext or nil, allSkipped or nil
        for i = 2, math.min(#places, mostFloors or MAX_GOAL_FLOORS) do
            place.floors = place.floors or {}
            place.floors[i - 1] = places[i]
        end
        return place
    end
    if bestReachable then
        local places = floorPlaces(bestReachable)
        local kindWorth, besideFloors = floorsHere[pieceOf(mesh, bestReachable)].fits, {}
        for otherPiece, floor in pairs(floorsBeside) do
            if not floorsHere[otherPiece] and floor.fits == kindWorth then
                floor.piece = otherPiece
                besideFloors[#besideFloors + 1] = floor
            end
        end
        table.sort(besideFloors, function(a, b)
            if a.d ~= b.d then
                return a.d < b.d
            end
            return a.piece < b.piece
        end)
        for i = 1, #besideFloors do
            local isNewFloor, centerX, centerY = true, triangleCenter(mesh, besideFloors[i].triangle)
            for k = 1, #places do
                local walkTriangle = findTriangleRound(mesh, places[k].triangle, centerX, centerY, nil, true)
                isNewFloor = isNewFloor and not (walkTriangle and pieceOf(mesh, walkTriangle) == besideFloors[i].piece)
                budget = budget - ROUND_WALK_WORK
                if budget <= 0 then
                    budget = yield()
                end
            end
            if isNewFloor then
                places[#places + 1] = {x = besideFloors[i].x + tile.cx, y = besideFloors[i].y + tile.cy, key = key,
                        triangle = besideFloors[i].triangle, part = trianglePart[besideFloors[i].triangle], beside = true}
            end
        end
        local firstPlace, mostFloors
        if knownTriangle and (atKnownPlace
                or not (startPart and trianglePart[bestReachable] == startPart and trianglePart[knownTriangle] ~= startPart)) then
            firstPlace = {x = x, y = y, key = key, triangle = knownTriangle, part = trianglePart[knownTriangle], known = atKnownPlace
                    and not fromWalk or nil}
        elseif shiftTriangle then
            firstPlace = {x = shiftX + tile.cx, y = shiftY + tile.cy, key = key, triangle = shiftTriangle,
                    part = trianglePart[shiftTriangle], known = true}
        elseif atThing and places[2] then
            firstPlace = placeOnSpawnFloor(mesh, places, self.source.spawnFloors and self.source.spawnFloors(key), lx, ly)
            mostFloors = firstPlace and MAX_GOAL_FLOORS + 1
            budget = budget - ROUND_WALK_WORK
            if budget <= 0 then
                budget = yield()
            end
        end
        if firstPlace then
            local frontPiece = pieceOf(mesh, firstPlace.triangle)
            for i = 1, #places do
                if pieceOf(mesh, places[i].triangle) == frontPiece then
                    mostFloors = i > MAX_GOAL_FLOORS and mostFloors or nil
                    table.remove(places, i)
                    break
                end
            end
            table.insert(places, 1, firstPlace)
        end
        return placeFromFloors(places, mostFloors), budget
    elseif nearReachable then
        local nearPlace = {x = nearReachableX + tile.cx, y = nearReachableY + tile.cy, key = key, triangle = nearReachable,
                part = trianglePart[nearReachable]}
        if shiftTriangle then
            local places = {{x = shiftX + tile.cx, y = shiftY + tile.cy, key = key, triangle = shiftTriangle,
                    part = trianglePart[shiftTriangle], known = true}}
            if pieceOf(mesh, nearReachable) ~= pieceOf(mesh, shiftTriangle) then
                places[2] = nearPlace
            end
            return placeFromFloors(places), budget
        end
        return nearPlace, budget
    elseif lastFloorPlace and mostWorth < FIRST_KIND_WORTH then
        return lastFloorPlace, budget
    end
    local slopeOverLowerGround = false
    if steep and not start and not wet and slopeTriangle and bestTriangle then
        slopeOverLowerGround = highestKindBesideSlope(mesh, slopeTriangle, kindOfTriangle) > kindOfTriangle(bestTriangle)
        budget = budget - ROUND_WALK_WORK
        if budget <= 0 then
            budget = yield()
        end
    end
    if slopeOverLowerGround then
        return {x = x, y = y, key = key, triangle = slopeTriangle, steep = true}, budget
    elseif bestTriangle then
        if start then
            return {x = x, y = y, key = key, triangle = bestTriangle}, budget
        end
        local floors = floorPlaces(bestTriangle)
        if allows then
            local allowed = {}
            for i = 1, #floors do
                if allows(key, floors[i].triangle) then
                    allowed[#allowed + 1] = floors[i]
                end
            end
            if #allowed > 0 then
                floors = allowed
            elseif excludedPlace then
                return excludedPlace, budget
            end
        end
        local floorsOfFirstKind = {}
        local firstKind = kindOfTriangle(floors[1].triangle)
        for _, floor in ipairs(floors) do
            if kindOfTriangle(floor.triangle) == firstKind then
                floorsOfFirstKind[#floorsOfFirstKind + 1] = floor
            end
        end
        local trailFloor
        trailFloor, budget = floorOfTrail(self, floorsOfFirstKind, x, y, budget)
        trailFloor.part = nil
        return trailFloor, budget
    elseif nearestTriangle and not (steep and slopeTriangle and nearestDistance > ON_FLOOR_DISTANCE) then
        return {x = nearestX + tile.cx, y = nearestY + tile.cy, key = key, triangle = nearestTriangle}, budget
    elseif steep and slopeTriangle then
        return {x = x, y = y, key = key, triangle = slopeTriangle, steep = true}, budget
    elseif steep and nearSlopeTriangle then
        return {x = nearSlopeX + tile.cx, y = nearSlopeY + tile.cy, key = key, triangle = nearSlopeTriangle, steep = true}, budget
    end
    return nil, budget
end

function Route.place(self, x, y, last, reach, budget, start, wet, avoid, skip, steep, allows, atThing)
    local place
    place, budget = placeOnFloors(self, x, y, last, reach, budget, start, wet, avoid, skip, steep, allows, atThing)
    if not (place and place.steep) then
        return place, budget
    end
    local tile = self.tiles[place.key]
    local area
    area, budget = areaOf(self, tile, {[place.key] = true}, budget)
    if not area then
        return place, budget
    end
    local mesh = area.mesh[1]
    local reached, trianglePart
    reached, budget = Search.reach(area, place.triangle, budget, nil, nil, place.x, place.y)
    trianglePart, budget = Search.parts(mesh, budget)
    for part in pairs(reached) do
        if mesh.sizes[part] > 1 then
            return place, budget
        end
    end
    local piece = 1
    for triangle = 1, mesh.triangles do
        while triangle >= mesh.first[piece + 1] do
            piece = piece + 1
        end
        if mesh.turn[piece] < 0 and reached[trianglePart[triangle]] then
            return place, budget
        end
        budget = budget - 0.25
        if budget <= 0 then
            budget = yield()
        end
    end
    local triangle, nx, ny = findTriangleRound(mesh, place.triangle, place.x - tile.cx, place.y - tile.cy, MAX_FOLLOW_STEP_DISTANCE,
            nil, STAY_ON_FLOOR_DISTANCE, true)
    budget = budget - ROUND_WALK_WORK
    if budget <= 0 then
        budget = yield()
    end
    if not triangle or isWater(mesh, triangle) ~= (wet and true or false) or allows and not allows(place.key, triangle) then
        return place, budget
    end
    return {x = nx + tile.cx, y = ny + tile.cy, key = place.key, triangle = triangle, steep = true}, budget
end

local function forgetFarTiles(self)
    if self.read > MAX_KEPT_GATE_TILES then
        for key, tile in pairs(self.tiles) do
            if not (tile and tile.mesh) then
                self.tiles[key] = nil
            end
        end
        self.read = 0
        for _, tile in pairs(self.tiles) do
            self.read = self.read + 1
        end
    end
end

local function gatePointTriangle(area, tileNumber, tile, row, budget)
    local gateData = tile.gates
    local triangle
    triangle, budget = Search.triangle(area, tileNumber, gateData.side[row], gateData.group[row],
            (gateData.from[row] + gateData.to[row]) / 2, budget)
    local x, y = nodePoint(tile, row)
    return triangle, x, y, budget
end

local function nodeGrounds(tile)
    local grounds = tile.nodeGrounds
    if not grounds then
        grounds = {}
        for node = 1, tile.rows + tile.gates.points do
            local fall, normal, room, water = tile.fall[node], false, false, tile.wet[node] ~= nil
            for k = tile.first[node], tile.first[node + 1] - 1 do
                if (tile.foot[k] or 0) > 0 then
                    room = true
                else
                    normal = true
                end
            end
            for k = 3, fall and #fall or 0, 3 do
                normal, room, water = normal or fall[k] == 4, room or fall[k] == 5, water or fall[k] == 3
            end
            grounds[node] = normal and 0 or room and 2 or water and 1 or 0
        end
        tile.nodeGrounds = grounds
    end
    return grounds
end

local function lastMountedGround()
    return Search.SWIM <= 1 and 1 or 0
end

local function lengthsToGates(self, tile, tilesToKeep, triangle, x, y, extraPlace, budget, backward)
    local area
    area, budget = areaOf(self, tile, tilesToKeep, budget)
    local goals, goalRows, rowLengths = {}, {}, {}
    if area then
        local grounds, lastMounted = Search.MOUNT > 0 and nodeGrounds(tile), lastMountedGround()
        for row = 1, tile.rows do
            local gateTriangle, gateX, gateY
            gateTriangle, gateX, gateY, budget = gatePointTriangle(area, 1, tile, row, budget)
            if gateTriangle then
                local k = #goals + 1
                goals[k], goalRows[k] = {1, gateTriangle, gateX, gateY, grounds and grounds[row] <= lastMounted}, row
            end
            budget = budget - 1
            if budget <= 0 then
                budget = yield()
            end
        end
        if extraPlace then
            local k = #goals + 1
            goals[k], goalRows[k] = {1, extraPlace.triangle, extraPlace.x, extraPlace.y}, tile.rows + 1
        end
        for id, node in pairs(self.source.stops and self.source.stops(tile.key) or {}) do
            local k = #goals + 1
            goals[k], goalRows[k] = {1, node.triangle, node.x, node.y}, -id
        end
        local goalLengths
        goalLengths, budget = Search.lengths(area, 1, triangle, x, y, goals, budget, backward)
        for k = 1, #goals do
            rowLengths[goalRows[k]] = goalLengths[k]
        end
        budget = budget - #goals / 8
    end
    return rowLengths, budget
end

local function isSamePlace(first, second)
    return first.key == second.key and first.triangle == second.triangle and first.x == second.x and first.y == second.y
end

Route.is_same_place = isSamePlace

local function copyOfPlace(place)
    return {key = place.key, triangle = place.triangle, x = place.x, y = place.y}
end

function Route.holds(self, start, goal)
    local kept = self.near
    return isPlanFor(kept, goal) and kept.start and isSamePlace(kept.start, start) or false
end

function Route.end_lengths(self, place, backward)
    local tile = tileAt(self, place.key)
    if not tile then
        return nil
    end
    return (lengthsToGates(self, tile, {[place.key] = true}, place.triangle, place.x, place.y, nil, huge, backward)), tile.rows
end

function Route.stand(self, place)
    if not place then
        self.stand = nil
    elseif not (self.stand and isSamePlace(self.stand, place)) then
        self.stand = {key = place.key, triangle = place.triangle, x = place.x, y = place.y}
    end
end

function Route.drop_stand_search(self)
    if self.stand then
        self.stand.job = nil
    end
end

function Route.take_lengths(self, other, start)
    self.costGoals, self.keptStart = {unpack(other.costGoals or {})}, other.keptStart
    local stand = copyOfPlace(start)
    if other.stand and isSamePlace(other.stand, start) then
        stand.lengths = other.stand.lengths
    elseif other.keptStart and not other.keptStart.goal and isSamePlace(other.keptStart.start, start) then
        stand.lengths = other.keptStart.lengths
    end
    self.stand = stand
end
local function lengthsFromStand(self, tile, tilesToKeep, start, extraPlace, budget)
    local stand = self.stand
    if extraPlace or not (stand and isSamePlace(stand, start)) then
        return lengthsToGates(self, tile, tilesToKeep, start.triangle, start.x, start.y, extraPlace, budget)
    end
    local _
    _, budget = areaOf(self, tile, tilesToKeep, budget)
    local keptTiles = stand.keep or {}
    stand.keep = keptTiles
    for key in pairs(tilesToKeep) do
        keptTiles[key] = true
    end
    while not stand.lengths do
        local job = stand.job
        if not job then
            job = coroutine.create(function(jobBudget)
                return lengthsToGates(self, tile, keptTiles, start.triangle, start.x, start.y, nil, jobBudget)
            end)
            stand.job = job
        end
        local ok, result, budgetLeft = coroutine.resume(job, budget)
        if not ok then
            stand.job = nil
            error(result, 0)
        end
        if coroutine.status(job) == "dead" then
            stand.lengths, stand.job, budget = result, nil, budgetLeft
        else
            budget = yield(result)
        end
    end
    return stand.lengths, budget
end

function Route.stand_lengths(self, place, budget)
    budget = budget or huge
    Route.stand(self, place)
    local stand = self.stand
    local tile = tileAt(self, place.key)
    if tile and not stand.lengths then
        local tilesToKeep = {[place.key] = true}
        local area, _
        area, budget = areaOf(self, tile, tilesToKeep, budget)
        if budget < huge then
            budget = yield(true)
        end
        if area and not stand.job then
            _, budget = Search.lengths(area, 1, place.triangle, place.x, place.y, {}, budget)
            if budget < huge then
                budget = yield(true)
            end
        end
        _, budget = lengthsFromStand(self, tile, tilesToKeep, place, nil, budget)
    end
    return budget
end

local function leastOutAndBack(tile, first, second)
    local ax, ay, bx, by = first.x - tile.cx, first.y - tile.cy, second.x - tile.cx, second.y - tile.cy
    return math.min(ax, SIZE - ax, ay, SIZE - ay) + math.min(bx, SIZE - bx, by, SIZE - by)
end

local function rootFor(keptPlan, lengthAlong)
    for k = 1, keptPlan.first do
        if keptPlan.along[k] >= lengthAlong + ROOT_LEAD_LENGTH then
            return k
        end
    end
    return keptPlan.first
end

local function isOnPiece(px, py, ax, ay, bx, by)
    local ex, ey = bx - ax, by - ay
    local lengthSquared = ex * ex + ey * ey
    if lengthSquared == 0 then
        return false
    end
    local fraction = ((px - ax) * ex + (py - ay) * ey) / lengthSquared
    fraction = fraction < 0 and 0 or fraction > 1 and 1 or fraction
    local dx, dy = px - ax - fraction * ex, py - ay - fraction * ey
    return dx * dx + dy * dy <= 1
end

local function departureLengths(keptPlan, root, route)
    local pathIndex, lineIndex, meetX, meetY, pathLength = 1, root, route.x[1], route.y[1], 0
    while pathIndex < route.n and distance(route.x[pathIndex + 1], route.y[pathIndex + 1], meetX, meetY) <= 1 do
        pathIndex = pathIndex + 1
    end
    local firstIndex = pathIndex
    while pathIndex < route.n and lineIndex < keptPlan.first do
        local ax, ay, bx, by = route.x[pathIndex + 1], route.y[pathIndex + 1], keptPlan.fx[lineIndex + 1], keptPlan.fy[lineIndex + 1]
        if isOnPiece(ax, ay, meetX, meetY, bx, by) then
            pathLength = pathLength + distance(meetX, meetY, ax, ay)
            pathIndex, meetX, meetY = pathIndex + 1, ax, ay
            if distance(ax, ay, bx, by) <= 1 then
                lineIndex = lineIndex + 1
            end
        elseif isOnPiece(bx, by, meetX, meetY, ax, ay) then
            pathLength = pathLength + distance(meetX, meetY, bx, by)
            lineIndex, meetX, meetY = lineIndex + 1, bx, by
        else
            break
        end
    end
    if pathIndex > firstIndex or lineIndex > root then
        return keptPlan.along[lineIndex] + distance(keptPlan.fx[lineIndex], keptPlan.fy[lineIndex], meetX, meetY), pathLength
    end
end

local function pointAlongKeptLine(keptPlan, lengthAlong)
    for k = 2, keptPlan.first do
        if keptPlan.along[k] >= lengthAlong then
            local pieceLength = keptPlan.along[k] - keptPlan.along[k - 1]
            local fraction = pieceLength > 0 and (lengthAlong - keptPlan.along[k - 1]) / pieceLength or 0
            return keptPlan.fx[k - 1] + fraction * (keptPlan.fx[k] - keptPlan.fx[k - 1]),
                    keptPlan.fy[k - 1] + fraction * (keptPlan.fy[k] - keptPlan.fy[k - 1])
        end
    end
    return keptPlan.fx[keptPlan.first], keptPlan.fy[keptPlan.first]
end

function Route.around(x, y)
    local key = Route.key(x, y)
    local cx, cy = Route.corner(key)
    local localX, localY = x - cx, y - cy
    return {key = key, dx = localY < SIZE / 2 and 1 or -1, dy = localX < SIZE / 2 and 1 or -1}
end

function Route.warm(self, around, budget)
    budget = budget or huge
    local by = around.key % 64
    local bx = (around.key - by) / 64
    local tiles, tilesToKeep, packedBytes = {}, {}, 0
    for k = 1, #WARM_TILES, 2 do
        local tileX, tileY = bx + WARM_TILES[k] * around.dx, by + WARM_TILES[k + 1] * around.dy
        local key = tileX >= 0 and tileX <= 63 and tileY >= 0 and tileY <= 63 and tileX * 64 + tileY
        packedBytes = packedBytes + #(key and self.source.map(key) or "")
        local tile = key and (k <= 8 or packedBytes <= MAX_WARM_BYTES) and tileAt(self, key)
        if tile then
            local _
            tiles[#tiles + 1], tilesToKeep[key] = tile, true
            _, budget = readMesh(self, tile, tilesToKeep, budget)
        end
    end
    for k = math.min(#tiles, 4), 1, -1 do
        local _
        _, budget = readMesh(self, tiles[k], tilesToKeep, budget)
    end
    forgetFarTiles(self)
    return budget
end

local function pushEntry(heap, priority, node, cost, from)
    local heapPriority, heapNode, heapCost, heapFrom = heap.f, heap.node, heap.cost, heap.from
    local slot = heap.n + 1
    heap.n = slot
    while slot > 1 do
        local parent = (slot - slot % 2) / 2
        if heapPriority[parent] <= priority then
            break
        end
        heapPriority[slot], heapNode[slot], heapCost[slot], heapFrom[slot] = heapPriority[parent], heapNode[parent], heapCost[parent],
                heapFrom[parent]
        slot = parent
    end
    heapPriority[slot], heapNode[slot], heapCost[slot], heapFrom[slot] = priority, node, cost, from
end

local function pullTop(heap)
    local heapPriority, heapNode, heapCost, heapFrom = heap.f, heap.node, heap.cost, heap.from
    local count = heap.n
    local node, cost, from = heapNode[1], heapCost[1], heapFrom[1]
    local lastPriority, lastNode, lastCost, lastFrom = heapPriority[count], heapNode[count], heapCost[count], heapFrom[count]
    count = count - 1
    heap.n = count
    local slot = 1
    while true do
        local child = 2 * slot
        if child > count then
            break
        end
        if child < count and heapPriority[child + 1] < heapPriority[child] then
            child = child + 1
        end
        if heapPriority[child] >= lastPriority then
            break
        end
        heapPriority[slot], heapNode[slot], heapCost[slot], heapFrom[slot] = heapPriority[child], heapNode[child], heapCost[child],
                heapFrom[child]
        slot = child
    end
    heapPriority[slot], heapNode[slot], heapCost[slot], heapFrom[slot] = lastPriority, lastNode, lastCost, lastFrom
    return node, cost, from
end

local function newHeap()
    return {f = {}, node = {}, cost = {}, from = {}, n = 0}
end

local function stepCountOf(tile, node)
    local drops, swims = tile.fall[node], tile.wet[node]
    return tile.first[node + 1] - tile.first[node] + (drops and #drops / 3 or 0) + (swims and #swims or 0)
end

local function mountCostBetween(ground, otherGround)
    local last = lastMountedGround()
    return ground > last and otherGround <= last and Search.MOUNT or 0
end

local function crossingMountCost(tile, row, otherTile, otherRow)
    return Search.MOUNT > 0 and mountCostBetween(nodeGrounds(tile)[row], nodeGrounds(otherTile)[otherRow]) or 0
end

local function arrivalNode(node, grounds, lastMounted, isOnFoot)
    return isOnFoot and grounds and grounds[node] <= lastMounted and node + ON_FOOT or node
end

local function leastRest(target, x, y)
    local least = target.x and distance(x, y, target.x, target.y) or huge
    local hubs = target.hubs
    for k = 1, hubs and #hubs or 0 do
        local hub = hubs[k]
        local left = least - hub.rest
        if left > 0 then
            local dx, dy = hub.x - x, hub.y - y
            local squared = dx * dx + dy * dy
            if squared < left * left then
                least = sqrt(squared) + hub.rest
            end
        end
    end
    return least
end

local function spreadSteps(heap, tile, localNode, cost, nodeBase, target, bestCost, more, ground)
    local node = nodeBase + localNode
    local grounds, lastMounted = Search.MOUNT > 0 and nodeGrounds(tile), lastMountedGround()
    local onFoot = localNode > ON_FOOT
    if onFoot then
        localNode = localNode - ON_FOOT
    end
    local x, y = nodePoint(tile, localNode)
    if onFoot and not bestCost[nodeBase + localNode] then
        pushEntry(heap, cost + Search.MOUNT + leastRest(target, x, y), nodeBase + localNode, cost + Search.MOUNT, node)
    end
    onFoot = onFoot or grounds and grounds[localNode] > lastMounted
    local neighbors, firstNeighbor, footLengths, edgeHeats = tile.at, tile.first, tile.foot, tile.heat
    local cx, cy = tile.cx, tile.cy
    for k = firstNeighbor[localNode], firstNeighbor[localNode + 1] - 1 do
        local neighbor, footLength, heat = neighbors[k], footLengths[k] or 0, edgeHeats[k]
        local nextNode = nodeBase + arrivalNode(neighbor, grounds, lastMounted, onFoot or footLength > 0)
        if not bestCost[nextNode] then
            local ox, oy = nodePoint(tile, neighbor)
            local length = distance(x, y, ox, oy)
            local step = cost + (length + (Search.PACE - 1) * (onFoot and length or footLength)) * heat
            if more then
                step = step + Search.line(more, x - cx, y - cy, ox - cx, oy - cy, length)
            end
            pushEntry(heap, step + leastRest(target, ox, oy), nextNode, step, node)
        end
    end
    local jumpNeighbors = tile.over[localNode]
    if jumpNeighbors then
        for k = 1, #jumpNeighbors do
            local nextNode = nodeBase + arrivalNode(jumpNeighbors[k], grounds, lastMounted, onFoot)
            if not bestCost[nextNode] then
                pushEntry(heap, cost + Search.JUMP + leastRest(target, x, y), nextNode, cost + Search.JUMP, node)
            end
        end
    end
    local fall = not target.withoutDrops and tile.fall[localNode]
    if fall then
        for k = 1, #fall, 3 do
            local kind = fall[k + 2]
            local nextNode = nodeBase + arrivalNode(fall[k], grounds, lastMounted, onFoot or kind == 3 or kind == 5)
            if not bestCost[nextNode] then
                local ox, oy = nodePoint(tile, fall[k])
                local step = cost + fall_cost(fall[k + 1], kind) + (onFoot and kind == 4 and (Search.PACE - 1) * fall[k + 1] or 0)
                local use = kind % 4 == 0 and ground or more
                if use then
                    step = step + Search.line(use, x - cx, y - cy, ox - cx, oy - cy, distance(x, y, ox, oy))
                end
                pushEntry(heap, step + leastRest(target, ox, oy), nextNode, step, node)
            end
        end
    end
    local swimNeighbors, swimHeats = tile.wet[localNode], tile.wetHeat[localNode]
    if swimNeighbors then
        for k = 1, #swimNeighbors do
            local nextNode = nodeBase + arrivalNode(swimNeighbors[k], grounds, lastMounted, lastMounted == 0)
            if not bestCost[nextNode] then
                local ox, oy = nodePoint(tile, swimNeighbors[k])
                local length = distance(x, y, ox, oy)
                local step = cost + Search.SWIM * length * swimHeats[k] + (onFoot and lastMounted == 1 and Search.MOUNT or 0)
                if more then
                    step = step + Search.line(more, x - cx, y - cy, ox - cx, oy - cy, length)
                end
                pushEntry(heap, step + leastRest(target, ox, oy), nextNode, step, node)
            end
        end
    end
end

local function wayInsideTile(tile, fromRow, toRow, budget, extraCosts, groundCosts)
    local heap, bestCost, nodeBefore = newHeap(), {}, {}
    local target = {}
    target.x, target.y = nodePoint(tile, toRow)
    pushEntry(heap, 0, fromRow, 0, 0)
    while heap.n > 0 and not bestCost[toRow] do
        local node, cost, from = pullTop(heap)
        if not bestCost[node] then
            bestCost[node], nodeBefore[node] = cost, from
            if node ~= toRow then
                spreadSteps(heap, tile, node, cost, 0, target, bestCost, extraCosts, groundCosts)
                if extraCosts or groundCosts then
                    budget = budget - stepCountOf(tile, node % ON_FOOT)
                end
            end
        end
        budget = budget - 1
        if budget <= 0 then
            budget = yield()
        end
    end
    if not bestCost[toRow] then
        return nil, budget
    end
    local way, count = {}, 0
    local node = toRow
    while node ~= fromRow do
        count = count + 1
        way[count] = node
        node = nodeBefore[node]
    end
    for k = 1, (count - count % 2) / 2 do
        way[k], way[count + 1 - k] = way[count + 1 - k], way[k]
    end
    return way, budget, bestCost[toRow]
end

local function lastPieceExtra(tile, x, y, row, goal, budget)
    local function nearestNode(px, py)
        local nearest, nearestDistance = nil, huge
        for node = 1, tile.rows + tile.gates.points do
            local nodeX, nodeY = nodePoint(tile, node)
            local away = distance(px, py, nodeX, nodeY)
            if away < nearestDistance then
                nearest, nearestDistance = node, away
            end
        end
        return nearest, nearestDistance
    end
    local toNode, toGoal = nearestNode(goal.x, goal.y)
    local _, cost
    _, budget, cost = wayInsideTile(tile, row or nearestNode(x, y), toNode, budget)
    return (cost or huge) + toGoal - distance(x, y, goal.x, goal.y), budget
end

local function costGoalLengths(self, goal)
    for _, lengths in ipairs(self.costGoals or {}) do
        if isPlanFor(lengths, goal) then
            return lengths
        end
    end
    return nil
end

local function keepCostGoalLengths(self, lengths)
    local list = self.costGoals or {}
    self.costGoals = list
    table.insert(list, 1, lengths)
    list[MAX_COST_GOAL_LENGTHS + 1] = nil
end

local function lengthsOfNode(self, place, rows, backward)
    local lengths = self.source.ends and self.source.ends(place, backward)
    return lengths and #lengths == rows and lengths or nil
end

local function lengthsOfStart(self, tile, tilesToKeep, start, goal, budget)
    local lengths = start.key ~= goal.key and lengthsOfNode(self, start, tile.rows, false)
    if lengths then
        if self.stand and isSamePlace(self.stand, start) then
            self.stand.lengths, self.stand.job = lengths, nil
        end
        return lengths, budget
    end
    local withGoal = start.key == goal.key and goal or nil
    local keptStart = self.keptStart
    if keptStart and isSamePlace(keptStart.start, start) and (withGoal and keptStart.goal and isSamePlace(keptStart.goal, goal)
            or not (withGoal or keptStart.goal)) then
        return keptStart.lengths, budget
    end
    lengths, budget = lengthsFromStand(self, tile, tilesToKeep, start, withGoal, budget)
    self.keptStart = {start = copyOfPlace(start), goal = withGoal and copyOfPlace(goal), lengths = lengths}
    return lengths, budget
end

local function lengthsOfGoal(self, tile, tilesToKeep, goal, kept, budget)
    if not kept then
        kept = {key = goal.key, triangle = goal.triangle, x = goal.x, y = goal.y, into = lengthsOfNode(self, goal, tile.rows, true)}
        if not kept.into then
            kept.into, budget = lengthsToGates(self, tile, tilesToKeep, goal.triangle, goal.x, goal.y, nil, budget, true)
        end
        keepCostGoalLengths(self, kept)
    end
    return kept, budget
end

local function gateHead(target, key)
    local head = target.heads and target.heads[key]
    if head == nil then
        local source = target.routes.source
        if source.form ~= FarReader.FORM then
            readerResult(false, "the gate graph has a different form: the data and the addon are not from one build")
        end
        local bytes = source.far(key)
        local unpackedBytes = bytes and unzipped(bytes)
        head = bytes and readerResult(pcall(FarReader.head, unpackedBytes)) or false
        target.heads = target.heads or {}
        target.heads[key] = head
    end
    return head
end

local function pageOfNode(node)
    return (node - node % NODES_PER_TILE) / NODES_PER_TILE
end

local function searchGates(targets, heap, budget, spreadNode, arriveAtNodes, mostCost)
    local bestCost, nodeBefore, lowestPushed = Search.newPagedTable(), Search.newPagedTable(), Search.newPagedTable()
    local pairRows, pairCosts = {}, {}
    local costsOffTiles = bestCost[0]
    local rates = {swim = Search.SWIM, jump = Search.JUMP, pace = Search.PACE, mount = Search.MOUNT,
                   wet = Search.SWIM <= 1, high = readHighDrops, dry = skipWaterDrops}
    while heap.n > 0 and not costsOffTiles[GOAL_NODE] and heap.f[1] < (mostCost or huge) do
        local node, cost, from = pullTop(heap)
        budget = budget - 1
        local tileNumber = pageOfNode(node)
        local costsHere = bestCost[tileNumber]
        if not costsHere[node] then
            costsHere[node], nodeBefore[tileNumber][node] = cost, from
            if tileNumber > 0 then
                local row = node % NODES_PER_TILE
                local key = tileNumber % TILES_PER_MAP
                local target = targets[(tileNumber - key) / TILES_PER_MAP]
                local self, tileBase = target.routes, node - row
                local firstTileNumber = tileNumber - key
                local viaRouteGraph = target.viaRouteGraph or {}
                target.viaRouteGraph = viaRouteGraph
                if viaRouteGraph[key] == nil then
                    viaRouteGraph[key] = Search.avoiding() and self.source.areas and not isPlainTile(self, key) or not gateHead(target, key)
                end
                local isGate = true
                if viaRouteGraph[key] then
                    local tile = tileAt(self, key, true)
                    local extraCosts, groundCosts = extraCostsOf(self, tile)
                    spreadSteps(heap, tile, row, cost, tileBase, target, costsHere, extraCosts, groundCosts)
                    budget, isGate = budget - stepCountOf(tile, row % ON_FOOT), row <= tile.rows
                    local otherTile, otherRow
                    if isGate then
                        otherTile, otherRow = twinRow(self, tile, row)
                    end
                    local twinTileNumber = otherTile and firstTileNumber + otherTile.key
                    local twinNode = otherTile and twinTileNumber * NODES_PER_TILE + otherRow
                    if twinNode and not bestCost[twinTileNumber][twinNode] then
                        local over = cost + (tile.gates.jump[row] and Search.JUMP or 0) + crossingMountCost(tile, row, otherTile, otherRow)
                        pushEntry(heap, over + leastRest(target, nodePoint(tile, row)), twinNode, over, node)
                    end
                    if self.spent then
                        budget, self.spent = budget - FAR_READ_COST * self.spent, nil
                    end
                else
                    local head = gateHead(target, key)
                    local cx, cy = Route.corner(key)
                    local rowX, rowY = head.x, head.y
                    local pairCount = readerResult(pcall(FarReader.pairs, head, row, rates, pairRows, pairCosts))
                    local lowestHere = lowestPushed[tileNumber]
                    for k = 1, pairCount do
                        local otherNode, step = tileBase + pairRows[k], cost + pairCosts[k]
                        if not costsHere[otherNode] and step < (lowestHere[otherNode] or huge) then
                            lowestHere[otherNode] = step
                            pushEntry(heap, step + leastRest(target, cx + rowX[pairRows[k]], cy + rowY[pairRows[k]]), otherNode, step, node)
                        end
                    end
                    budget = budget - pairCount / 8
                    local otherKey = tileAcross(key, head.side[row])
                    local twinTileNumber = otherKey and gateHead(target, otherKey) and firstTileNumber + otherKey
                    local twinNode = twinTileNumber and twinTileNumber * NODES_PER_TILE + head.twin[row]
                    local over = cost + (head.jump[row] and Search.JUMP or 0)
                    over = over + (twinNode and mountCostBetween(head.ground[row], gateHead(target, otherKey).ground[head.twin[row]]) or 0)
                    if twinNode and not bestCost[twinTileNumber][twinNode] and over < (lowestPushed[twinTileNumber][twinNode] or huge) then
                        lowestPushed[twinTileNumber][twinNode] = over
                        pushEntry(heap, over + leastRest(target, cx + rowX[row], cy + rowY[row]), twinNode, over, node)
                    end
                end
                if isGate and key == target.key and target.lengths[row] then
                    pushEntry(heap, cost + target.lengths[row], GOAL_NODE, cost + target.lengths[row], node)
                end
                if isGate and arriveAtNodes then
                    budget = arriveAtNodes(target, key, row, node, cost, budget)
                end
            elseif spreadNode and node ~= GOAL_NODE then
                budget = spreadNode(node, cost, budget)
            end
        end
        if budget <= 0 then
            budget = yield()
        end
    end
    return bestCost, nodeBefore, budget
end

function Route.avoided_length(self, way, budget)
    local avoided, extraCostsByTile = 0, {}
    if not (Search.avoiding() and self.source.areas) then
        return avoided, budget
    end
    for i = 2, way.n do
        local ax, ay, bx, by = way.x[i - 1], way.y[i - 1], way.x[i], way.y[i]
        local length = distance(ax, ay, bx, by)
        local samples = math.ceil(length / AVOIDED_SAMPLE_LENGTH)
        for k = 1, samples do
            local part = (k - 0.5) / samples
            local x, y = ax + part * (bx - ax), ay + part * (by - ay)
            local key = Route.key(x, y)
            if extraCostsByTile[key] == nil then
                local chunks, classes = chunkClassesOf(self, key)
                extraCostsByTile[key] = chunks and Search.chunks(chunks, classes) or false
                budget = budget - AREAS_WORK
            end
            local extraCosts = extraCostsByTile[key]
            if extraCosts then
                local cornerX, cornerY = Route.corner(key)
                local row = math.min(math.floor((SIZE - (x - cornerX)) / CHUNK_SIZE), 15)
                local column = math.min(math.floor((SIZE - (y - cornerY)) / CHUNK_SIZE), 15)
                if extraCosts[16 * row + column + 1] > 0 then
                    avoided = avoided + length / samples
                end
            end
            budget = budget - 0.25
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    return avoided, budget
end

function Route.costs_to(self, place, backward, nodes, mostCost, budget)
    local costs = {}
    local tile = tileAt(self, place.key)
    if not tile then
        return costs, budget
    end
    local tilesToKeep, lengths, kept = {[place.key] = true}, nil, self.keptStart
    if backward then
        kept, budget = lengthsOfGoal(self, tile, tilesToKeep, place, costGoalLengths(self, place), budget)
        lengths = kept.into
    elseif kept and isSamePlace(kept.start, place) then
        lengths = kept.lengths
    else
        lengths, budget = lengthsOfStart(self, tile, tilesToKeep, place, {}, budget)
    end
    local area, goals, nodesOfTile, nodeLengths = nil, {}, {}, {}
    for node in pairs(nodes) do
        if node.key == place.key then
            nodesOfTile[#nodesOfTile + 1] = node
        end
    end
    table.sort(nodesOfTile, function(first, second)
        return first.x < second.x or first.x == second.x and first.y < second.y
    end)
    for k, node in ipairs(nodesOfTile) do
        goals[k] = {1, node.triangle, node.x, node.y}
    end
    if goals[1] then
        area, budget = areaOf(self, tile, tilesToKeep, budget)
    end
    if area then
        local goalLengths
        goalLengths, budget = Search.lengths(area, 1, place.triangle, place.x, place.y, goals, budget, backward)
        for k, node in ipairs(nodesOfTile) do
            nodeLengths[node] = goalLengths[k]
        end
    end
    local heap = newHeap()
    for row = 1, tile.rows do
        if lengths[row] then
            local x, y = nodePoint(tile, row)
            pushEntry(heap, lengths[row] + distance(x, y, place.x, place.y), place.key * NODES_PER_TILE + row, lengths[row], START_NODE)
        end
    end
    local everyTile = setmetatable({}, {__index = function() return true end})
    local target = {routes = self, x = place.x, y = place.y, lengths = {}, withoutDrops = backward}
    target.viaRouteGraph = backward and everyTile or nil
    local bestCost, _
    bestCost, _, budget = searchGates({[0] = target}, heap, budget, nil, nil, 2 * mostCost)
    for node in pairs(nodes) do
        local least = nodeLengths[node] or huge
        local tileBase, costsHere = node.key * NODES_PER_TILE, bestCost[node.key]
        for k = 1, #node.ends, 2 do
            local row = tileBase + node.ends[k]
            local cost = costsHere[row] or costsHere[row + ON_FOOT]
            if cost and cost + node.ends[k + 1] * UNITS_PER_END_COST < least then
                least = cost + node.ends[k + 1] * UNITS_PER_END_COST
            end
        end
        costs[node] = least <= mostCost and least or huge
        budget = budget - #node.ends / 32
        if budget <= 0 then
            budget = yield()
        end
    end
    forgetFarTiles(self)
    return costs, budget
end

local function lengthsOfStop(target, node, backward, budget)
    local name = backward and "into" or "out"
    if node[name] == nil then
        local self, head = target.routes, gateHead(target, node.key)
        node[name] = head and lengthsOfNode(self, node, head.rows, backward) or false
        local tile = head and not node[name] and tileAt(self, node.key)
        if tile then
            node[name], budget = lengthsToGates(self, tile, {[node.key] = true}, node.triangle, node.x, node.y, nil, budget, backward)
        end
    end
    return node[name], budget
end

local function canReachGoal(network, goalTarget, goalTile, startTile, lengthsFromStart, budget)
    local self, groundsFrom = goalTarget.routes, {[0] = true}
    local function reachesGoal()
        local reached = groundsReachedFrom(self, groundsFrom)
        for row = 1, goalTile.rows do
            if goalTarget.lengths[row] and reached[goalTile.gates.ground[row]] then
                return true
            end
        end
        for _, node in ipairs(goalTarget.nodes[goalTile.key] or {}) do
            if goalTarget.lengths[-node.id] then
                return true
            end
        end
        return false
    end
    if reachesGoal() then
        return true, budget
    end
    for row = 1, startTile and startTile.rows or 0 do
        if lengthsFromStart[row] then
            groundsFrom[startTile.gates.ground[row]] = true
        end
    end
    for _, node in ipairs(network.nodes) do
        if node.target == goalTarget then
            local tile, lengths = tileAt(self, node.key, true), nil
            lengths, budget = lengthsOfStop(goalTarget, node, false, budget)
            for row = 1, tile and lengths and tile.rows or 0 do
                if lengths[row] then
                    groundsFrom[tile.gates.ground[row]] = true
                end
            end
            budget, self.spent = budget - FAR_READ_COST * (self.spent or 0) - (tile and tile.rows or 0) / 8, nil
            if budget <= 0 then
                budget = yield()
            end
        end
    end
    forgetFarTiles(self)
    return reachesGoal(), budget
end

function Route.travel(network, start, goal, budget, mostCost)
    local targets, nodes = network.targets, network.nodes
    local startTarget, goalTarget, startNode, goalNode = targets[0], targets[network.goalSide], nil, nil
    local heap = newHeap()
    local function pushNode(node, cost, from)
        if node.rest < huge then
            pushEntry(heap, cost + node.rest, node.number + GOAL_NODE, cost, from)
        end
    end
    for _, node in ipairs(nodes) do
        startNode = startNode or node.target == startTarget and isSamePlace(node, start) and node
        goalNode = goalNode or node.target == goalTarget and isSamePlace(node, goal) and node
    end
    goalTarget.lengths = {}
    local goalTile, startTile, lengthsFromStart
    if not goal.triangle then
        goalTile, goalTarget.key = tileAt(goalTarget.routes, goal.key), goal.key
        for row = 1, goalTile and goalTile.rows or 0 do
            local gateX, gateY = nodePoint(goalTile, row)
            goalTarget.lengths[row] = distance(gateX, gateY, goal.x, goal.y)
        end
        for _, node in ipairs(goalTarget.nodes[goal.key] or {}) do
            goalTarget.lengths[-node.id] = distance(node.x, node.y, goal.x, goal.y)
        end
    elseif not goalNode then
        goalTile = tileAt(goalTarget.routes, goal.key)
        if not goalTile then
            return nil, budget
        end
        local kept
        kept, budget = lengthsOfGoal(goalTarget.routes, goalTile, {[goal.key] = true}, goal,
                costGoalLengths(goalTarget.routes, goal), budget)
        goalTarget.key, goalTarget.lengths = goal.key, kept.into
    end
    if startNode then
        pushNode(startNode, 0, START_NODE)
    else
        local self, isOneMap = startTarget.routes, startTarget == goalTarget
        startTile = tileAt(self, start.key)
        if not startTile then
            return nil, budget
        end
        lengthsFromStart, budget = lengthsOfStart(self, startTile, {[start.key] = true}, start, isOneMap and goal or {}, budget)
        for row = 1, startTile.rows do
            if lengthsFromStart[row] then
                pushEntry(heap, lengthsFromStart[row] + leastRest(startTarget, nodePoint(startTile, row)),
                        start.key * NODES_PER_TILE + row, lengthsFromStart[row], START_NODE)
            end
        end
        for _, node in ipairs(startTarget.nodes[start.key] or {}) do
            if lengthsFromStart[-node.id] then
                pushNode(node, lengthsFromStart[-node.id], START_NODE)
            end
        end
        if isOneMap and lengthsFromStart[startTile.rows + 1] then
            pushEntry(heap, lengthsFromStart[startTile.rows + 1], GOAL_NODE, lengthsFromStart[startTile.rows + 1], START_NODE)
        end
    end
    if goalTile and not (lengthsFromStart and startTarget == goalTarget and lengthsFromStart[startTile.rows + 1]) then
        local connected
        connected, budget = canReachGoal(network, goalTarget, goalTile, startTarget == goalTarget and startTile, lengthsFromStart, budget)
        if not connected and goal.triangle then
            return nil, budget
        elseif not connected then
            goalTile, goalTarget.key = nil, nil
        end
    end

    local function spreadNode(number, cost, budgetLeft)
        local node = nodes[number - GOAL_NODE]
        local target = node.target
        local toGoal = node == goalNode and 0 or target == goalTarget and node.key == goal.key and goalTarget.lengths[-node.id]
                or target == goalTarget and not (goalTile or goal.triangle) and distance(node.x, node.y, goal.x, goal.y)
        if toGoal then
            pushEntry(heap, cost + toGoal, GOAL_NODE, cost + toGoal, number)
        end
        for _, ride in ipairs(node.rides) do
            pushNode(ride.to, cost + ride.cost, number)
        end
        for _, other in ipairs(target.nodes[node.key]) do
            local walkCost = other ~= node and network.walk(node, other)
            if walkCost then
                pushNode(other, cost + walkCost, number)
            end
        end
        local lengths
        lengths, budgetLeft = lengthsOfStop(target, node, false, budgetLeft)
        local head, cx, cy = gateHead(target, node.key), Route.corner(node.key)
        for row = 1, lengths and head.rows or 0 do
            if lengths[row] then
                pushEntry(heap, cost + lengths[row] + leastRest(target, cx + head.x[row], cy + head.y[row]),
                        (target.side * TILES_PER_MAP + node.key) * NODES_PER_TILE + row, cost + lengths[row], number)
            end
        end
        return budgetLeft - (lengths and head.rows / 8 or 0)
    end
    local function arriveAtNodes(target, key, row, gate, cost, budgetLeft)
        for _, node in ipairs(target.nodes[key] or {}) do
            local lengths
            lengths, budgetLeft = lengthsOfStop(target, node, true, budgetLeft)
            if lengths and lengths[row] then
                pushNode(node, cost + lengths[row], gate)
            end
        end
        return budgetLeft
    end
    local bestCost, nodeBefore
    bestCost, nodeBefore, budget = searchGates(targets, heap, budget, spreadNode, arriveAtNodes, mostCost)
    for _, target in pairs(targets) do
        forgetFarTiles(target.routes)
    end
    local costsOffTiles, nodesBeforeOffTiles = bestCost[0], nodeBefore[0]
    if not costsOffTiles[GOAL_NODE] then
        return nil, budget
    end
    local steps, number = {}, nodesBeforeOffTiles[GOAL_NODE]
    while number ~= START_NODE do
        if number < NODES_PER_TILE then
            local numberBefore = nodesBeforeOffTiles[number]
            local node, before = nodes[number - GOAL_NODE], nodes[numberBefore - GOAL_NODE]
            local step = {node = node, cost = costsOffTiles[number]}
            for _, ride in ipairs(before and before.rides or {}) do
                if ride.to == node and math.abs(costsOffTiles[numberBefore] + ride.cost - costsOffTiles[number]) < 1 then
                    step.ride = ride
                end
            end
            table.insert(steps, 1, step)
        end
        number = nodeBefore[pageOfNode(number)][number]
    end
    local travel = {cost = costsOffTiles[GOAL_NODE], steps = steps}
    if goalTile and not goal.triangle and not mostCost then
        local last = nodesBeforeOffTiles[GOAL_NODE]
        local row = last >= NODES_PER_TILE and last % NODES_PER_TILE or nil
        local node = nodes[last - GOAL_NODE]
        local x, y = node and node.x, node and node.y
        if row then
            x, y = nodePoint(goalTile, row)
        end
        travel.extra, budget = lastPieceExtra(goalTile, x, y, row, goal, budget)
    end
    return travel, budget
end

local function corridorOfGuide(self, budget)
    local guide = self.guide
    if not guide then
        return nil, budget
    end
    return Search.corridor(guide.x, guide.y, guide.n, FIRST_PART_CORRIDOR_WIDTH, budget)
end
local function plan(self, start, goal, budget, full, adjustStates, costOnly)
    budget = budget or huge
    local keptEarly = self.keptEarly
    self.keptEarly = nil
    local goalX, goalY = goal.x, goal.y
    local startTile = tileAt(self, start.key)
    local goalTile = tileAt(self, goal.key)
    if not startTile or not goalTile then
        return {found = false}, budget
    end
    local tilesToKeep = {[start.key] = true, [goal.key] = true}

    local result = {found = true, n = 0, x = {}, y = {}, triangles = {}, triangleKeys = {}, near = 0,
                 jumps = 0, jumpX = {}, jumpY = {}, falls = 0, fallX = {}, fallY = {}, landX = {}, landY = {}, fallLine = {},
                 talls = 0, tallX = {}, tallY = {}, lifts = 0, liftX = {}, liftY = {}, liftSteps = {},
                 insides = 0, insideFrom = {}, insideTo = {}, insideGoesOn = false, waterAtStart = 0, waterAtEnd = 0, onlyWater = true}
    if isSamePlace(start, goal) then
        result.n, result.near, result.length, result.cost = 1, 1, 0, 0
        result.x[1], result.y[1], result.triangles[1], result.triangleKeys[1] = goalX, goalY, goal.triangle, goal.key
        return result, budget
    end
    local keptLengths = self.kept
    if keptLengths and not isPlanFor(keptLengths, goal) then
        keptLengths = nil
        if not costOnly then
            self.kept = nil
        end
    end
    keptLengths = keptLengths or costGoalLengths(self, goal)
    local lineLength, costAboveLength = 0, 0
    local liftStepsOf = {}
    local function addLiftOrDive(startX, startY, endX, endY, isDive)
        result.liftSteps[#result.liftSteps + 1] = {startX, startY, endX, endY, isDive}
        if not (isDive and result.diveEndX and distance(result.diveEndX, result.diveEndY, startX, startY) <= DIVE_MARK_GAP) then
            result.lifts = result.lifts + 1
            result.liftX[result.lifts], result.liftY[result.lifts] = startX, startY
        end
        if isDive then
            result.diveEndX, result.diveEndY = endX, endY
        else
            result.diveEndX, result.diveEndY = nil, nil
        end
    end
    local function addPoint(x, y, triangle, key)
        local count = result.n
        triangle, key = triangle and key and triangle or false, triangle and key or false
        if count == 0 or result.x[count] ~= x or result.y[count] ~= y then
            if count > 0 then
                lineLength = lineLength + distance(result.x[count], result.y[count], x, y)
            end
            result.n = count + 1
            result.x[count + 1], result.y[count + 1] = x, y
            result.triangles[count + 1], result.triangleKeys[count + 1] = triangle, key
        elseif result.triangles[count] ~= triangle or result.triangleKeys[count] ~= key then
            result.triangles[count], result.triangleKeys[count] = false, false
        end
    end
    local function keyOfAreaTile(area, tileNumber)
        return area and tileNumber and area.ox[tileNumber] and Route.key(area.ox[tileNumber], area.oy[tileNumber])
    end
    local function addPath(path, reversed, area)
        local first = reversed and path.n or 1
        addPoint(path.x[first], path.y[first], path.triangle and path.triangle[first], keyOfAreaTile(area, path.tile and path.tile[first]))
        Search.addInsidesOf(result, path, lineLength, reversed)
        for k = reversed and path.n or 1, reversed and 1 or path.n, reversed and -1 or 1 do
            addPoint(path.x[k], path.y[k], path.triangle and path.triangle[k], keyOfAreaTile(area, path.tile and path.tile[k]))
        end
        if path.cost and path.length then
            costAboveLength = costAboveLength + path.cost - path.length
        end
        for k = 1, path.marks do
            if path.markJump[k] then
                result.jumps = result.jumps + 1
                result.jumpX[result.jumps], result.jumpY[result.jumps] = path.markX[k], path.markY[k]
            end
        end
        for k = 1, path.drops or 0 do
            local pointIndex = path.dropAt[k]
            local fallIndex, landIndex = reversed and pointIndex + 1 or pointIndex, reversed and pointIndex or pointIndex + 1
            result.falls = result.falls + 1
            result.fallX[result.falls], result.fallY[result.falls], result.landX[result.falls],
                    result.landY[result.falls] = path.x[fallIndex], path.y[fallIndex], path.x[landIndex], path.y[landIndex]
            result.fallLine[result.falls] = path.dropLine and path.dropLine[k]
            if path.dropJump and path.dropJump[k] then
                result.jumps = result.jumps + 1
                result.jumpX[result.jumps], result.jumpY[result.jumps] = path.x[fallIndex], path.y[fallIndex]
            end
            if path.dropTall and path.dropTall[k] then
                result.talls = result.talls + 1
                result.tallX[result.talls], result.tallY[result.talls] = path.x[fallIndex], path.y[fallIndex]
            end
        end
        local stepsBefore = #result.liftSteps
        for k = reversed and path.drops or 1, reversed and 1 or path.drops or 0, reversed and -1 or 1 do
            local isDive = path.dropDive and path.dropDive[k]
            if isDive or path.dropLift and path.dropLift[k] then
                local pointIndex = path.dropAt[k]
                local fallIndex, landIndex = reversed and pointIndex + 1 or pointIndex, reversed and pointIndex or pointIndex + 1
                addLiftOrDive(path.x[fallIndex], path.y[fallIndex], path.x[landIndex], path.y[landIndex], isDive)
            end
        end
        liftStepsOf[path] = #result.liftSteps - stepsBefore
    end

    local keptPlan = self.near
    if keptPlan and not (keptPlan.key == goal.key and keptPlan.triangle == goal.triangle and keptPlan.x == goalX
            and keptPlan.y == goalY) then
        keptPlan = nil
    end
    local function lineThroughRoot(pathFromRoot)
        addPath(pathFromRoot, true, keptPlan.area)
        result.near = result.n
        local rootAlong = keptPlan.along[keptPlan.root]
        for k = 1, keptPlan.insides do
            local from, to = math.max(keptPlan.insideFrom[k], rootAlong), keptPlan.insideTo[k]
            if result.insideGoesOn and to > rootAlong and from - rootAlong < 1 then
                result.insideTo[result.insides] = lineLength + to - rootAlong
            else
                Search.addInside(result, lineLength + from - rootAlong, lineLength + to - rootAlong)
            end
        end
        for k = keptPlan.root + 1, keptPlan.first do
            addPoint(keptPlan.fx[k], keptPlan.fy[k], keptPlan.fg[k], keyOfAreaTile(keptPlan.area, keptPlan.ft[k]))
        end
        for k = 1, keptPlan.hops do
            if keptPlan.hop[k] >= keptPlan.along[keptPlan.root] then
                result.jumps = result.jumps + 1
                result.jumpX[result.jumps], result.jumpY[result.jumps] = keptPlan.hopX[k], keptPlan.hopY[k]
            end
        end
        for k = 1, keptPlan.falls do
            if keptPlan.fallAt[k] >= keptPlan.root then
                result.falls = result.falls + 1
                result.fallX[result.falls], result.fallY[result.falls], result.landX[result.falls],
                        result.landY[result.falls] = keptPlan.fallX[k], keptPlan.fallY[k], keptPlan.landX[k], keptPlan.landY[k]
                result.fallLine[result.falls] = keptPlan.fallLine[k]
                if keptPlan.fallJump[k] then
                    result.jumps = result.jumps + 1
                    result.jumpX[result.jumps], result.jumpY[result.jumps] = keptPlan.fallX[k], keptPlan.fallY[k]
                end
                if keptPlan.fallTall[k] then
                    result.talls = result.talls + 1
                    result.tallX[result.talls], result.tallY[result.talls] = keptPlan.fallX[k], keptPlan.fallY[k]
                end
            end
        end
        for k = keptPlan.falls, 1, -1 do
            if (keptPlan.fallLift[k] or keptPlan.fallDive[k]) and keptPlan.fallAt[k] >= keptPlan.root then
                addLiftOrDive(keptPlan.fallX[k], keptPlan.fallY[k], keptPlan.landX[k], keptPlan.landY[k], keptPlan.fallDive[k])
            end
        end
        for k = 1, keptPlan.n do
            addPoint(keptPlan.px[k], keptPlan.py[k], keptPlan.pt[k], keptPlan.pk[k])
        end
        for k = 1, keptPlan.jumps do
            result.jumps = result.jumps + 1
            result.jumpX[result.jumps], result.jumpY[result.jumps] = keptPlan.jumpX[k], keptPlan.jumpY[k]
        end
        for k = 1, keptPlan.talls do
            result.talls = result.talls + 1
            result.tallX[result.talls], result.tallY[result.talls] = keptPlan.tallX[k], keptPlan.tallY[k]
        end
        for _, step in ipairs(keptPlan.tailLiftSteps) do
            addLiftOrDive(step[1], step[2], step[3], step[4], step[5])
        end
        for _, drop in ipairs(keptPlan.tail) do
            result.falls = result.falls + 1
            result.fallX[result.falls], result.fallY[result.falls], result.landX[result.falls], result.landY[result.falls] = drop[1],
                    drop[2], drop[3], drop[4]
            result.fallLine[result.falls] = drop[5]
        end
        result.length, result.cost = lineLength, nil
    end
    if keptPlan and not full and costOnly and not isSamePlace(keptPlan.start, start) then
        local keptStart = keptPlan.start
        local walked = Route.follow(self, start.x, start.y, keptStart, distance(start.x, start.y, keptStart.x, keptStart.y), true)
        if not walked or walked.key ~= start.key or walked.triangle ~= start.triangle then
            keptPlan, self.near = nil, nil
        end
    end
    if keptPlan and not full and keptPlan.number[start.key] then
        local startNumber = keptPlan.number[start.key]
        local keptSearch, pathFromRoot = keptPlan.search
        local lengthAlong, distanceFromMatchedPoint = keptPlan.at, 0
        for attempt = 1, 3 do
            if not keptSearch then
                keptPlan.search = nil
                keptPlan.root = rootFor(keptPlan, lengthAlong)
                keptSearch = Search.keep(keptPlan.area, keptPlan.ft[keptPlan.root], keptPlan.fg[keptPlan.root], keptPlan.fx[keptPlan.root],
                        keptPlan.fy[keptPlan.root], true, nil, not (keptPlan.goal and keptPlan.root == keptPlan.first))
                keptPlan.search = keptSearch
            end
            local statesBefore = keptSearch.states
            pathFromRoot, budget = Search.from(keptSearch, startNumber, start.triangle, start.x, start.y, budget, adjustStates
                    and math.min(MAX_KEPT_STATES, (keptSearch.busy and 0 or statesBefore) + adjustStates) or MAX_KEPT_STATES)
            local root = keptPlan.root
            if pathFromRoot.found then
                lengthAlong = math.max(keptPlan.along[root] - pathFromRoot.length, 0)
                distanceFromMatchedPoint = distance(start.x, start.y, pointAlongKeptLine(keptPlan, lengthAlong))
                local metAlong, pathLengthToMeet = departureLengths(keptPlan, root, pathFromRoot)
                if metAlong then
                    distanceFromMatchedPoint = distance(start.x, start.y,
                            pointAlongKeptLine(keptPlan, math.max(metAlong - (pathFromRoot.length - pathLengthToMeet), 0)))
                    lengthAlong = math.max(lengthAlong, metAlong)
                end
                if root < keptPlan.first and (metAlong or pathFromRoot.length < 1.5 * FULL_PLAN_LENGTH_AHEAD) and attempt < 3 then
                    keptSearch = nil
                else
                    break
                end
            elseif keptSearch.states > MAX_KEPT_STATES and (statesBefore > MAX_KEPT_STATES / 2 or rootFor(keptPlan, lengthAlong) ~= root)
                    and attempt < 3 then
                keptSearch = nil
            else
                break
            end
        end
        keptPlan.at = lengthAlong
        local root = keptPlan.root
        local usable = pathFromRoot.found
        if usable and keptPlan.direct then
            usable = (keptPlan.plain or root == keptPlan.first) and pathFromRoot.cost + keptPlan.cost[root] <= (keptPlan.area.least or 1)
                    * leastOutAndBack(startTile, start, goal)
        end
        if usable and not (keptPlan.goal and root == keptPlan.first) then
            usable = pathFromRoot.length >= FULL_PLAN_LENGTH_AHEAD
        end
        if usable then
            lineThroughRoot(pathFromRoot)
            if costOnly then
                local jumpCostAfterRoot = keptPlan.cost[root] - (keptPlan.length - keptPlan.along[root])
                result.cost = result.length + costAboveLength + jumpCostAfterRoot + keptPlan.above
                keptPlan.start = copyOfPlace(start)
            end
            result.again = not (keptPlan.direct and root == keptPlan.first)
                    and (distanceFromMatchedPoint > FULL_PLAN_DISTANCE_FROM_LINE
                    or pathFromRoot.length > keptPlan.along[root] + FULL_PLAN_DISTANCE_FROM_LINE)
            return result, budget
        end
    end
    if adjustStates then
        return {found = false, missed = true}, budget
    end
    keptPlan = nil
    if not costOnly then
        self.near = nil
    end
    local search
    local function rememberSearch(firstPath, tileNumbers, inOneTile, endsAtGoal)
        if firstPath.second or self.noKeptSearch then
            return
        end
        keptPlan = {key = goal.key, triangle = goal.triangle, x = goalX, y = goalY, start = copyOfPlace(start), area = search.area,
                number = tileNumbers,
                direct = inOneTile, goal = endsAtGoal, at = 0, above = costAboveLength - (firstPath.cost - firstPath.length),
                first = 0, fx = {}, fy = {}, ft = {}, fg = {}, along = {}, cost = {}, length = firstPath.length,
                hops = 0, hop = {}, hopX = {}, hopY = {},
                falls = 0, fallX = {}, fallY = {}, landX = {}, landY = {}, fallJump = {}, fallLine = {}, fallTall = {},
                fallLift = {}, fallDive = {}, fallAt = {}, n = result.n - result.near, px = {}, py = {}, pt = {}, pk = {},
                jumps = 0, jumpX = {}, jumpY = {}, talls = 0, tallX = {}, tallY = {}, tailLiftSteps = {}, tail = {},
                insides = result.insides, insideFrom = result.insideFrom, insideTo = result.insideTo}
        local lengthTo = {0}
        for i = 2, firstPath.n do
            lengthTo[i] = lengthTo[i - 1] + distance(firstPath.x[i - 1], firstPath.y[i - 1], firstPath.x[i], firstPath.y[i])
        end
        local function putFirstPoint(x, y, tileNumber, triangle, pathLength)
            local k = keptPlan.first + 1
            keptPlan.first = k
            keptPlan.fx[k], keptPlan.fy[k], keptPlan.ft[k], keptPlan.fg[k], keptPlan.along[k] = x, y, tileNumber, triangle,
                    firstPath.length - pathLength
        end
        local stopIndex, firstIndexOf = firstPath.stops, {}
        for i = firstPath.n, 1, -1 do
            while stopIndex > 0 and firstPath.stopAt[stopIndex] >= i do
                putFirstPoint(firstPath.stopX[stopIndex], firstPath.stopY[stopIndex], firstPath.stopTile[stopIndex],
                        firstPath.stopTriangle[stopIndex],
                    lengthTo[firstPath.stopAt[stopIndex]] + distance(firstPath.x[firstPath.stopAt[stopIndex]],
                            firstPath.y[firstPath.stopAt[stopIndex]], firstPath.stopX[stopIndex], firstPath.stopY[stopIndex]))
                stopIndex = stopIndex - 1
            end
            putFirstPoint(firstPath.x[i], firstPath.y[i], firstPath.tile[i], firstPath.triangle[i], lengthTo[i])
            firstIndexOf[i] = keptPlan.first
        end
        local leapCount, tallCount = 0, 0
        for k = 1, firstPath.marks do
            if firstPath.markJump[k] then
                local pointIndex = firstPath.markAt[k]
                keptPlan.hops = keptPlan.hops + 1
                keptPlan.hop[keptPlan.hops] = firstPath.length - (lengthTo[pointIndex]
                        + distance(firstPath.x[pointIndex], firstPath.y[pointIndex], firstPath.markX[k], firstPath.markY[k]))
                keptPlan.hopX[keptPlan.hops], keptPlan.hopY[keptPlan.hops] = firstPath.markX[k], firstPath.markY[k]
            end
        end
        for k = 1, firstPath.drops or 0 do
            local pointIndex = firstPath.dropAt[k]
            keptPlan.falls = keptPlan.falls + 1
            keptPlan.fallX[keptPlan.falls], keptPlan.fallY[keptPlan.falls], keptPlan.landX[keptPlan.falls],
                    keptPlan.landY[keptPlan.falls] = firstPath.x[pointIndex + 1], firstPath.y[pointIndex + 1], firstPath.x[pointIndex],
                    firstPath.y[pointIndex]
            keptPlan.fallLine[keptPlan.falls] = firstPath.dropLine and firstPath.dropLine[k]
            keptPlan.fallAt[keptPlan.falls] = firstIndexOf[pointIndex + 1]
            if firstPath.dropJump and firstPath.dropJump[k] then
                keptPlan.fallJump[keptPlan.falls], leapCount = true, leapCount + 1
            end
            if firstPath.dropTall and firstPath.dropTall[k] then
                keptPlan.fallTall[keptPlan.falls], tallCount = true, tallCount + 1
            end
            keptPlan.fallLift[keptPlan.falls] = firstPath.dropLift and firstPath.dropLift[k]
            keptPlan.fallDive[keptPlan.falls] = firstPath.dropDive and firstPath.dropDive[k]
        end
        local jumpsAfter = 0
        for k = keptPlan.first, 1, -1 do
            while jumpsAfter < keptPlan.hops and keptPlan.hop[jumpsAfter + 1] >= keptPlan.along[k] do
                jumpsAfter = jumpsAfter + 1
            end
            keptPlan.cost[k] = keptPlan.length - keptPlan.along[k] + Search.JUMP * jumpsAfter
        end
        keptPlan.plain = math.abs(firstPath.cost - keptPlan.cost[1]) < 1
        budget = budget - keptPlan.first / 8
        if budget <= 0 then
            budget = yield()
        end
        for k = result.near + 1, result.n do
            keptPlan.px[k - result.near], keptPlan.py[k - result.near] = result.x[k], result.y[k]
            local tailIndex = k - result.near
            keptPlan.pt[tailIndex], keptPlan.pk[tailIndex] = result.triangles[k], result.triangleKeys[k]
        end
        for k = keptPlan.hops + leapCount + 1, result.jumps do
            keptPlan.jumps = keptPlan.jumps + 1
            keptPlan.jumpX[keptPlan.jumps], keptPlan.jumpY[keptPlan.jumps] = result.jumpX[k], result.jumpY[k]
        end
        for k = tallCount + 1, result.talls do
            keptPlan.talls = keptPlan.talls + 1
            keptPlan.tallX[keptPlan.talls], keptPlan.tallY[keptPlan.talls] = result.tallX[k], result.tallY[k]
        end
        for k = (liftStepsOf[firstPath] or 0) + 1, #result.liftSteps do
            keptPlan.tailLiftSteps[#keptPlan.tailLiftSteps + 1] = result.liftSteps[k]
        end
        for k = (firstPath.drops or 0) + 1, result.falls do
            keptPlan.tail[#keptPlan.tail + 1] = {result.fallX[k], result.fallY[k], result.landX[k], result.landY[k], result.fallLine[k]}
        end
        keptPlan.root = keptPlan.first
        if search.states > MAX_KEPT_STATES then
            local corridor = search.corridor
            search = nil
            keptPlan.root = rootFor(keptPlan, 0)
            if keptPlan.root == keptPlan.first then
                return
            end
            search = Search.keep(keptPlan.area, keptPlan.ft[keptPlan.root], keptPlan.fg[keptPlan.root], keptPlan.fx[keptPlan.root],
                    keptPlan.fy[keptPlan.root], true, corridor, true)
            local pathFromRoot
            pathFromRoot, budget = Search.from(search, tileNumbers[start.key], start.triangle, start.x, start.y, budget, MAX_KEPT_STATES)
            if not pathFromRoot.found then
                return
            end
            result.n, result.x, result.y, result.triangles, result.triangleKeys = 0, {}, {}, {}, {}
            result.jumps, result.jumpX, result.jumpY = 0, {}, {}
            result.talls, result.tallX, result.tallY, result.lifts, result.liftX, result.liftY = 0, {}, {}, 0, {}, {}
            result.liftSteps, result.diveEndX, result.diveEndY = {}, nil, nil
            result.falls, result.fallX, result.fallY, result.landX, result.landY, result.fallLine = 0, {}, {}, {}, {}, {}
            result.insides, result.insideFrom, result.insideTo, result.insideGoesOn = 0, {}, {}, false
            lineLength = 0
            local cost = result.cost
            lineThroughRoot(pathFromRoot)
            result.cost = cost
        end
        keptPlan.search = search
        self.near = keptPlan
    end

    local function pathToStart(keptSearch, tileNumber, stateLimit, resume, costLimit)
        local path
        path, budget = Search.from(keptSearch, tileNumber, start.triangle, start.x, start.y, budget, stateLimit, resume, costLimit)
        return path
    end

    if start.key == goal.key then
        local tileArea
        if distance(start.x, start.y, goalX, goalY) <= leastOutAndBack(startTile, start, goal) then
            tileArea, budget = areaOf(self, startTile, tilesToKeep, budget)
        end
        if tileArea then
            search = Search.keep(tileArea, 1, goal.triangle, goalX, goalY, true)
            local mostCost = (tileArea.least or 1) * leastOutAndBack(startTile, start, goal)
            local directPath = pathToStart(search, 1, nil, nil, mostCost + 1)
            if directPath.found and directPath.cost <= mostCost then
                addPath(directPath, true, search.area)
                result.near, result.length, result.cost = result.n, lineLength, directPath.cost
                rememberSearch(directPath, {[goal.key] = 1}, true, true)
                return result, budget
            end
            search = nil
        end
    end

    local startBlockY = start.key % 64
    local startBlockX = (start.key - startBlockY) / 64
    local function fourTileArea(dx, dy)
        local area, tileNumbers, complete = Search.area(), {}, true
        local tiles = {}
        for k = 0, 3 do
            local blockX, blockY = startBlockX + (k % 2) * dx, startBlockY + (k - k % 2) / 2 * dy
            local tile = blockX >= 0 and blockX <= 63 and blockY >= 0 and blockY <= 63 and tileAt(self, blockX * 64 + blockY)
            if tile then
                tilesToKeep[tile.key] = true
                tiles[#tiles + 1] = tile
            end
        end
        for k = 1, #tiles do
            local tile = tiles[k]
            local mesh
            mesh, budget = readMesh(self, tile, tilesToKeep, budget)
            if mesh then
                tileNumbers[tile.key] = Search.add(area, mesh, tile.cx, tile.cy)
                budget = Search.drops(area, tileNumbers[tile.key], tile.gates, budget)
            else
                complete = false
            end
        end
        for k = 1, #tiles do
            local tile = tiles[k]
            for side = 1, 3, 2 do
                local otherKey = tileAcross(tile.key, side)
                if tileNumbers[tile.key] and otherKey and tileNumbers[otherKey] then
                    budget = Search.join(area, tileNumbers[tile.key], tileNumbers[otherKey], tile.gates, budget)
                end
            end
        end
        return area, tileNumbers, complete, tiles
    end
    local localX, localY = start.x - startTile.cx, start.y - startTile.cy
    local nearDx, nearDy = localY < SIZE / 2 and 1 or -1, localX < SIZE / 2 and 1 or -1

    local earlyArea
    if keptEarly and not costOnly and isSamePlace(keptEarly.start, start) and isSamePlace(keptEarly.goal, goal) then
        earlyArea = keptEarly.area
        for k = 1, #earlyArea.members do
            tilesToKeep[earlyArea.members[k].key] = true
        end
    elseif not self.coarse then
        local goalBlockY = goal.key % 64
        local towardX, towardY = (goal.key - goalBlockY) / 64 - startBlockX, goalBlockY - startBlockY
        if towardX * towardX <= 1 and towardY * towardY <= 1 then
            local dx, dy = towardX ~= 0 and towardX or nearDx, towardY ~= 0 and towardY or nearDy
            local originX, originY = startTile.cx - (dy > 0 and SIZE or 0), startTile.cy - (dx > 0 and SIZE or 0)
            local function distanceToRim(x, y)
                return math.min(x - originX, originX + 2 * SIZE - x, y - originY, originY + 2 * SIZE - y)
            end
            local leavingBound = distanceToRim(start.x, start.y) + distanceToRim(goalX, goalY)
            if distance(start.x, start.y, goalX, goalY) <= leavingBound then
                local area, tileNumbers, complete, tiles = fourTileArea(dx, dy)
                earlyArea = {dx = dx, dy = dy, block = area, number = tileNumbers, members = tiles}
                if complete and tileNumbers[start.key] and tileNumbers[goal.key] then
                    local corridor
                    corridor, budget = corridorOfGuide(self, budget)
                    search = Search.keep(area, tileNumbers[goal.key], goal.triangle, goalX, goalY, true, corridor)
                    local directPath = pathToStart(search, tileNumbers[start.key], MAX_EARLY_AREA_STATES)
                    if directPath.found and directPath.cost <= (area.least or 1) * leavingBound then
                        addPath(directPath, true, search.area)
                        result.near, result.length, result.cost = result.n, lineLength, directPath.cost
                        rememberSearch(directPath, tileNumbers, false, true)
                        forgetFarTiles(self)
                        return result, budget
                    end
                    if directPath.found then
                        earlyArea.search, earlyArea.route = search, directPath
                    elseif search.states > MAX_EARLY_AREA_STATES then
                        earlyArea.stopped = search
                    end
                    search = nil
                end
            end
        end
    end

    local lengthsFromStart
    lengthsFromStart, budget = lengthsOfStart(self, startTile, tilesToKeep, start, goal, budget)
    keptLengths, budget = lengthsOfGoal(self, goalTile, tilesToKeep, goal, keptLengths, budget)
    if not costOnly then
        self.kept = keptLengths
    end
    local lengthsToGoal = keptLengths.into
    if budget <= 0 then
        budget = yield()
    end
    if not lengthsFromStart[startTile.rows + 1] then
        budget = budget - (startTile.rows + goalTile.rows) / 8
        local startGrounds, connected = {}, false
        for row = 1, startTile.rows do
            if lengthsFromStart[row] then
                startGrounds[startTile.gates.ground[row]] = true
            end
        end
        startGrounds = groundsReachedFrom(self, startGrounds)
        for row = 1, goalTile.rows do
            connected = connected or (lengthsToGoal[row] and startGrounds[goalTile.gates.ground[row]])
        end
        if not connected then
            return {found = false}, budget
        end
    end

    if not self.source.far then
        error("the data has no gate graph", 0)
    end
    local heap = newHeap()
    local target = {routes = self, x = goalX, y = goalY, key = goal.key, lengths = lengthsToGoal}

    for row = 1, startTile.rows do
        if lengthsFromStart[row] then
            local x, y = nodePoint(startTile, row)
            pushEntry(heap, lengthsFromStart[row] + distance(x, y, goalX, goalY), start.key * NODES_PER_TILE + row, lengthsFromStart[row],
                    START_NODE)
        end
    end
    if lengthsFromStart[startTile.rows + 1] then
        pushEntry(heap, lengthsFromStart[startTile.rows + 1], GOAL_NODE, lengthsFromStart[startTile.rows + 1], START_NODE)
    end
    if (gateHead(target, start.key) and gateHead(target, start.key).rows or 0) ~= startTile.rows
            or (gateHead(target, goal.key) and gateHead(target, goal.key).rows or 0) ~= goalTile.rows then
        error("the gate graph and the gate data of a tile do not agree: the data is not from one build", 0)
    end
    local bestCost, nodeBefore
    bestCost, nodeBefore, budget = searchGates({[0] = target}, heap, budget)
    local viaRouteGraph = target.viaRouteGraph or {}
    self.spent = nil
    local goalCost = bestCost[0][GOAL_NODE]
    if not goalCost then
        forgetFarTiles(self)
        return {found = false}, budget
    end
    if costOnly then
        if earlyArea then
            self.keptEarly = {start = copyOfPlace(start), goal = copyOfPlace(goal), area = earlyArea}
        end
        forgetFarTiles(self)
        return {found = true, costOnly = true, n = 0, x = {}, y = {}, length = goalCost, cost = goalCost}, budget
    end
    local way, stepCount = {}, 0
    local node = GOAL_NODE
    while node ~= START_NODE do
        stepCount = stepCount + 1
        way[stepCount] = node
        node = nodeBefore[pageOfNode(node)][node]
    end
    for k = 1, (stepCount - stepCount % 2) / 2 do
        way[k], way[stepCount + 1 - k] = way[stepCount + 1 - k], way[k]
    end
    do
        local fullWay, count = {}, 0
        local wayIndex = 1
        while wayIndex <= stepCount do
            local node = way[wayIndex]
            count = count + 1
            fullWay[count] = node
            local row = node % NODES_PER_TILE
            local key = (node - row) / NODES_PER_TILE
            local lastIndex = wayIndex
            while node ~= GOAL_NODE and way[lastIndex + 1] and way[lastIndex + 1] ~= GOAL_NODE
                    and (way[lastIndex + 1] - way[lastIndex + 1] % NODES_PER_TILE) / NODES_PER_TILE == key do
                lastIndex = lastIndex + 1
            end
            if lastIndex > wayIndex and viaRouteGraph[key] then
                for m = wayIndex + 1, lastIndex do
                    count = count + 1
                    fullWay[count] = way[m]
                end
            elseif lastIndex > wayIndex then
                local wasRead = self.tiles[key]
                local tile = tileAt(self, key, true)
                if not wasRead and budget < huge then
                    budget = yield()
                end
                local nodesInside
                nodesInside, budget = wayInsideTile(tile, row, way[lastIndex] % NODES_PER_TILE, budget, extraCostsOf(self, tile))
                if not nodesInside then
                    error("the route graph of a tile has no way that its gate graph has", 0)
                end
                for m = 1, #nodesInside do
                    count = count + 1
                    fullWay[count] = key * NODES_PER_TILE + nodesInside[m]
                end
            end
            wayIndex = lastIndex + 1
        end
        way, stepCount = fullWay, count
    end
    local onFootWay = way
    way = {}
    for k = 1, stepCount do
        local node = onFootWay[k]
        if node ~= GOAL_NODE and node % NODES_PER_TILE > ON_FOOT then
            node = node - ON_FOOT
        end
        if way[#way] ~= node then
            way[#way + 1] = node
        end
    end
    stepCount = #way

    local firstPath, farEndStep, tileNumbers
    if not self.coarse then
        local dx, dy = nearDx, nearDy
        local fixedX, fixedY = false, false
        for k = 1, stepCount do
            if way[k] ~= GOAL_NODE then
                local key = (way[k] - way[k] % NODES_PER_TILE) / NODES_PER_TILE
                local stepX, stepY = (key - key % 64) / 64 - startBlockX, key % 64 - startBlockY
                if stepX * stepX > 1 or stepY * stepY > 1 or (fixedX and stepX ~= 0 and stepX ~= dx)
                        or (fixedY and stepY ~= 0 and stepY ~= dy) then
                    break
                end
                if stepX ~= 0 then
                    dx, fixedX = stepX, true
                end
                if stepY ~= 0 then
                    dy, fixedY = stepY, true
                end
            end
        end
        local area
        if earlyArea and earlyArea.dx == dx and earlyArea.dy == dy then
            area, tileNumbers = earlyArea.block, earlyArea.number
        else
            if earlyArea then
                for k = 1, #earlyArea.members do
                    local key = earlyArea.members[k].key
                    tilesToKeep[key] = (key == start.key or key == goal.key) or nil
                end
                earlyArea = nil
            end
            area, tileNumbers = fourTileArea(dx, dy)
        end
        local function firstRimStep()
            for k = 1, stepCount - 1 do
                local node = way[k] % NODES_PER_TILE
                local key, nextNode = (way[k] - node) / NODES_PER_TILE, way[k + 1] % NODES_PER_TILE
                if way[k + 1] ~= GOAL_NODE and tileNumbers[key] and not tileNumbers[(way[k + 1] - nextNode) / NODES_PER_TILE] then
                    return k
                end
            end
            return stepCount
        end
        farEndStep = firstRimStep()
        if farEndStep < stepCount and (way[farEndStep + 1] - way[farEndStep + 1] % NODES_PER_TILE) / NODES_PER_TILE == goal.key
                and tileNumbers[start.key] then
            local mesh
            tilesToKeep[goal.key] = true
            mesh, budget = readMesh(self, goalTile, tilesToKeep, budget)
            if mesh then
                tileNumbers[goal.key] = Search.add(area, mesh, goalTile.cx, goalTile.cy)
                budget = Search.drops(area, tileNumbers[goal.key], goalTile.gates, budget)
                for side = 0, 3 do
                    local otherKey = tileAcross(goal.key, side)
                    if otherKey and tileNumbers[otherKey] then
                        budget = Search.join(area, tileNumbers[goal.key], tileNumbers[otherKey], goalTile.gates, budget)
                    end
                end
                farEndStep = firstRimStep()
            end
        end
        if tileNumbers[start.key] then
            local rootTile, rootTriangle, rootX, rootY
            if farEndStep < stepCount then
                local row = way[farEndStep] % NODES_PER_TILE
                rootTile = tileAt(self, (way[farEndStep] - row) / NODES_PER_TILE)
                rootTriangle, rootX, rootY, budget = gatePointTriangle(area, tileNumbers[rootTile.key], rootTile, row, budget)
            elseif tileNumbers[goal.key] then
                rootTile, rootTriangle, rootX, rootY = goalTile, goal.triangle, goalX, goalY
            end
            local function corridorOfWay(withGoalTile)
                if self.guide then
                    local guideCorridor
                    guideCorridor, budget = corridorOfGuide(self, budget)
                    return guideCorridor
                end
                local xs, ys = {start.x}, {start.y}
                for k = 1, farEndStep do
                    if way[k] ~= GOAL_NODE then
                        local row = way[k] % NODES_PER_TILE
                        xs[k + 1], ys[k + 1] = nodePoint(tileAt(self, (way[k] - row) / NODES_PER_TILE, true), row)
                    else
                        xs[k + 1], ys[k + 1] = goalX, goalY
                    end
                end
                xs[farEndStep + 2], ys[farEndStep + 2] = rootX, rootY
                local corridor = Search.corridor(xs, ys, farEndStep + 2, FIRST_PART_CORRIDOR_WIDTH)
                Search.widenCorridor(corridor, startTile.cx, startTile.cy, startTile.cx + SIZE, startTile.cy + SIZE)
                if withGoalTile then
                    Search.widenCorridor(corridor, goalTile.cx, goalTile.cy, goalTile.cx + SIZE, goalTile.cy + SIZE)
                end
                return corridor
            end
            local stateLimit = farEndStep == stepCount and MAX_GOAL_TILE_STATES or nil
            if rootTriangle and earlyArea and earlyArea.search and rootTile == goalTile and farEndStep == stepCount then
                search, firstPath = earlyArea.search, earlyArea.route
                earlyArea.search, earlyArea.route = nil, nil
            elseif rootTriangle and earlyArea and earlyArea.stopped and rootTile == goalTile and farEndStep == stepCount then
                search, earlyArea.stopped = earlyArea.stopped, nil
                budget = Search.narrow(search, corridorOfWay(true), budget)
                firstPath = pathToStart(search, tileNumbers[start.key], stateLimit, true)
            elseif rootTriangle then
                if earlyArea then
                    earlyArea.search, earlyArea.route, earlyArea.stopped = nil, nil, nil
                end
                search = Search.keep(area, tileNumbers[rootTile.key], rootTriangle, rootX, rootY, true,
                        corridorOfWay(stateLimit), farEndStep < stepCount)
                firstPath = pathToStart(search, tileNumbers[start.key], stateLimit)
            end
            if stateLimit and firstPath and not firstPath.found then
                search = Search.keep(area, tileNumbers[rootTile.key], rootTriangle, rootX, rootY, true, corridorOfWay())
                firstPath = pathToStart(search, tileNumbers[start.key])
            end
        end
    end

    local function pathInTile(tile, triangle, x, y, row, toPlace, towardPlace)
        local area, path
        area, budget = areaOf(self, tile, tilesToKeep, budget)
        if row then
            local gateTriangle, gateX, gateY
            gateTriangle, gateX, gateY, budget = gatePointTriangle(area, 1, tile, row, budget)
            if towardPlace then
                path, budget = Search.path(area, 1, gateTriangle, gateX, gateY, 1, triangle, x, y, budget)
            else
                path, budget = Search.path(area, 1, triangle, x, y, 1, gateTriangle, gateX, gateY, budget)
            end
        else
            path, budget = Search.path(area, 1, triangle, x, y, 1, toPlace.triangle, toPlace.x, toPlace.y, budget)
        end
        if not path.found then
            error("a search found no way that the search for the lengths found", 0)
        end
        return path, area
    end
    local nextStep = 1
    if firstPath and firstPath.found then
        addPath(firstPath, true, search.area)
        nextStep = farEndStep + 1
        result.near = result.n
    else
        if way[1] == GOAL_NODE then
            local path, area = pathInTile(startTile, start.triangle, start.x, start.y, nil, goal)
            addPath(path, false, area)
        else
            local path, area = pathInTile(startTile, start.triangle, start.x, start.y, way[1] % NODES_PER_TILE)
            addPath(path, false, area)
        end
        nextStep = 2
        result.near = result.n
    end
    local function isDropStep(tile, dropEnds, previous, node)
        local kind = dropEnds[previous] and dropEnds[previous][node]
        if not kind then
            return false
        end
        for e = tile.first[previous], tile.first[previous + 1] - 1 do
            if tile.at[e] == node then
                return false
            end
        end
        return kind
    end
    local function addFarInside(tile, previous, node, lengthBefore)
        for e = tile.first[previous], tile.first[previous + 1] - 1 do
            if tile.at[e] == node then
                local isInside = (tile.foot[e] or 0) > 0
                if isInside and result.insideGoesOn then
                    result.insideTo[result.insides] = lineLength
                elseif isInside then
                    Search.addInside(result, lengthBefore, lineLength)
                end
                result.insideGoesOn = isInside and result.insides > 0
                return
            end
        end
    end
    local farStartCost = bestCost[pageOfNode(way[nextStep - 1])][way[nextStep - 1]]
    local lengthBeforeFar, farEndCost, farLength = lineLength, nil, nil
    for k = nextStep, stepCount do
        if way[k] == GOAL_NODE then
            farEndCost, farLength = bestCost[pageOfNode(way[k - 1])][way[k - 1]], lineLength - lengthBeforeFar
            local path, area = pathInTile(goalTile, goal.triangle, goalX, goalY, way[k - 1] % NODES_PER_TILE, nil, true)
            addPath(path, false, area)
        else
            local node = way[k] % NODES_PER_TILE
            local tile = tileAt(self, (way[k] - node) / NODES_PER_TILE, true)
            local x, y = nodePoint(tile, node)
            local lengthBefore = lineLength
            addPoint(x, y)
            local previous = way[k - 1] % NODES_PER_TILE
            if (way[k - 1] - previous) / NODES_PER_TILE ~= tile.key then
                if node <= tile.rows and tile.gates.jump[node] then
                    result.jumps = result.jumps + 1
                    result.jumpX[result.jumps], result.jumpY[result.jumps] = x, y
                end
            else
                addFarInside(tile, previous, node, lengthBefore)
                local previousX, previousY = nodePoint(tile, previous)
                local isJump = isDropStep(tile, tile.leap, previous, node)
                for _, jumpNeighbor in ipairs(not isJump and previousX == x and previousY == y and tile.over[previous] or {}) do
                    isJump = isJump or jumpNeighbor == node
                end
                if isJump then
                    result.jumps = result.jumps + 1
                    result.jumpX[result.jumps], result.jumpY[result.jumps] = previousX, previousY
                end
                if isDropStep(tile, tile.tall, previous, node) then
                    result.talls = result.talls + 1
                    result.tallX[result.talls], result.tallY[result.talls] = previousX, previousY
                end
                local liftOrDive = isDropStep(tile, tile.liftOrDive, previous, node)
                if liftOrDive then
                    addLiftOrDive(previousX, previousY, x, y, liftOrDive == "dive")
                end
            end
        end
    end
    if farLength then
        if not (farStartCost and farEndCost) then
            error("a node at an end of the far part of a line has no cost of the search over the gates", 0)
        end
        costAboveLength = costAboveLength + farEndCost - farStartCost - farLength
    end
    result.length, result.cost = lineLength, lineLength + costAboveLength
    if firstPath and firstPath.found then
        rememberSearch(firstPath, tileNumbers, false, farEndStep == stepCount)
    end
    forgetFarTiles(self)
    return result, budget
end

local function pointAtLength(route, length)
    for i = 2, route.n do
        local stepLength = distance(route.x[i - 1], route.y[i - 1], route.x[i], route.y[i])
        if length <= stepLength and stepLength > 0 then
            local fraction = length / stepLength
            return route.x[i - 1] + fraction * (route.x[i] - route.x[i - 1]), route.y[i - 1] + fraction * (route.y[i] - route.y[i - 1])
        end
        length = length - stepLength
    end
    return route.x[route.n], route.y[route.n]
end

local function lengthOfPoints(route, first, last)
    local length = 0
    for i = first + 1, last do
        length = length + distance(route.x[i - 1], route.y[i - 1], route.x[i], route.y[i])
    end
    return length
end

local function moveInsideAfter(route, length, added)
    for k = 1, route.insides do
        if route.insideFrom[k] >= length then
            route.insideFrom[k] = route.insideFrom[k] + added
        end
        if route.insideTo[k] > length then
            route.insideTo[k] = route.insideTo[k] + added
        end
    end
end

local function leaveOutNoMountAreas(self, route)
    local from, to, count = route.insideFrom, route.insideTo, route.insides
    route.insides, route.insideFrom, route.insideTo = 0, {}, {}
    for k = 1, count do
        local x, y = pointAtLength(route, (from[k] + to[k]) / 2)
        local key = Route.key(x, y)
        local chunkClasses, classes = chunkClassesOf(self, key)
        local cornerX, cornerY = Route.corner(key)
        if not (chunkClasses and Search.bansMount(chunkClasses, classes, x - cornerX, y - cornerY)) then
            Search.addInside(route, from[k], to[k])
        end
    end
end

function Route.plan(self, start, goal, budget, full, adjustStates, costOnly)
    local result
    result, budget = plan(self, start, goal, budget, full, adjustStates, costOnly)
    if (result.insides or 0) > 0 and not result.costOnly then
        leaveOutNoMountAreas(self, result)
    end
    for k = 1, result.falls or 0 do
        local divePoints = result.fallLine[k]
        if divePoints and #divePoints > 0 then
            local fallX, fallY, landX, landY = result.fallX[k], result.fallY[k], result.landX[k], result.landY[k]
            local samePoint = fallX == landX and fallY == landY
            for i = 1, result.n do
                if result.x[i] == fallX and result.y[i] == fallY and (samePoint
                        or (result.x[i + 1] == landX and result.y[i + 1] == landY)) then
                    local diveCount = #divePoints / 2
                    local added = diveCount + (samePoint and 1 or 0)
                    for index = result.n, i + 1, -1 do
                        result.x[index + added], result.y[index + added] = result.x[index], result.y[index]
                        result.triangles[index + added], result.triangleKeys[index + added] = result.triangles[index],
                                result.triangleKeys[index]
                    end
                    for index = 1, diveCount do
                        result.x[i + index], result.y[i + index] = divePoints[2 * index - 1], divePoints[2 * index]
                        result.triangles[i + index], result.triangleKeys[i + index] = false, false
                    end
                    if samePoint then
                        result.x[i + added], result.y[i + added] = landX, landY
                        result.triangles[i + added], result.triangleKeys[i + added] = false, false
                    end
                    result.n = result.n + added
                    if not result.costOnly then
                        moveInsideAfter(result, lengthOfPoints(result, 1, i), lengthOfPoints(result, i, i + added + (samePoint and 0 or 1))
                                - distance(fallX, fallY, landX, landY))
                    end
                    if result.near and result.near > i then
                        result.near = result.near + added
                    end
                    break
                end
            end
        end
    end
    return result, budget
end

if type(addon) == "table" then
    addon.Course = Route
end
return Route
