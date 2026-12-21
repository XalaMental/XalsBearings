local _, addon = ...
local Navigator = addon.Navigator

local YD = 60
local API_VERSION = 3
local ROUTE_EVENT_SECONDS = 1
local SAME_GOAL_DISTANCE = 1 * YD
local MAX_TITLE_LENGTH = 40
local WORLD_UI_MAP = 947
local WAY_COMMAND = "/way"
local PASSED_MARK_SHOWN_DISTANCE = 3 * YD

local Way = {}
addon.Waypoint = Way

local function say(text)
    print("|cff66ccffXal's Bearings|r " .. text)
end

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function isInsideCharacter(text, at)
    local byte = text:byte(at)
    return byte ~= nil and byte >= 128 and byte < 192
end

local function cleanTitle(title)
    if type(title) ~= "string" then
        return nil
    end
    title = title:gsub("||", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|c[nN][^:|]*:", ""):gsub("|H.-|h", ""):gsub("|[TA].-|[ta]", "")
            :gsub("|n", " "):gsub("|[rh]", ""):gsub("[%c|]", ""):match("^%s*(.-)%s*$")
    if title == "" then
        return nil
    end
    local length = MAX_TITLE_LENGTH
    while isInsideCharacter(title, length + 1) do
        length = length - 1
    end
    return title:sub(1, length)
end

local NO_OPTIONS = {}

local function readOptions(options)
    if type(options) ~= "table" then
        return NO_OPTIONS
    end
    local owner = options.owner
    if owner ~= nil then
        owner = cleanTitle(owner)
        if not owner then
            return nil
        end
    end
    local hold = options.hold and true or nil
    if hold and not owner then
        return nil
    end
    return {owner = owner, hold = hold, noTeleports = options.noTeleports and true or nil}
end

local function goalIsAt(goal, map, x, y)
    local place = goal and not goal.from and (goal.inside or goal)
    if not place or place.map ~= map then
        return false
    end
    local dx, dy = place.x - x * YD, place.y - y * YD
    return dx * dx + dy * dy <= SAME_GOAL_DISTANCE * SAME_GOAL_DISTANCE
end

local function goalIsAlready(goal, map, x, y, options, atThing)
    return goalIsAt(goal, map, x, y) and goal.owner == options.owner and goal.hold == options.hold
            and goal.noTeleports == options.noTeleports and goal.atThing == atThing
end

local function setWorldGoal(map, x, y, title, quiet, options)
    options = options or NO_OPTIONS
    local atThing = quiet or nil
    local keptGoal = addon.Attend and addon.Attend.kept()
    local sameGoal = goalIsAlready(Navigator.goal, map, x, y, options, atThing) and Navigator.goal
            or goalIsAlready(keptGoal, map, x, y, options, atThing) and keptGoal
    if sameGoal then
        Navigator.when_placed(nil)
        if sameGoal.title ~= title then
            Navigator.set_title(sameGoal, title)
        end
        return true, sameGoal.id
    end
    local request = {title = title, sameFloor = true, owner = options.owner, hold = options.hold, noTeleports = options.noTeleports,
                     atThing = atThing}
    local goal = Navigator.goal
    if goalIsAt(goal, map, x, y) and goal.inside then
        request.inside, request.fixed = goal.inside, goal.fixed
        map, x, y = goal.map, goal.x / YD, goal.y / YD
    end
    if Navigator.set(map, x, y, nil, quiet, request) == true then
        return true, Navigator.goal.id
    end
    return false
end

local function worldPointOf(uiMap, u, v)
    local ok, map, point = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(u, v))
    if ok and map and point then
        local x, y = point:GetXY()
        return map, x, y
    end
end

local zoneByName
local function nameKey(name)
    local key = name:lower():gsub("[^%w]", "")
    return key ~= "" and key or (name:gsub("[%s%p]", ""))
end

local function readZoneNames()
    zoneByName = {}
    for _, kind in ipairs({Enum.UIMapType.Zone, Enum.UIMapType.Continent}) do
        for _, info in ipairs(C_Map.GetMapChildrenInfo(WORLD_UI_MAP, kind, true) or {}) do
            local key = type(info.name) == "string" and nameKey(info.name)
            if key and key ~= "" and not zoneByName[key] then
                zoneByName[key] = info.mapID
            end
        end
    end
end

local function zoneMap(words)
    local id = words:match("^#(%d+)$")
    if id then
        return tonumber(id)
    end
    if not zoneByName then
        local ok = pcall(readZoneNames)
        if not ok then
            zoneByName = {}
        end
    end
    local key = nameKey(words)
    if zoneByName[key] then
        return zoneByName[key]
    end
    local found
    for name, uiMap in pairs(zoneByName) do
        if key ~= "" and name:sub(1, #key) == key then
            if found and found ~= uiMap then
                return nil
            end
            found = uiMap
        end
    end
    return found
end

local function withDecimalPoints(text)
    return (" " .. text):gsub("(%s%d+),(%d%d?)(%s*[,%s]%s*%d+),(%d%d?)%f[%s,%z]", "%1.%2%3.%4", 1)
end

function Way.parse(text)
    local words = {}
    for word in withDecimalPoints(text or ""):gsub(",", " "):gmatch("%S+") do
        words[#words + 1] = word
    end
    for i = 1, #words - 1 do
        local u, v = tonumber(words[i]), tonumber(words[i + 1])
        if isFiniteNumber(u) and isFiniteNumber(v) then
            return table.concat(words, " ", 1, i - 1), u, v, table.concat(words, " ", i + 2)
        end
    end
end

function Way.command(text)
    local zone, u, v, title = Way.parse(text)
    if not u then
        say("Use: /bearings way [zone] <x> <y> [title], with x and y from 0 to 100.")
        return
    end
    if u < 0 or u > 100 or v < 0 or v > 100 then
        say("needs x and y from 0 to 100.")
        return
    end
    local uiMap
    if zone == "" then
        uiMap = C_Map.GetBestMapForUnit("player")
        if not uiMap then
            say("cannot find the map of this zone.")
            return
        end
    else
        uiMap = zoneMap(zone)
        if not uiMap then
            say("knows no zone \"" .. zone .. "\".")
            return
        end
    end
    local map, x, y = worldPointOf(uiMap, u / 100, v / 100)
    if not map then
        say("cannot use this map.")
        return
    end
    setWorldGoal(map, x, y, cleanTitle(title), false)
end

local function commandIsTaken(command)
    if type(hash_SlashCmdList) == "table" and hash_SlashCmdList[command:upper()] then
        return true
    end
    for key in pairs(SlashCmdList) do
        local i, name = 1, _G["SLASH_" .. key .. "1"]
        while type(name) == "string" do
            if name:lower() == command then
                return true
            end
            i = i + 1
            name = _G["SLASH_" .. key .. i]
        end
    end
    return false
end

local function isLoaded(name)
    local loaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    return loaded and loaded(name) and true or false
end

local function claimWayCommand()
    if isLoaded("TomTom") or commandIsTaken(WAY_COMMAND) then
        return
    end
    SLASH_BEARINGSWAY1 = WAY_COMMAND
    SlashCmdList.BEARINGSWAY = Way.command
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function()
    frame:UnregisterAllEvents()
    C_Timer.After(0, function()
        pcall(claimWayCommand)
    end)
end)

BearingsAPI = {version = API_VERSION}

function BearingsAPI.SetGoal(uiMap, x, y, title, options)
    options = readOptions(options)
    if not options or type(uiMap) ~= "number" or not (isFiniteNumber(x) and isFiniteNumber(y)) or x < 0 or x > 1 or y < 0 or y > 1 then
        return false
    end
    local map, worldX, worldY = worldPointOf(uiMap, x, y)
    if not map then
        return false
    end
    return setWorldGoal(map, worldX, worldY, cleanTitle(title), true, options)
end

function BearingsAPI.SetWorldGoal(map, x, y, title, options)
    options = readOptions(options)
    if not options or type(map) ~= "number" or not (isFiniteNumber(x) and isFiniteNumber(y)) then
        return false
    end
    return setWorldGoal(map, x, y, cleanTitle(title), true, options)
end

function BearingsAPI.ClearGoal(...)
    local id = ...
    if select("#", ...) > 0 and not id then
        return false
    elseif type(id) ~= "number" then
        id = nil
    end
    local goal = Navigator.goal
    if id == nil or goal and goal.id == id then
        if not goal or goal.from then
            return false
        end
        return Navigator.clear_route()
    end
    return addon.Attend ~= nil and addon.Attend.drop_kept(id)
end

function BearingsAPI.GetGoal()
    local goal = Navigator.goal
    if not goal then
        return nil
    end
    local place = goal.inside or goal
    local teleports = addon.Prefs and addon.Prefs.get("teleports") and not goal.noTeleports
            and not (UnitIsGhost and UnitIsGhost("player"))
    return {id = goal.id, owner = goal.owner, title = goal.title, source = goal.from, held = goal.hold == true, map = place.map,
            x = place.x / YD, y = place.y / YD, state = Navigator.route_state(), seconds = Navigator.eta(), steps = Navigator.steps(),
            teleports = teleports and true or false}
end

function BearingsAPI.HasRoute()
    local line = Navigator.line
    if Navigator.goal and line and not line.stale then
        return true, (line.along[line.n] - line.here) / YD
    end
    return false
end

local MARKS = {{"jumps", "jumps", "jumpX", "jumpY", "jumpAt"}, {"falls", "talls", "tallX", "tallY", "tallAt"},
               {"lifts", "lifts", "liftX", "liftY", "liftAt"}}

local function apiLeg(leg, first, startX, startY, from)
    local points = {}
    if startX then
        points[1] = {x = startX / YD, y = startY / YD}
    end
    for i = first, leg.n do
        points[#points + 1] = {x = leg.x[i] / YD, y = leg.y[i] / YD}
    end
    local result = {map = leg.map, endMap = leg.map2, kind = leg.ride and "ride" or "walk", later = leg.later and true or nil,
                    points = points}
    for _, fields in ipairs(MARKS) do
        local marks, along = {}, leg[fields[5]]
        for k = 1, leg[fields[2]] or 0 do
            if not (from and along and along[k] < from) then
                marks[#marks + 1] = {x = leg[fields[3]][k] / YD, y = leg[fields[4]][k] / YD}
            end
        end
        result[fields[1]] = marks
    end
    return result
end

function BearingsAPI.GetRoute()
    local line = Navigator.line
    local legs = {}
    if line and line.n >= 2 then
        legs[1] = apiLeg(line, line.at + 1, line.px, line.py, line.here - PASSED_MARK_SHOWN_DISTANCE)
    end
    for _, group in ipairs(Navigator.rest or {}) do
        for _, leg in ipairs(group.legs or {}) do
            legs[#legs + 1] = apiLeg(leg, 1)
        end
    end
    return legs[1] and legs or nil
end

local function answer(callback, ...)
    local ok, fault = pcall(callback, ...)
    if not ok and geterrorhandler then
        pcall(geterrorhandler(), fault)
    end
end

local listeners = {}
local goalEvents = {}
local routeChanged, flushWaits, routeWaits, lastRouteFlush = false, false, false, -math.huge

local function goalIdNow()
    return Navigator.goal and Navigator.goal.id
end

local flushSoon
local function flush()
    flushWaits = false
    local batch, called = goalEvents, listeners
    goalEvents = {}
    for _, listener in ipairs(called) do
        for i = 1, #batch, 2 do
            if listener.active then
                answer(listener.callback, batch[i], batch[i + 1])
            end
        end
    end
    if not routeChanged or goalEvents[1] then
        return
    end
    local waited = GetTime() - lastRouteFlush
    if waited < ROUTE_EVENT_SECONDS then
        if not routeWaits then
            routeWaits = true
            C_Timer.After(ROUTE_EVENT_SECONDS - waited, function()
                routeWaits = false
                flushSoon()
            end)
        end
        return
    end
    routeChanged, lastRouteFlush = false, GetTime()
    for _, listener in ipairs(called) do
        if goalEvents[1] then
            routeChanged, lastRouteFlush = true, -math.huge
            return
        end
        if listener.active then
            answer(listener.callback, "route", goalIdNow())
        end
    end
end

flushSoon = function()
    if not flushWaits then
        flushWaits = true
        C_Timer.After(0, flush)
    end
end

local function listen(event, goal)
    if event == "route" then
        routeChanged = true
    else
        goalEvents[#goalEvents + 1] = event
        goalEvents[#goalEvents + 1] = goal.id
    end
    flushSoon()
end

function BearingsAPI.Subscribe(callback)
    if type(callback) ~= "function" then
        return nil
    end
    local listener = {callback = callback, active = true}
    local withListener = {}
    for i, other in ipairs(listeners) do
        withListener[i] = other
    end
    withListener[#withListener + 1] = listener
    listeners, Navigator.listen = withListener, listen
    Navigator.watch_state()
    return function()
        if not listener.active then
            return
        end
        listener.active = false
        local rest = {}
        for _, other in ipairs(listeners) do
            if other ~= listener then
                rest[#rest + 1] = other
            end
        end
        listeners = rest
        if not rest[1] then
            Navigator.listen, goalEvents, routeChanged = nil, {}, false
        end
    end
end

function BearingsAPI.FindWorldPath(map, startX, startY, goalX, goalY, callback)
    if type(map) ~= "number" or type(callback) ~= "function" or not (isFiniteNumber(startX) and isFiniteNumber(startY)
            and isFiniteNumber(goalX) and isFiniteNumber(goalY)) then
        return false, "invalid arguments"
    end
    return Navigator.find_path(map, startX * YD, startY * YD, goalX * YD, goalY * YD, function(route)
        if not route.found then
            answer(callback, nil, route.why or "no way on foot")
            return
        end
        local path, length = apiLeg(route, 1), 0
        for i = 2, #path.points do
            local a, b = path.points[i - 1], path.points[i]
            length = length + math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
        end
        path.map, path.length, path.cost = map, length, route.cost and route.cost / YD
        answer(callback, path)
    end)
end
