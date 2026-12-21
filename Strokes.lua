local addonName, addon = ...
local Navigator = addon.Navigator

local YD = 60
local UNDERLAY_COLOR = {0.03, 0.03, 0.03, 0.8}
local LINE_WIDTH_MAP, LINE_WIDTH_MINIMAP = 5.5, 3
local PLAYER_ARROW_RADIUS = 8
local MINIMAP_RIM_MARGIN = 4
local LINE_TEXTURE, DOT_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Streak", "Interface\\AddOns\\" .. addonName .. "\\Bead"

local JUMP_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Hop"
local JUMP_MARK_COLOR = {1, 0.86, 0.12}

local FALL_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Plunge"
local FALL_MARK_COLOR = {1, 0.42, 0.36}

local LIFT_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Hoist"
local LIFT_MARK_COLOR = {0.55, 1, 0.45}

local RING_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Halo"
local ENTRANCE_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Grotto"
local ENTRANCE_MARK_COLOR = {1, 1, 1}
local MARK_KINDS = {jump = {JUMP_TEXTURE, JUMP_MARK_COLOR, 3}, fall = {FALL_TEXTURE, FALL_MARK_COLOR, 3},
    lift = {LIFT_TEXTURE, LIFT_MARK_COLOR, 3}, entrance = {ENTRANCE_TEXTURE, ENTRANCE_MARK_COLOR, 2}}
local INSIDE_COLOR_SHARE = 0.55
local LEAST_INSIDE_LENGTH, MOST_OUTSIDE_GAP = 20 * YD, 10 * YD
local MARK_SIZE_MAP, MARK_SIZE_MINIMAP = 15, 13
local SHARED_MARK_SHIFT = 0.55
local MINIMAP_STEP_PIXELS, SMALL_MOVE_WAIT_SECONDS = 0.25, 0.25
local POINTS_PER_BOX = 16
local GOAL_ICON_SIZE, GOAL_ICON_RIM_INSET = 14, 9
local SPINNER_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Whirl"
local SPINNER_SIZE_MINIMAP, SPINNER_SIZE_MAP, SPINNER_TURNS_PER_SECOND = 24, 20, 0.8
local OPEN_MAP_OVERFLOW_WIDTHS, OPEN_MAP_RETRY_SECONDS = 1000, 0.5
local MAP_AREA_PIN_KINDS = {"PIN_FRAME_LEVEL_MAP_EXPLORATION", "PIN_FRAME_LEVEL_FOG_OF_WAR", "PIN_FRAME_LEVEL_QUEST_BLOB",
    "PIN_FRAME_LEVEL_SCENARIO_BLOB", "PIN_FRAME_LEVEL_MAP_HIGHLIGHT"}

local Lines = {}
addon.Strokes = Lines

local function optionValue(key)
    return addon.Prefs.get(key)
end
local function legColor(leg)
    return optionValue(leg.ride and "colorRide" or leg.later and "colorLater" or "colorWalk")
end

local function readable(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

local function createLabel(parent, point, offsetY, fontSize, strata)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(1, 1)
    holder:SetPoint(point, parent, point, 0, offsetY)
    if strata then
        holder:SetFrameStrata(strata)
    else
        holder:SetFrameLevel(parent:GetFrameLevel() + 20)
    end
    local text = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetFont(STANDARD_TEXT_FONT, fontSize, "OUTLINE")
    text:SetPoint("CENTER", holder, "CENTER", 0, 0)
    return text
end

local function createSpinner(label, size, point, relativePoint, offsetX)
    local spinner = label:GetParent():CreateTexture(nil, "OVERLAY")
    spinner:SetTexture(SPINNER_TEXTURE)
    spinner:SetSize(size, size)
    spinner:SetPoint(point, label, relativePoint, offsetX, 0)
    spinner:Hide()
    return spinner
end

local function createPool()
    return {widgets = {}, styles = {}, used = 0, shown = 0}
end

local function takeWidget(pool, create, level)
    local index = pool.used + 1
    pool.used = index
    local widget = pool.widgets[index]
    if not widget then
        widget = create(level)
        widget:SetSnapToPixelGrid(false)
        widget:SetTexelSnappingBias(0)
        pool.widgets[index], pool.styles[index] = widget, {}
    end
    if index > pool.shown then
        pool.shown = index
        widget:Show()
    end
    return widget, pool.styles[index]
end

local function hideUnused(pool)
    for index = pool.used + 1, pool.shown do
        pool.widgets[index]:Hide()
    end
    pool.shown, pool.used = pool.used, 0
end

local function setStyle(widget, style, color, level)
    local red, green, blue, alpha = color[1], color[2], color[3], color[4] or 1
    if style.red ~= red or style.green ~= green or style.blue ~= blue or style.alpha ~= alpha then
        style.red, style.green, style.blue, style.alpha = red, green, blue, alpha
        widget:SetVertexColor(red, green, blue, alpha)
    end
    if style.level ~= level then
        style.level = level
        widget:SetDrawLayer("ARTWORK", level)
    end
end

local function createPen(layer, anchor)
    local lines, dots = createPool(), createPool()
    local function createLine(level)
        local line = layer:CreateLine(nil, "ARTWORK", nil, level)
        line:SetTexture(LINE_TEXTURE)
        return line
    end
    local function textureCreator(textureName)
        return function(level)
            local texture = layer:CreateTexture(nil, "ARTWORK", nil, level)
            texture:SetTexture(textureName)
            return texture
        end
    end
    local createDot = textureCreator(DOT_TEXTURE)
    local marks, markCreators = {}, {}
    for kind, look in pairs(MARK_KINDS) do
        marks[kind], markCreators[kind] = createPool(), textureCreator(look[1])
    end
    local endX, endY, endWidth
    local function strokeLine(x1, y1, x2, y2, width, color, level)
        local line, style = takeWidget(lines, createLine, level)
        setStyle(line, style, color, level)
        if style.size ~= width then
            style.size = width
            line:SetThickness(width)
        end
        line:SetStartPoint(anchor, layer, x1, y1)
        line:SetEndPoint(anchor, layer, x2, y2)
    end
    local function placeTexture(texture, style, x, y, size)
        if style.size ~= size then
            style.size = size
            texture:SetSize(size, size)
        end
        texture:SetPoint("CENTER", layer, anchor, x, y)
    end
    local function drawDot(x, y, size, color, level)
        local texture, style = takeWidget(dots, createDot, level)
        setStyle(texture, style, color, level)
        placeTexture(texture, style, x, y, size)
    end

    local endColor
    local function drawRoundEnd(x, y, width, color)
        drawDot(x, y, width * 1.8, UNDERLAY_COLOR, 0)
        drawDot(x, y, width, color, 1)
    end
    local function drawPiece(x1, y1, x2, y2, width, color)
        if x1 == x2 and y1 == y2 then
            return
        end

        if endX and (endX ~= x1 or endY ~= y1) then
            drawRoundEnd(endX, endY, endWidth, endColor)
        end
        drawRoundEnd(x1, y1, width, color)
        strokeLine(x1, y1, x2, y2, width * 1.8, UNDERLAY_COLOR, 0)
        strokeLine(x1, y1, x2, y2, width, color, 1)
        endX, endY, endWidth, endColor = x2, y2, width, color
    end

    local function drawMark(x, y, size, kind)
        local texture, style = takeWidget(marks[kind], markCreators[kind], MARK_KINDS[kind][3])
        setStyle(texture, style, MARK_KINDS[kind][2], MARK_KINDS[kind][3])
        placeTexture(texture, style, x, y, size)
    end
    local function finishLine()
        if endX then
            drawRoundEnd(endX, endY, endWidth, endColor)
        end
        hideUnused(lines)
        hideUnused(dots)
        for _, pool in pairs(marks) do
            hideUnused(pool)
        end
        endX, endY = nil, nil
    end
    return drawPiece, finishLine, drawMark
end

local MARKS_OF_ROUTE = {{"jump", "jumps", "jumpX", "jumpY", "jumpAt"}, {"fall", "talls", "tallX", "tallY", "tallAt"},
    {"lift", "lifts", "liftX", "liftY", "liftAt"}}

local SHARED_MARK_SIDE = {jump = -1, fall = 1}

local function sharedPoints(leg)
    local talls, shared = {}, {}
    for k = 1, leg.talls or 0 do
        talls[leg.tallX[k] .. ":" .. leg.tallY[k]] = true
    end
    for k = 1, leg.jumps or 0 do
        local key = leg.jumpX[k] .. ":" .. leg.jumpY[k]
        shared[key] = talls[key]
    end
    return shared
end

local function sharedPointsOf(leg)
    local kept = leg.sharedMarkPoints
    if not kept or kept.jumps ~= leg.jumps or kept.talls ~= leg.talls or kept.jumpX ~= leg.jumpX or kept.tallX ~= leg.tallX then
        kept = {jumps = leg.jumps, talls = leg.talls, jumpX = leg.jumpX, tallX = leg.tallX,
            points = (leg.jumps or 0) > 0 and (leg.talls or 0) > 0 and sharedPoints(leg)}
        leg.sharedMarkPoints = kept
    end
    return kept.points
end

local function insideStretches(leg)
    local stretches, last = {}, nil
    for k = 1, leg.insides or 0 do
        local from, to = leg.insideFrom[k], leg.insideTo[k]
        if last and from - last.to <= MOST_OUTSIDE_GAP then
            last.to = to
        else
            last = {from = from, to = to}
            stretches[#stretches + 1] = last
        end
    end
    for k = #stretches, 1, -1 do
        if stretches[k].to - stretches[k].from < LEAST_INSIDE_LENGTH then
            table.remove(stretches, k)
        end
    end
    local lengths, number = {0}, 1
    for i = 2, stretches[1] and leg.n or 0 do
        local dx, dy = leg.x[i] - leg.x[i - 1], leg.y[i] - leg.y[i - 1]
        local step = math.sqrt(dx * dx + dy * dy)
        lengths[i] = lengths[i - 1] + step
        while stretches[number] and stretches[number].from <= lengths[i] do
            local fraction = step > 0 and (stretches[number].from - lengths[i - 1]) / step or 0
            stretches[number].x, stretches[number].y = leg.x[i - 1] + fraction * dx, leg.y[i - 1] + fraction * dy
            number = number + 1
        end
    end
    stretches.lengths = lengths
    return stretches
end

local function stretchesOf(leg)
    if not leg.stretches then
        leg.stretches = insideStretches(leg)
    end
    for _, stretch in ipairs(leg.stretches) do
        stretch.entered = stretch.entered or leg.here ~= nil and leg.here >= stretch.from
    end
    return leg.stretches
end

local function enteredCount(leg)
    local count = 0
    for _, stretch in ipairs(stretchesOf(leg)) do
        count = count + (stretch.entered and 1 or 0)
    end
    return count
end

local function insideColor(color)
    return {INSIDE_COLOR_SHARE * color[1], INSIDE_COLOR_SHARE * color[2], INSIDE_COLOR_SHARE * color[3], color[4]}
end

local NO_STRETCHES = {}
local function shadesOf(leg)
    local stretches = optionValue("marks") and stretchesOf(leg) or NO_STRETCHES
    local color = legColor(leg)
    return stretches, color, stretches[1] and insideColor(color), stretches[1] and stretches.lengths or NO_STRETCHES
end

local function forEachMark(line, restGroups, placeMark)
    local function place(leg, x, y, kind)
        local shared = sharedPointsOf(leg)
        placeMark(leg, x, y, kind, shared and shared[x .. ":" .. y] and SHARED_MARK_SIDE[kind] or 0)
    end
    local function placeEntrances(leg)
        for _, stretch in ipairs(stretchesOf(leg)) do
            if stretch.x and stretch.from >= 1 and (not leg.here or stretch.from >= leg.here - 3 * YD) then
                place(leg, stretch.x, stretch.y, "entrance")
            end
        end
    end
    if line then
        placeEntrances(line)
    end
    for _, group in ipairs(restGroups or {}) do
        for _, leg in ipairs(group.legs) do
            placeEntrances(leg)
        end
    end
    for _, fields in ipairs(MARKS_OF_ROUTE) do
        local kind, count, xs, ys, along = fields[1], fields[2], fields[3], fields[4], fields[5]
        for k = 1, line and line[count] or 0 do
            if line[along][k] >= line.here - 3 * YD then
                place(line, line[xs][k], line[ys][k], kind)
            end
        end
        for _, group in ipairs(restGroups or {}) do
            for _, leg in ipairs(group.legs) do
                for k = 1, leg[count] or 0 do
                    place(leg, leg[xs][k], leg[ys][k], kind)
                end
            end
        end
    end
end

local function clipToBox(x1, y1, x2, y2, left, bottom, right, top)
    local t0, t1 = 0, 1
    local dx, dy = x2 - x1, y2 - y1
    for side = 1, 4 do
        local p, q
        if side == 1 then
            p, q = -dx, x1 - left
        elseif side == 2 then
            p, q = dx, right - x1
        elseif side == 3 then
            p, q = -dy, y1 - bottom
        else
            p, q = dy, top - y1
        end
        if p == 0 then
            if q < 0 then
                return nil
            end
        else
            local t = q / p
            if p < 0 then
                if t > t1 then
                    return nil
                end
                if t > t0 then
                    t0 = t
                end
            else
                if t < t0 then
                    return nil
                end
                if t < t1 then
                    t1 = t
                end
            end
        end
    end
    return t0, t1
end

local function clipToCircle(x1, y1, x2, y2, radius)
    local dx, dy = x2 - x1, y2 - y1
    local a = dx * dx + dy * dy
    local b = 2 * (x1 * dx + y1 * dy)
    local c = x1 * x1 + y1 * y1 - radius * radius
    local root = b * b - 4 * a * c
    if a == 0 or root <= 0 then
        return nil
    end
    root = math.sqrt(root)
    local t0, t1 = (-b - root) / (2 * a), (-b + root) / (2 * a)
    if t0 < 0 then
        t0 = 0
    end
    if t1 > 1 then
        t1 = 1
    end
    if t0 >= t1 then
        return nil
    end
    return t0, t1
end

local function pointOnPiece(x1, y1, x2, y2, t)
    if t <= 0 then
        return x1, y1
    elseif t >= 1 then
        return x2, y2
    end
    return x1 + t * (x2 - x1), y1 + t * (y2 - y1)
end

local function drawShades(stretches, color, colorInside, from, to, ax, ay, bx, by, drawShade)
    local drawn, drawnX, drawnY = from, ax, ay
    for _, stretch in ipairs(stretches) do
        local insideFrom, insideTo = math.max(stretch.from, drawn), math.min(stretch.to, to)
        if not stretch.entered and insideFrom < insideTo then
            if insideFrom > drawn then
                local x, y = pointOnPiece(ax, ay, bx, by, (insideFrom - from) / (to - from))
                drawShade(drawnX, drawnY, x, y, color)
                drawnX, drawnY = x, y
            end
            local x, y = pointOnPiece(ax, ay, bx, by, (insideTo - from) / (to - from))
            drawShade(drawnX, drawnY, x, y, colorInside)
            drawn, drawnX, drawnY = insideTo, x, y
        end
    end
    if drawn == from or drawn < to then
        drawShade(drawnX, drawnY, bx, by, color)
    end
end

local mapBoxes = {}
local function mapBox(uiMap)
    if mapBoxes[uiMap] == nil then
        mapBoxes[uiMap] = false

        local map, topLeft = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(0, 0))
        local middleMap, middle = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(0.5, 0.5))
        if readable(map) and map == middleMap and topLeft and middle then
            local x0, y0 = topLeft:GetXY()
            local xm, ym = middle:GetXY()
            if readable(x0) and readable(xm) and x0 ~= xm and y0 ~= ym then
                mapBoxes[uiMap] = {map, x0 * YD, y0 * YD, (2 * xm - x0) * YD, (2 * ym - y0) * YD}
            end
        end
    end
    return mapBoxes[uiMap]
end

function Lines.on_map(uiMap, map, x, y)
    local box = mapBox(uiMap)
    if not box or box[1] ~= map then
        return nil
    end
    return (box[3] - y * YD) / (box[3] - box[5]), (box[2] - x * YD) / (box[2] - box[4])
end

local function openMapApi()
    local api = OpenMapAPI
    if type(api) == "table" and api.major == 1 and (api.version or 0) >= 2 and api.IsStitched() == true then
        return api
    end
end

function Lines.stitched_place(worldU, worldV)
    local openMap = openMapApi()
    if not openMap then
        return nil
    end
    if not worldU then
        worldU, worldV = openMap.CursorPosition()
    end
    local uiMap = worldU and worldV and openMap.MapAt(worldU, worldV)
    if not uiMap then
        return nil
    end
    local u, v = openMap.MapFromWorld(uiMap, worldU, worldV)
    if u and v then
        return uiMap, u, v
    end
end

local worldLayer, worldPiece, worldFinish, worldMark, worldText, worldSpinner
local worldShown = {}
local openMapWatched, sinceOpenMapRetry = false, 0

local function watchOpenMap(openMap)
    openMapWatched = true
    if type(openMap.RegisterCallback) == "function" then
        pcall(openMap.RegisterCallback, Lines, "OpenMap_ViewChanged", Lines.changed)
        pcall(openMap.RegisterCallback, Lines, "OpenMap_StitchedChanged", Lines.changed)
    end
end

local function drawWorldMap()
    local mapFrame = WorldMapFrame
    if not mapFrame or not mapFrame:IsShown() then
        return
    end
    local canvas = mapFrame:GetCanvas()
    if not worldLayer then
        worldLayer = CreateFrame("Frame", nil, canvas)
        worldLayer:SetAllPoints(canvas)
        worldPiece, worldFinish, worldMark = createPen(worldLayer, "TOPLEFT")

        worldText = createLabel(mapFrame.ScrollContainer, "TOP", -12, 13, "HIGH")
        worldSpinner = createSpinner(worldText, SPINNER_SIZE_MAP, "RIGHT", "LEFT", -4)
    end

    local ok, openMap = pcall(openMapApi)
    openMap = ok and openMap or nil
    if openMap and not openMapWatched then
        watchOpenMap(openMap)
    end
    local frameLevel = canvas:GetFrameLevel() + 500
    local levels = type(mapFrame.GetPinFrameLevelsManager) == "function" and mapFrame:GetPinFrameLevelsManager()
    if levels and type(levels.GetFrameLevelStart) == "function" and type(levels.GetFrameLevelRange) == "function" then
        for _, kind in ipairs(MAP_AREA_PIN_KINDS) do
            local gotStart, start = pcall(levels.GetFrameLevelStart, levels, kind)
            local gotRange, range = pcall(levels.GetFrameLevelRange, levels, kind)
            if gotStart and gotRange and type(start) == "number" and type(range) == "number" and frameLevel < start + range then
                frameLevel = start + range
            end
        end
    end
    if openMap then
        local gotTop, artTop = pcall(openMap.ArtTopLevel)
        if gotTop and type(artTop) == "number" and frameLevel <= artTop then
            frameLevel = artTop + 1
        end
    end
    local line, restGroups, uiMap = Navigator.line, Navigator.rest, mapFrame:GetMapID()
    if not optionValue("world") then
        line, restGroups = nil, nil
    end
    local width, height, zoom = canvas:GetWidth(), canvas:GetHeight(), mapFrame:GetCanvasScale()
    local progressStep = line and math.floor(line.here / (2 * YD))
    local entered = line and enteredCount(line)
    if worldShown.line == line and worldShown.rest == restGroups and worldShown.at == progressStep and worldShown.entered == entered
            and worldShown.map == uiMap
            and worldShown.width == width and worldShown.height == height
        and worldShown.zoom == zoom and worldShown.level == frameLevel and worldShown.open == openMap then
        return
    end
    if worldShown.level ~= frameLevel then
        worldLayer:SetFrameLevel(frameLevel)
    end
    worldShown.line, worldShown.rest, worldShown.at, worldShown.map = line, restGroups, progressStep, uiMap
    worldShown.entered = entered
    worldShown.width, worldShown.height, worldShown.zoom, worldShown.level, worldShown.open = width, height, zoom, frameLevel, openMap

    local toCanvas
    local box = not openMap and uiMap and mapBox(uiMap)
    worldShown.unplaced = false
    worldShown.mode = openMap and "OpenMap" or box and "box" or "call"
    worldShown.tried, worldShown.placed, worldShown.pieces, worldShown.miss = 0, 0, 0, nil
    if openMap then
        toCanvas = function(map, x, y)
            local placed, u, v = pcall(openMap.CanvasFromWorldPos, map, x / YD, y / YD)
            if placed and type(u) == "number" and type(v) == "number" then
                return u * width, v * height
            end
            worldShown.unplaced = true
        end
    elseif box then
        local x0, y0, x1, y1 = box[2], box[3], box[4], box[5]
        toCanvas = function(map, x, y)
            if map == box[1] then
                return (y0 - y) / (y0 - y1) * width, (x0 - x) / (x0 - x1) * height
            end
        end
    elseif uiMap and C_Map.GetMapPosFromWorldPos then
        toCanvas = function(map, x, y)
            local placed, onMap, position = pcall(C_Map.GetMapPosFromWorldPos, map, CreateVector2D(x / YD, y / YD), uiMap)
            if placed and onMap == uiMap and position then
                local u, v = position:GetXY()
                if readable(u) and readable(v) then
                    return u * width, v * height
                end
            end
            worldShown.miss = worldShown.miss or string.format("%s %s %s at %s %.0f %.0f", tostring(placed), tostring(onMap),
                    tostring(position), tostring(map), x / YD, y / YD)
        end
    end
    if toCanvas then
        local place = toCanvas
        toCanvas = function(map, x, y)
            worldShown.tried = worldShown.tried + 1
            local canvasX, canvasY = place(map, x, y)
            if canvasX then
                worldShown.placed = worldShown.placed + 1
            end
            return canvasX, canvasY
        end
    end
    if toCanvas and zoom and zoom > 0 and (line or restGroups) then
        local lineWidth = LINE_WIDTH_MAP * optionValue("width") / 100 / zoom

        local overflow = openMap and OPEN_MAP_OVERFLOW_WIDTHS or 0
        local left, top, right, bottom = -overflow * width, -overflow * height, (1 + overflow) * width, (1 + overflow) * height

        local function drawShade(ax, ay, bx, by, color)
            local t0, t1 = clipToBox(ax, ay, bx, by, left, top, right, bottom)
            if t0 then
                local cx, cy = pointOnPiece(ax, ay, bx, by, t0)
                local dx, dy = pointOnPiece(ax, ay, bx, by, t1)
                worldPiece(cx, -cy, dx, -dy, lineWidth, color)
                worldShown.pieces = worldShown.pieces + 1
            end
        end
        local function traceLeg(leg, first, ax, ay)
            local stretches, color, colorInside, lengths = shadesOf(leg)
            local lengthA = leg.here or 0
            for i = first, leg.n do
                local lengthB = lengths[i] or 0
                local bx, by = toCanvas(i == leg.n and leg.map2 or leg.map, leg.x[i], leg.y[i])
                if not ax or not bx then
                    ax, ay, lengthA = bx, by, lengthB
                elseif i == leg.n or (bx - ax) * (bx - ax) + (by - ay) * (by - ay) >= 1 / (zoom * zoom) then
                    drawShades(stretches, color, colorInside, lengthA, lengthB, ax, ay, bx, by, drawShade)
                    ax, ay, lengthA = bx, by, lengthB
                end
            end
        end
        if line then
            traceLeg(line, line.at + 1, toCanvas(line.map, line.px, line.py))
        end
        for _, group in ipairs(restGroups or {}) do
            for _, leg in ipairs(group.legs) do
                traceLeg(leg, 2, toCanvas(leg.map, leg.x[1], leg.y[1]))
            end
        end
        if optionValue("marks") then
            forEachMark(line, restGroups, function(leg, x, y, kind, side)
                local mx, my = toCanvas(leg.map, x, y)
                if mx and mx >= left and mx <= right and my >= top and my <= bottom then
                    worldMark(mx + side * SHARED_MARK_SHIFT * MARK_SIZE_MAP / zoom, -my, MARK_SIZE_MAP / zoom, kind)
                end
            end)
        end
    end
    worldFinish()
end

local function minimapView()
    local x, y, map = Navigator.position()
    local viewRadiusYards = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
    local rotation = 0
    if GetCVar("rotateMinimap") == "1" then
        rotation = GetPlayerFacing()
    end
    if not x or not readable(viewRadiusYards) or viewRadiusYards <= 0 or not readable(rotation) then
        return nil
    end
    local radius = Minimap:GetWidth() / 2
    return x, y, map, radius / (viewRadiusYards * YD), math.cos(rotation), math.sin(rotation), radius, GetMinimapShape
            and GetMinimapShape() == "SQUARE"
end

function Lines.under_mouse(screenX, screenY)
    if not Minimap or not Minimap:IsVisible() then
        return nil
    end
    local x, y, map, scale, cos, sin, radius, square = minimapView()
    local uiScale = Minimap:GetEffectiveScale()
    local centerX, centerY = Minimap:GetCenter()
    local cursorX, cursorY = screenX, screenY
    if not cursorX then
        cursorX, cursorY = GetCursorPosition()
    end
    if not x or not centerX or not cursorX then
        return nil
    end

    local offsetX, offsetY = cursorX / uiScale - centerX, cursorY / uiScale - centerY
    if square then
        if math.abs(offsetX) > radius or math.abs(offsetY) > radius then
            return nil
        end
    elseif offsetX * offsetX + offsetY * offsetY > radius * radius then
        return nil
    end

    local east, north = offsetX * cos - offsetY * sin, offsetX * sin + offsetY * cos
    return map, (x + north / scale) / YD, (y - east / scale) / YD
end

local minimapLayer, minimapPiece, minimapFinish, minimapMark, minimapGoalIcon, minimapSpinner
local minimapShown = nil
local sinceMinimapDraw = 0

local function minimapIsCurrent(line, restGroups, x, y, map, scale, cos, sin, radius, square)
    local shown = minimapShown
    if not shown or shown.line ~= line
            or shown.at ~= (line and line.at) or shown.rest ~= restGroups or shown.map ~= map
            or shown.scale ~= scale or shown.radius ~= radius or shown.square ~= square then
        return false
    elseif not x or not shown.x then
        return x == shown.x
    end
    local moved = math.max(math.abs(x - shown.x) * scale, math.abs(y - shown.y) * scale, math.abs(cos - shown.cos) * radius,
            math.abs(sin - shown.sin) * radius, line and math.abs(line.here - shown.here) * scale or 0)
    return moved == 0 or moved < MINIMAP_STEP_PIXELS and sinceMinimapDraw < SMALL_MOVE_WAIT_SECONDS
end

local function boxesOf(leg)
    local boxes = leg.boxes
    if not boxes or boxes.n ~= leg.n or boxes.xs ~= leg.x then
        boxes = {n = leg.n, xs = leg.x}
        for first = 1, leg.n - 1, POINTS_PER_BOX do
            local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
            for i = first, math.min(first + POINTS_PER_BOX, leg.n) do
                x0, x1 = math.min(x0, leg.x[i]), math.max(x1, leg.x[i])
                y0, y1 = math.min(y0, leg.y[i]), math.max(y1, leg.y[i])
            end
            boxes[#boxes + 1] = {x0 = x0, x1 = x1, y0 = y0, y1 = y1}
        end
        leg.boxes = boxes
    end
    return boxes
end

local function drawMinimap()
    if not Minimap or not Minimap:IsVisible() then
        return
    end
    if not minimapLayer then
        minimapLayer = CreateFrame("Frame", nil, Minimap)
        minimapLayer:SetAllPoints(Minimap)

        minimapLayer:SetFrameLevel(Minimap:GetFrameLevel() + 4)
        minimapPiece, minimapFinish, minimapMark = createPen(minimapLayer, "CENTER")

        minimapGoalIcon = createLabel(Minimap, "BOTTOM", GOAL_ICON_RIM_INSET, 11)
        minimapSpinner = createSpinner(minimapGoalIcon, SPINNER_SIZE_MINIMAP, "CENTER", "CENTER", 0)
    end
    local line, restGroups = Navigator.line, Navigator.rest
    if not optionValue("minimap") then
        line, restGroups = nil, nil
    end
    local lineWidth = LINE_WIDTH_MINIMAP * optionValue("width") / 100
    local x, y, map, scale, cos, sin, radius, square = minimapView()
    if minimapIsCurrent(line, restGroups, x, y, map, scale, cos, sin, radius, square) then
        return
    end
    sinceMinimapDraw = 0
    minimapShown = {line = line, at = line and line.at, here = line and line.here, rest = restGroups, x = x, y = y, map = map,
            scale = scale, cos = cos, sin = sin, radius = radius, square = square}
    if x and (line or restGroups) then
        local faceRadius = radius - MINIMAP_RIM_MARGIN

        local function toMinimap(worldX, worldY)
            local east, north = (y - worldY) * scale, (worldX - x) * scale
            return east * cos + north * sin, north * cos - east * sin
        end
        local function drawPart(ax, ay, bx, by, t0, t1, color)
            if t0 < t1 then
                local cx, cy = pointOnPiece(ax, ay, bx, by, t0)
                local dx, dy = pointOnPiece(ax, ay, bx, by, t1)
                minimapPiece(cx, cy, dx, dy, lineWidth, color)
            end
        end

        local function drawShade(ax, ay, bx, by, color)
            local t0, t1
            if square then
                t0, t1 = clipToBox(ax, ay, bx, by, -faceRadius, -faceRadius, faceRadius, faceRadius)
            else
                t0, t1 = clipToCircle(ax, ay, bx, by, faceRadius)
            end
            if t0 then
                local arrowStart, arrowEnd = clipToCircle(ax, ay, bx, by, PLAYER_ARROW_RADIUS)
                if arrowStart then
                    drawPart(ax, ay, bx, by, t0, math.min(t1, arrowStart), color)
                    drawPart(ax, ay, bx, by, math.max(t0, arrowEnd), t1, color)
                else
                    drawPart(ax, ay, bx, by, t0, t1, color)
                end
            end
        end
        local function tracePoints(leg, first, last, ax, ay, lengthA, stretches, color, colorInside, lengths)
            for i = first, last do
                local lengthB = lengths[i] or 0
                local bx, by = toMinimap(leg.x[i], leg.y[i])
                if i == first or i == last or (bx - ax) * (bx - ax) + (by - ay) * (by - ay) >= 1 then
                    drawShades(stretches, color, colorInside, lengthA, lengthB, ax, ay, bx, by, drawShade)
                    ax, ay, lengthA = bx, by, lengthB
                end
            end
        end
        local reach = 1.5 * radius / scale
        local function isNear(box)
            return x >= box.x0 - reach and x <= box.x1 + reach and y >= box.y0 - reach and y <= box.y1 + reach
        end
        local function traceLeg(leg, first, ax, ay)
            local stretches, color, colorInside, lengths = shadesOf(leg)
            for index, box in ipairs(boxesOf(leg)) do
                local boxFirst, boxLast = (index - 1) * POINTS_PER_BOX + 2, math.min(index * POINTS_PER_BOX + 1, leg.n)
                if boxFirst <= first and first <= boxLast then
                    tracePoints(leg, first, boxLast, ax, ay, leg.here or 0, stretches, color, colorInside, lengths)
                elseif boxFirst > first and isNear(box) then
                    local startX, startY = toMinimap(leg.x[boxFirst - 1], leg.y[boxFirst - 1])
                    tracePoints(leg, boxFirst, boxLast, startX, startY, lengths[boxFirst - 1] or 0, stretches, color,
                            colorInside, lengths)
                end
            end
        end
        if line and map == line.map then
            traceLeg(line, line.at + 1, 0, 0)
        end

        for _, group in ipairs(restGroups or {}) do
            for _, leg in ipairs(group.legs) do
                if leg.map == map and not leg.map2 and isNear(leg) then
                    traceLeg(leg, 2, toMinimap(leg.x[1], leg.y[1]))
                end
            end
        end

        if optionValue("marks") then
            forEachMark(line and map == line.map and line or nil, restGroups, function(leg, worldX, worldY, kind, side)
                if leg.map == map then
                    local mx, my = toMinimap(worldX, worldY)
                    mx = mx + side * SHARED_MARK_SHIFT * MARK_SIZE_MINIMAP
                    local distanceSquared = mx * mx + my * my
                    local inside = distanceSquared <= faceRadius * faceRadius
                    if square then
                        inside = math.abs(mx) <= faceRadius and math.abs(my) <= faceRadius
                    end
                    if inside and distanceSquared >= (PLAYER_ARROW_RADIUS + MARK_SIZE_MINIMAP / 2) ^ 2 then
                        minimapMark(mx, my, MARK_SIZE_MINIMAP, kind)
                    end
                end
            end)
        end
    end
    minimapFinish()
end

function Lines.world_report()
    if not worldShown.mode then
        return "World map: not drawn"
    end
    return string.format("World map: map %s, %s, %d of %d points placed, %d pieces, zoom %s%s", tostring(worldShown.map),
            worldShown.mode, worldShown.placed, worldShown.tried, worldShown.pieces, tostring(worldShown.zoom),
            worldShown.miss and ", first miss " .. worldShown.miss or "")
end

function Lines.changed()
    worldShown.line, minimapShown = false, nil
end

local FLIGHT_RING_BUTTON_WIDTHS = 2.2
local flightMark, markedButton
local function markFlight()
    local button
    if TaxiFrame and TaxiFrame:IsShown() and optionValue("marks") and addon.Transit then
        local _, _, fromNode, toNode = Navigator.flight()
        if toNode then
            local _, _, map = Navigator.position()
            local currentNode, slot
            for _, entry in ipairs(addon.Transit.slots(map)) do
                if entry.kind == "CURRENT" then
                    currentNode = entry.node
                elseif entry.node == toNode and entry.kind == "REACHABLE" then
                    slot = entry.slot
                end
            end
            button = currentNode == fromNode and slot and _G["TaxiButton" .. slot]
            if button and not button:IsShown() then
                button = nil
            end
        end
    end
    if not button then
        if markedButton then
            markedButton = nil
            flightMark:Hide()
        end
        return
    end
    if not flightMark then
        flightMark = CreateFrame("Frame", nil, button)
        flightMark.ring = flightMark:CreateTexture(nil, "OVERLAY")
        flightMark.ring:SetTexture(RING_TEXTURE)
        flightMark.ring:SetAllPoints(flightMark)
    end
    local color = optionValue("colorWalk")
    if markedButton ~= button or flightMark.color ~= color then
        markedButton, flightMark.color = button, color
        flightMark:SetParent(button)
        flightMark:SetFrameLevel(button:GetFrameLevel() + 1)
        local size = FLIGHT_RING_BUTTON_WIDTHS * button:GetWidth()
        flightMark:SetSize(size, size)
        flightMark:ClearAllPoints()
        flightMark:SetPoint("CENTER", button, "CENTER", 0, 0)
        flightMark.ring:SetVertexColor(color[1], color[2], color[3], 1)
    end
    flightMark:Show()
end

local COPY_SHEET_NAME = "BearingsCopySheet"
local copySheet
function Lines.copy(title, text)
    if not copySheet then
        local frame = CreateFrame("Frame", COPY_SHEET_NAME, UIParent)
        if type(UISpecialFrames) == "table" then
            UISpecialFrames[#UISpecialFrames + 1] = COPY_SHEET_NAME
        end
        frame:Hide()
        frame:SetSize(560, 250)
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        frame:SetFrameStrata("DIALOG")
        frame:EnableMouse(true)
        local background = frame:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints(frame)
        background:SetColorTexture(0, 0, 0, 0.9)
        local heading = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        heading:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -9)
        local closeButton = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
        closeButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        local editBox = CreateFrame("EditBox", nil, frame)
        editBox:SetMultiLine(true)
        editBox:SetAutoFocus(false)
        editBox:SetFontObject(ChatFontNormal)
        editBox:SetWidth(540)
        editBox:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -30)
        editBox:SetScript("OnEscapePressed", function()
            frame:Hide()
        end)
        copySheet = {frame = frame, head = heading, edit = editBox}
    end
    copySheet.head:SetText(title)
    copySheet.edit:SetText(text)
    copySheet.frame:Show()
    copySheet.edit:SetFocus()
    copySheet.edit:HighlightText()
end

local WORLD_DRAW_SECONDS = 0.1
local sinceWorldDraw = 0
local minimapGoalTexture, worldStatus, worldGoalTexture
local function goalIconText(texture)
    return texture and "|T" .. texture .. ":" .. GOAL_ICON_SIZE .. "|t" or ""
end

local spinnerAngle = 0
local function turnSpinner(spinner, shown, color)
    if spinner then
        spinner:SetShown(shown)
        if shown then
            spinner:SetRotation(spinnerAngle)
            spinner:SetVertexColor(color[1], color[2], color[3], 1)
        end
    end
end

local function joinedText(first, second)
    if first and first ~= "" and second then
        return first .. ". " .. second
    end
    return second or first
end

local function timeToGoalText(seconds)
    local whole = math.ceil(seconds)
    local hours, minutes = math.floor(whole / 3600), math.floor(whole % 3600 / 60)
    if hours > 0 then
        return string.format("ETA %dh %dm %ds", hours, minutes, whole % 60)
    elseif minutes > 0 then
        return string.format("ETA %dm %ds", minutes, whole % 60)
    end
    return string.format("ETA %ds", whole)
end

local function turnSpinners(elapsed)
    local isBusy = Navigator.busy() ~= nil
    local color = optionValue("colorWalk")
    if isBusy then
        spinnerAngle = (spinnerAngle - elapsed * SPINNER_TURNS_PER_SECOND * 2 * math.pi) % (2 * math.pi)
    end
    turnSpinner(minimapSpinner, isBusy and (optionValue("minimap") or optionValue("text")), color)
    turnSpinner(worldSpinner, isBusy and (optionValue("world") or optionValue("text")), color)
    if addon.Amenities and addon.Amenities.busy then
        pcall(addon.Amenities.busy, isBusy, spinnerAngle, color)
    end
end

function Lines.frame(elapsed)
    sinceMinimapDraw = sinceMinimapDraw + elapsed
    drawMinimap()
    turnSpinners(elapsed)
    sinceWorldDraw = sinceWorldDraw + elapsed
    sinceOpenMapRetry = sinceOpenMapRetry + elapsed
    if sinceWorldDraw >= WORLD_DRAW_SECONDS then
        sinceWorldDraw = 0
        if worldShown.unplaced and sinceOpenMapRetry >= OPEN_MAP_RETRY_SECONDS then
            sinceOpenMapRetry = 0
            worldShown.line = false
        end
        drawWorldMap()
        if not pcall(markFlight) then
            markedButton = nil
            if flightMark then
                pcall(flightMark.Hide, flightMark)
            end
        end
        if addon.Pointer then
            pcall(addon.Pointer.update)
        end
        local status, goalSource, goalTexture
        if optionValue("text") then
            status = Navigator.status()
            goalSource, goalTexture = addon.Attend.source()
        end
        local notice = optionValue("text") and not status and Navigator.notice and Navigator.notice()
        local timeLeft = Navigator.eta and Navigator.eta()
        if not optionValue("eta") or timeLeft == 0 then
            timeLeft = nil
        end
        local timeText = timeLeft and timeToGoalText(timeLeft)
        local worldLine = joinedText(joinedText(status or goalSource, notice), timeText) or ""
        if addon.Caption then
            pcall(addon.Caption.update, joinedText(status or notice, timeText) or "")
        end
        if minimapGoalIcon and minimapGoalTexture ~= goalTexture then
            minimapGoalTexture = goalTexture
            minimapGoalIcon:SetText(goalIconText(goalTexture))
        end
        if worldText and (worldStatus ~= worldLine or worldGoalTexture ~= goalTexture) then
            worldStatus, worldGoalTexture = worldLine, goalTexture
            worldText:SetText(goalTexture and goalIconText(goalTexture) .. " " .. worldLine or worldLine)
        end
    end
    if addon.Pointer and addon.Amenities then
        pcall(addon.Pointer.turn_icon)
    end
end

function Lines.set_shown(shown)
    if not shown then
        Lines.changed()
        Lines.frame(WORLD_DRAW_SECONDS)
    end
    for _, part in pairs({minimapLayer = minimapLayer, minimapIcon = minimapGoalIcon and minimapGoalIcon:GetParent(),
            worldLayer = worldLayer, worldText = worldText and worldText:GetParent()}) do
        part:SetShown(shown)
    end
end
