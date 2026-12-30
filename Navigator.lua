local _, addon = ...
local Route, Budget = addon.Course, addon.Pacing

local YD = 60
local URGENT_SECONDS = 2
local STAND_SECONDS, STOPPED_SEARCH_KEPT_SECONDS = 1, 5
local NEXT_SEARCH_LINE_LENGTH, NEXT_SEARCH_START_RANGE = 300 * YD, 10 * YD
local ON_LINE_DISTANCE = 4 * YD
local REPLAN_DISTANCE_FROM_LINE = 10 * YD
local MAX_ADJUST_STATES = 25000
local ADJUST_RETRY_MOVE_DISTANCE = 10 * YD
local ADJUST_WAIT_SECONDS = 3
local REPLAN_MESH_LENGTH_AHEAD = Route.AHEAD
local MAX_STEP_ALONG_LINE = 40 * YD
local ARRIVED_DISTANCE = 4 * YD
local PLAYER_GROUND_RANGE, GOAL_GROUND_RANGE = 3 * YD, 20 * YD
local RETRY_MOVE_DISTANCE = 200 * YD
local SHORT_RETRY_MOVE_DISTANCE = 5 * YD
local MIN_SAVED_SECONDS = 20
local FLIGHT_MIN_WALK_LENGTH = 300 * YD

local MAX_GOAL_PLACES = 3
local SURE_CROSSING_SECONDS = 30
local ERROR_RETRY_SECONDS = {2, 5, 15, 60}
local MAX_LEGS_WORK_TRIES = 3
local MAX_QUEUED_PATH_QUERIES = 8
local SAVED_RIDE_SECONDS = 1200

local CONTINENT_NAMES = {[0] = "the Eastern Kingdoms", [1] = "Kalimdor"}

local LEFT_FLIGHT_MASTER_DISTANCE = 40 * YD
local LANDED_PLACE_RANGE = 60 * YD
local FASTER_THAN_MOUNT_SPEED, STILL_MAX_SPEED = 20 * YD, 2 * YD
local MAX_GOAL_GROUNDS = 3
local FLOOR_SWITCH_FACTOR = 3
local SAME_CLICK_DISTANCE = 5 * YD
local PREVIOUS_GOAL_SECONDS = 60
local RIDE_START_LOOKS, RIDE_END_LOOKS = 3, 50

local Navigator = {}
addon.Navigator = Navigator

local CHAT_NAME = "|cff66ccffXal's Bearings|r"

local function say(text)
    print(CHAT_NAME .. " " .. text)
end

local function sayNote(text)
    print(CHAT_NAME .. ": " .. text)
end

local function distance(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

local function isReadable(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

local function positionFromMap()
    local uiMap = C_Map.GetBestMapForUnit("player")
    local mapPoint = isReadable(uiMap) and C_Map.GetPlayerMapPosition(uiMap, "player")
    if not isReadable(mapPoint) or not mapPoint then
        return nil
    end
    local u, v = mapPoint:GetXY()
    if not (isReadable(u) and isReadable(v)) then
        return nil
    end
    local map, point = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(u, v))
    if not (isReadable(map) and isReadable(point)) then
        return nil
    end
    local x, y = point:GetXY()
    if not (isReadable(x) and isReadable(y)) then
        return nil
    end
    return x, y, map
end

local function position()
    local x, y, _, map = UnitPosition("player")
    if not (isReadable(x) and isReadable(y) and isReadable(map)) then
        local ok
        ok, x, y, map = pcall(positionFromMap)
        if not ok or not x then
            return nil
        end
    end
    return x * YD, y * YD, map
end
Navigator.position = position

local toldRefusedData = false
Route.refused_data = function()
    if not toldRefusedData then
        toldRefusedData = true
        say("did not read its data files correctly on this computer. Please report this with the output of /bearingsprobe.")
    end
end

local routesByMap = {}
local sharedMeshesByMap = {}

local function createRoutes(map, coarse, noKeptSearch)
    local tiles = BearingsData and BearingsData[map]
    if not tiles then
        return nil
    end
    local gateGraphs = BearingsFar and BearingsFar[map]
    local floors = BearingsFloors and BearingsFloors[map]
    local spawnFloors = BearingsSpawnFloors and BearingsSpawnFloors[map]
    local portals = BearingsPortals and BearingsPortals[map]
    local heights = BearingsHeights and BearingsHeights[map]
    sharedMeshesByMap[map] = sharedMeshesByMap[map] or Route.shared()
    return Route.new({
        shared = sharedMeshesByMap[map],
        grounds = BearingsGrounds and BearingsGrounds[map],
        areas = BearingsAreas and BearingsAreas[map],
        map = function(key)
            return tiles[key] and tiles[key][1]
        end,
        gates = function(key)
            return tiles[key] and tiles[key][2]
        end,
        marks = function(key)
            return tiles[key] and tiles[key][3]
        end,

        floors = floors and function(key)
            return floors[key]
        end,
        spawnFloors = spawnFloors and function(key)
            return spawnFloors[key]
        end,
        portals = portals and function(key)
            return portals[key]
        end,
        heights = heights and function(key)
            return heights[key]
        end,

        far = gateGraphs and function(key)
            return gateGraphs[key]
        end,
        form = gateGraphs and gateGraphs.form,
        ends = addon.Transit and function(place, backward)
            return addon.Transit.ends(map, place, backward)
        end,
        stops = addon.Transit and function(key)
            return addon.Transit.stops(map, key)
        end,
    }, coarse, noKeptSearch)
end
local function routesOf(map)
    if routesByMap[map] == nil then
        routesByMap[map] = createRoutes(map) or false
    end
    return routesByMap[map]
end

if addon.Transit then
    function addon.Transit.plain(map, xs, ys, key)
        local mapRoutes = routesOf(map)
        return mapRoutes and Route.plain(mapRoutes, xs, ys, key) or false
    end
end

local landingWork

local function dropGoalSearches()
    landingWork = nil
    for _, mapRoutes in pairs(routesByMap) do
        if mapRoutes then
            Route.cleared(mapRoutes)
        end
    end
end

local HOP = 5
local planJob
local lookNextFrame
local legsWork
local nearestSearch
local pathQueries, pathQuery = {}, nil
local MAX_NEAREST_WAYS = 6
local NEARER_MIN_SAVED_COST = 10 * YD
local SAME_SHOP_DISTANCE = 20 * YD

local idleRead, idleReadDone
local stand
local nextSearch

local SEARCH_TEXT_AFTER_SECONDS, NO_WAY_TEXT_SECONDS = 1, 10
local clock = 0
local FLOOR_CHECK_SECONDS, FLOOR_REPLAN_SECONDS, FLOOR_HOLD_DISTANCE = 1, 10, 20 * YD
local floorCheckAt, floorDoubts, floorReplanAt, floorHold = 0, 0, -FLOOR_REPLAN_SECONDS, nil

local function floorTest(map, mapRoutes, x, y, measured)
    local limits = measured or mapRoutes and addon.Ribbon.measure(map, x, y, clock)
    if not limits then
        return nil
    end
    return function(key, triangle)
        local low, high = Route.height(mapRoutes, key, triangle)
        return not low or addon.Ribbon.allows(limits, low, high)
    end
end
local searchBegan
local noWayText, noWaySince
local hintText, hintMap
local toldNoFlightsOn = {}

local perf = {long = 0, top = 0}
local function recordFault(text)
    perf.fault, perf.fault_at = text, clock
end

function Navigator.tell(event, goal)
    local listen = Navigator.listen
    if listen and (goal or event == "route") then
        listen(event, goal)
        if event == "route" then
            Navigator.watch_state(true)
        end
    end
end

local function setNoWay(text)
    searchBegan = nil
    if text ~= noWayText then
        noWayText, noWaySince = text, clock
        Navigator.tell("route", Navigator.goal)
    end
end
local lastPlace, lastPlaceMap
local clearedGoal, clearedAt
local offFloorCount
local lastLookMap, lastLookX, lastLookY, lastLookAt
local failedPlan

do
    local DECK_RANGE, BOARDING_RANGE, MAX_BOARDING_FALL_SECONDS = 60 * YD, 25 * YD, 1.35
    local STILL_LOOKS_AWAY_FROM_DOCK, RUNNING_LOOKS_AT_DOCK, MIN_RIDE_LOOKS, TELEPORT_SPEED = 15, 10, 15, 60 * YD
    local BRAKING_RANGE, BRAKING_LOOKS, RUNNING_LOOKS_AT_DEPARTURE = 250 * YD, 110, 25
    local ownSpeed, fallingSince, fallIsLong
    local slowestOwn, fastestOwn, fellSinceLook, fellLong, landedAfterLongFall
    local slowestInLook, fastestInLook, fellInLook, fellLongInLook, landedInLook
    local refusedDock, rideStart, rideGoal, cast, awaitsTransport, positionLost, refusedAfterSwim, wasGhost
    local looksOutOfRange, groundedOutOfRange = 0, 0
    local boarded, carriedLooks, carriedAt, fastestCarried = false, 0, nil, 0

    local function isSwimming()
        local swims = IsSwimming and IsSwimming()
        return isReadable(swims) and swims and true or false
    end

    function Navigator.sample_motion()
        local speed = GetUnitSpeed and GetUnitSpeed("player")
        ownSpeed = isReadable(speed) and type(speed) == "number" and speed * YD or nil
        slowestOwn = ownSpeed and math.min(slowestOwn or ownSpeed, ownSpeed)
        fastestOwn = math.max(fastestOwn or 0, ownSpeed or math.huge)
        local falling = IsFalling and IsFalling()
        if isReadable(falling) and falling then
            fallingSince, fellSinceLook = fallingSince or clock, true
            if clock - fallingSince >= MAX_BOARDING_FALL_SECONDS then
                fallIsLong, fellLong = true, true
            end
        else
            landedAfterLongFall = landedAfterLongFall or fallIsLong
            fallingSince, fallIsLong = nil, nil
        end
    end

    function Navigator.look_at_motion(x, y)
        if refusedDock and distance(x, y, refusedDock.x, refusedDock.y) > DECK_RANGE then
            refusedDock = nil
        end
        fastestInLook, fellInLook = fastestOwn or math.huge, fellSinceLook
        fellLongInLook, landedInLook = fellLong, landedAfterLongFall
        slowestInLook = fastestInLook < math.huge and slowestOwn or nil
        slowestOwn, fastestOwn, fellSinceLook = ownSpeed, ownSpeed or math.huge, fallingSince and true
        fellLong, landedAfterLongFall = fallIsLong, nil
    end

    function Navigator.forget_fall()
        fallingSince, fallIsLong, fellSinceLook, fellLong, landedAfterLongFall = nil, nil, nil, nil, nil
    end

    function Navigator.lose_position()
        positionLost = true
    end

    function Navigator.speed_of_look(speed)
        local known = not positionLost and speed or nil
        positionLost = nil
        return known
    end

    function Navigator.stands_on_deck()
        return Navigator.deck and fastestInLook == 0
    end

    local function boardingStop(map)
        local mapGoal = Navigator.goal and (Navigator.goal.hop or Navigator.goal)
        local via = mapGoal and mapGoal.via
        local stop = via and via.boat and via.place or mapGoal and not via and mapGoal.ride and mapGoal
        return stop and addon.Transit and addon.Transit.dock(map, stop.x, stop.y, YD)
    end

    local function wayLeftTo(stop)
        local line = Navigator.line
        return line and not line.stale and line.along[line.n] - line.nearest.here or distance(lastPlace.x, lastPlace.y, stop.x, stop.y)
    end

    local function isGrounded(speed)
        if not speed then
            return false
        end
        return speed < STILL_MAX_SPEED and (not slowestInLook or slowestInLook < STILL_MAX_SPEED)
                or slowestInLook and speed >= slowestInLook - STILL_MAX_SPEED and speed <= fastestInLook + STILL_MAX_SPEED
    end

    local function hasLeftDeck(deck, x, y, speed)
        if distance(x, y, deck.x, deck.y) <= DECK_RANGE then
            looksOutOfRange, groundedOutOfRange = 0, 0
            return false
        end
        if speed and speed > TELEPORT_SPEED then
            return true
        end
        looksOutOfRange = looksOutOfRange + 1
        groundedOutOfRange = isGrounded(speed) and groundedOutOfRange + 1 or 0
        return groundedOutOfRange >= RIDE_START_LOOKS or looksOutOfRange >= RIDE_END_LOOKS
    end

    local function isRefused(stop)
        return refusedDock and refusedDock.node == stop.node
    end

    local function standAtDock(map, dock)
        lastPlace, lastPlaceMap, offFloorCount = addon.Transit.landed_at(dock.place), map, 2
        Navigator.deck, refusedDock = dock, nil
    end

    function Navigator.look_at_deck(map, x, y, speed)
        local stop = boardingStop(map)
        if not lastPlace or lastPlaceMap ~= map then
            Navigator.deck = nil
            return
        end
        local deck = offFloorCount and Navigator.deck or nil
        local nearby = deck or stop
        if refusedDock and stop and stop.node == refusedDock.node and (wayLeftTo(stop) > DECK_RANGE
                or refusedAfterSwim and not (offFloorCount or isSwimming()) and wayLeftTo(stop) <= BOARDING_RANGE) then
            refusedDock = nil
        end
        if nearby and (fellLongInLook or landedInLook or isSwimming()) then
            deck, refusedDock = nil, distance(x, y, nearby.x, nearby.y) <= DECK_RANGE and nearby or refusedDock
            refusedAfterSwim = isSwimming()
        elseif deck and hasLeftDeck(deck, x, y, speed) then
            deck = nil
        elseif offFloorCount and not deck and stop and not isRefused(stop) and wayLeftTo(stop) <= BOARDING_RANGE
                and distance(x, y, stop.x, stop.y) <= DECK_RANGE then
            local mapRoutes = routesOf(map)
            local tile = mapRoutes.tiles[Route.key(x, y)]
            local platformPlace = Route.follow(mapRoutes, x, y, stop.place)
            if platformPlace then
                lastPlace, offFloorCount = platformPlace, nil
            elseif tile and tile.mesh then
                standAtDock(map, stop)
                deck, stop.boards = stop, true
            end
        end
        Navigator.deck = deck
        if not deck then
            looksOutOfRange, groundedOutOfRange = 0, 0
        end
    end

    function Navigator.reach_stop(map)
        local stop = offFloorCount and boardingStop(map)
        if stop and not isRefused(stop) then
            stop.boards = true
            standAtDock(map, stop)
        end
    end

    function Navigator.start_of_plan(map, x, y, allows, swims)
        if Navigator.deck and lastPlace and lastPlaceMap == map then
            return lastPlace.x, lastPlace.y, nil, false
        end
        return x, y, allows, swims
    end

    function Navigator.point_for_line(map, x, y)
        local deck = Navigator.deck
        if deck and lastPlace and lastPlaceMap == map then
            local stop = boardingStop(map)
            if not stop or stop.node ~= deck.node then
                return lastPlace.x, lastPlace.y
            end
        end
        return x, y
    end

    local function isCarried(speed)
        return speed and (speed > FASTER_THAN_MOUNT_SPEED or not fellInLook and speed > fastestInLook + STILL_MAX_SPEED)
    end

    function Navigator.looks_on_ride(looks, map, x, y, speed)
        local deck = Navigator.deck
        if fellLongInLook or landedInLook or isSwimming() then
            return 0
        end
        if deck and speed and speed <= TELEPORT_SPEED and speed > fastestInLook + STILL_MAX_SPEED
                and distance(x, y, deck.x, deck.y) > DECK_RANGE then
            return RIDE_START_LOOKS
        end
        local nearTransport = deck or addon.Transit and addon.Transit.dock(map, x, y, DECK_RANGE)
        if isCarried(speed) and (speed > FASTER_THAN_MOUNT_SPEED or nearTransport) then
            fastestCarried = math.max((looks or 0) > 0 and fastestCarried or 0, speed)
            return (looks or 0) + 1
        end
        return nearTransport and speed and fellInLook and looks or 0
    end

    local function isConfirmed()
        return boarded or carriedLooks >= MIN_RIDE_LOOKS
    end

    function Navigator.ride_begins(mapGoal, map, x, y)
        local stop = fastestCarried <= FASTER_THAN_MOUNT_SPEED and lastPlace and lastPlaceMap == map and boardingStop(map)
        boarded = Navigator.deck ~= nil or stop and wayLeftTo(stop) <= BOARDING_RANGE or false
        carriedLooks, carriedAt, rideStart = RIDE_START_LOOKS, {map = map, x = x, y = y}, {map = map, x = x, y = y}
        mapGoal.riding, mapGoal.slow, mapGoal.grounded, mapGoal.still = true, 0, 0, 0
        Navigator.ride, Navigator.deck, rideGoal, refusedDock, awaitsTransport = mapGoal, nil, Navigator.goal, nil, nil
    end

    function Navigator.forget_ride()
        local ride = Navigator.ride
        if ride then
            ride.riding, ride.slow, ride.grounded, ride.still = nil, nil, nil, nil
        end
        Navigator.ride, Navigator.ride_stop, rideGoal, boarded, carriedLooks, carriedAt = nil, nil, nil, false, 0, nil
    end

    function Navigator.teleport_cast()
        cast = {at = clock, map = lastLookMap}
    end

    function Navigator.has_teleported(map, speed)
        local teleported = cast and clock - cast.at <= addon.Transit.TELEPORT_LANDING_SECONDS
                and (cast.map ~= map or speed and speed > TELEPORT_SPEED)
        if teleported then
            cast, Navigator.deck = nil, nil
        end
        return teleported
    end

    function Navigator.became_ghost()
        local isGhost = UnitIsGhost and UnitIsGhost("player") and true or false
        local becameGhost = isGhost and not wasGhost
        wasGhost = isGhost
        if becameGhost then
            Navigator.deck = nil
        end
        return becameGhost
    end

    function Navigator.boarded_ride(map)
        local ride, deck = Navigator.ride, Navigator.deck
        if not ride and deck and deck.ride and lastPlaceMap == map and distance(lastLookX, lastLookY, deck.x, deck.y) > DECK_RANGE then
            Navigator.deck, boarded = nil, true
            return deck.ride
        end
        return ride and isConfirmed() and ride.ride and ride.map == map and not ride.via and ride.ride or nil
    end

    function Navigator.keep_ride(mapGoal)
        local ride = Navigator.ride
        if not ride or not mapGoal or mapGoal == ride then
            return mapGoal
        end
        if isConfirmed() or rideGoal == Navigator.goal then
            mapGoal.riding, mapGoal.slow, mapGoal.grounded, mapGoal.still = true, ride.slow, ride.grounded, ride.still
            Navigator.ride = mapGoal
        else
            Navigator.forget_ride()
        end
        return mapGoal
    end

    local function dockOfArrival(ride, map, x, y, hasTravelled)
        local runningLooks = hasTravelled and RUNNING_LOOKS_AT_DOCK or RUNNING_LOOKS_AT_DEPARTURE
        local landed = (ride.still or 0) >= RIDE_START_LOOKS or (ride.grounded or 0) >= runningLooks or ride.slow >= BRAKING_LOOKS
        if not (landed and not fellLongInLook and isConfirmed() and carriedAt and carriedAt.map == map and addon.Transit) then
            return nil
        end
        local dock = addon.Transit.dock(map, x, y, DECK_RANGE)
        return dock and distance(carriedAt.x, carriedAt.y, dock.x, dock.y) <= BRAKING_RANGE and dock or nil
    end

    local function isRideOver(ride, map, x, y, speed)
        if carriedAt and carriedAt.map ~= map or speed and speed > TELEPORT_SPEED then
            awaitsTransport = true
        end
        if isCarried(speed) then
            ride.slow, ride.grounded, ride.still = 0, 0, 0
            if speed <= TELEPORT_SPEED then
                carriedLooks, carriedAt, awaitsTransport = carriedLooks + 1, {map = map, x = x, y = y}, nil
            end
        else
            local grounded = not fellLongInLook and isGrounded(speed)
            ride.slow = ride.slow + 1
            ride.grounded = (ride.grounded or 0) + (grounded and 1 or 0)
            ride.still = (ride.still or 0) + (grounded and not fellInLook and speed < STILL_MAX_SPEED and 1 or 0)
        end
        if isSwimming() or landedInLook then
            return true
        end
        local hasTravelled = not rideStart or rideStart.map ~= map or distance(x, y, rideStart.x, rideStart.y) > DECK_RANGE
        local dock = dockOfArrival(ride, map, x, y, hasTravelled)
        if dock then
            standAtDock(map, dock)
            return true
        end
        if (ride.grounded or 0) >= RIDE_END_LOOKS then
            return true
        end
        if ride.still > 0 and not isConfirmed() and not (rideStart and rideStart.map ~= map) then
            return true
        end
        local slowLimit = isConfirmed() and not awaitsTransport and BRAKING_LOOKS or RIDE_END_LOOKS
        return ride.slow >= slowLimit or (ride.still or 0) >= (hasTravelled and STILL_LOOKS_AWAY_FROM_DOCK or RIDE_START_LOOKS)
    end

    function Navigator.ride_ends(ride, map, x, y, speed)
        if not isRideOver(ride, map, x, y, speed) then
            Navigator.ride, rideGoal = ride, Navigator.goal
            return false
        end
        Navigator.ride = ride
        Navigator.forget_ride()
        return true
    end
end

do
    local waitingForPlace, forgottenLookAt

    function Navigator.held_position()
        local x, y, map = position()
        if x then
            return x, y, map
        end
        if lastLookX and lastLookAt ~= forgottenLookAt and Budget.in_combat() and not (UnitOnTaxi and UnitOnTaxi("player")) then
            return lastLookX, lastLookY, lastLookMap, true
        end
    end

    function Navigator.failed_at()
        local from = Navigator.plan_from
        if from and from.held then
            return from.x, from.y, true
        end
        local x, y = Navigator.held_position()
        return x, y, nil
    end

    function Navigator.forget_held_place()
        forgottenLookAt = lastLookAt
    end

    function Navigator.when_placed(request)
        waitingForPlace = request
        if request and nearestSearch then
            nearestSearch, lookNextFrame = nil, true
        elseif nearestSearch then
            nearestSearch.retry = nil
        end
    end

    function Navigator.run_waiting()
        local request = waitingForPlace
        local _, _, map = position()
        if not (map and routesOf(map)) or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player"))
                or (UnitOnTaxi and UnitOnTaxi("player")) then
            return
        end
        waitingForPlace = nil
        if request then
            request()
        end
    end
end
local planErrors = 0
local nextPlanFull

local function notifyLines()
    if addon.Strokes then
        addon.Strokes.changed()
    end
    Navigator.tell("route", Navigator.goal)
end

local function notifyGoal()
    if addon.Amenities and addon.Amenities.goal_changed then
        pcall(addon.Amenities.goal_changed)
    end
end

local saveGoal
do
    local goalSavedInSession = false
    function saveGoal(goal)
        if type(BearingsSaved) ~= "table" then
            BearingsSaved = {}
        end
        local inside = goal and goal.inside
        BearingsSaved.goal = goal and {goal.map, goal.x / YD, goal.y / YD, goal.title, owner = goal.owner,
                                      noTeleports = goal.noTeleports, atThing = goal.atThing,
                                      inside = inside and {inside.map, inside.x / YD, inside.y / YD}} or nil
        goalSavedInSession = true
    end

    function Navigator.forget_earlier_goal()
        if not goalSavedInSession then
            saveGoal(nil)
        end
    end
end

local function saveRide(map, ride)
    if type(BearingsSaved) ~= "table" then
        BearingsSaved = {}
    end
    local goal = Navigator.goal
    BearingsSaved.ride = ride and goal and time and {map = map, from = ride.from.node, to = ride.to.node, toMap = ride.to.map,
                                                    goalMap = goal.map, x = goal.x, y = goal.y, at = time()} or nil
end

local function savedRideOn(map)
    local ride, goal = type(BearingsSaved) == "table" and BearingsSaved.ride, Navigator.goal
    if type(ride) == "table" and ride.map == map and ride.goalMap == goal.map and type(ride.x) == "number" and type(ride.y) == "number"
            and math.abs(ride.x - goal.x) <= YD and math.abs(ride.y - goal.y) <= YD
            and type(ride.at) == "number" and time and time() - ride.at <= SAVED_RIDE_SECONDS then
        return ride
    end
end

function Navigator.tell_if_off(quiet)
    if addon.Prefs.get("enabled") then
        return false
    end
    if not quiet then
        say("is off. Turn it on in the Wayfinder or in the options.")
    end
    return true
end

function Navigator.drop_road_routes()
    for _, mapRoutes in pairs(routesByMap) do
        if mapRoutes then
            mapRoutes.roadRoutes = nil
        end
    end
    if not Navigator.prefers_roads and addon.Highway then
        addon.Highway.forget()
    end
end

function Navigator.clear(reason)
    local goal = Navigator.goal
    if goal and not goal.from then
        clearedGoal, clearedAt = Navigator.goal, clock
        saveGoal(nil)
    end
    Navigator.goal, Navigator.line, planJob, nextPlanFull, planErrors = nil, nil, nil, nil, 0
    failedPlan = failedPlan and failedPlan.cast and clock < failedPlan.again and failedPlan or nil
    Navigator.rest = nil
    saveRide()
    searchBegan, noWayText, hintText = nil, nil, nil
    nearestSearch = nil
    dropGoalSearches()
    Navigator.drop_road_routes()
    for map, shared in pairs(sharedMeshesByMap) do
        if lastLookMap and map ~= lastLookMap then
            Route.forget(shared)
            sharedMeshesByMap[map], routesByMap[map] = nil, nil
        end
    end
    notifyLines()
    notifyGoal()
    Navigator.tell(reason or "cleared", goal)
end

function Navigator.clear_route()
    Navigator.when_placed(nil)
    local goal = Navigator.goal
    if not goal then
        return false
    end
    goal.aside = not goal.from or nil
    Navigator.done = goal
    Navigator.clear()
    lookNextFrame = true
    return true
end

local function countLegGroups()
    local stagedGroups, waitingGroups = 0, 0
    local groups = Navigator.rest
    for i = 1, groups and #groups or 0 do
        local group = groups[i]
        if group.staged then
            stagedGroups = stagedGroups + 1
            if group.todo or (legsWork and legsWork.group == group)
                    or (group.awaitsLanding and landingWork and landingWork.job) then
                waitingGroups = waitingGroups + 1
            end
        end
    end
    return stagedGroups, waitingGroups
end

local function hasGoodLine()
    return Navigator.line ~= nil and not Navigator.line.stale
end

do
    local function isAtHeldGoal(goal)
        return goal.atGoal ~= nil and goal.atGoal == Navigator.line and hasGoodLine() and not goal.hop
    end

    local function lineSecondsLeft()
        local line = Navigator.line
        local lineLength = line.along[line.n]
        local costLeft = line.cost or lineLength
        if lineLength > 0 then
            costLeft = math.max(lineLength - line.here, 0) * costLeft / lineLength
        end
        return costLeft / (addon.Transit.pace() * YD)
    end

    function Navigator.eta()
        local goal = Navigator.goal
        if not goal then
            return nil
        elseif isAtHeldGoal(goal) then
            return 0
        elseif failedPlan or noWayText then
            return nil
        end
        local line, mapGoal = Navigator.line, goal.hop or goal
        if hasGoodLine() and line.along and addon.Transit then
            local afterLine = (mapGoal.via or mapGoal.teleport) and mapGoal.afterSeconds or 0
            goal.arrivesAt = clock + lineSecondsLeft() + afterLine + (mapGoal.beyondSeconds or 0)
            return goal.arrivesAt - clock
        end
        local secondsLeft = goal.arrivesAt and goal.arrivesAt - clock
        if (line or mapGoal.flew or mapGoal.riding) and secondsLeft and secondsLeft > 0 then
            return secondsLeft
        end
        return nil
    end

    function Navigator.route_state()
        local goal = Navigator.goal
        if not goal then
            return nil
        end
        local mapGoal = goal.hop or goal
        if isAtHeldGoal(goal) then
            return "arrived"
        elseif hasGoodLine() or mapGoal.flew or mapGoal.riding then
            return "route"
        elseif noWayText then
            return "noway"
        end
        return "planning"
    end

    function Navigator.steps()
        local goal = Navigator.goal
        local mapGoal = goal and (goal.hop or goal)
        if not (mapGoal and hasGoodLine() and Navigator.line.along and addon.Transit) or mapGoal.flew or mapGoal.riding then
            return nil
        end
        local lineSeconds = lineSecondsLeft()
        local after = (mapGoal.via or mapGoal.teleport or mapGoal.hop) and mapGoal.stepsVia == mapGoal.via and mapGoal.steps
        if not after then
            return {{kind = "walk", seconds = lineSeconds}}
        end
        local steps = {}
        if after[1].kind ~= "walk" and lineSeconds >= 1 then
            steps[1] = {kind = "walk", seconds = lineSeconds}
        end
        for i, step in ipairs(after) do
            local copy = {}
            for key, value in pairs(step) do
                copy[key] = value
            end
            if i == 1 and step.kind == "walk" then
                copy.seconds = lineSeconds
            end
            steps[#steps + 1] = copy
        end
        return steps
    end
end

do
    local lastGoal, lastState
    function Navigator.watch_state(toldNow)
        local goal = Navigator.listen and Navigator.goal
        local state = goal and Navigator.route_state()
        if not toldNow and goal and goal == lastGoal and state ~= lastState then
            Navigator.tell("route", goal)
        end
        lastGoal, lastState = goal, state
    end
end

function Navigator.set_title(goal, title)
    goal.title = title
    saveGoal(goal)
end

function Navigator.notice()
    if Navigator.goal and hintText and hintMap == lastLookMap and addon.Transit and addon.Transit.none(hintMap)
            and not (UnitIsGhost and UnitIsGhost("player")) then
        return hintText
    end
end

function Navigator.status()
    if not Navigator.goal then
        local _, waitingGroups = countLegGroups()
        return waitingGroups > 0 and "Finding the best route" or nil
    elseif planJob and searchBegan and clock - searchBegan >= SEARCH_TEXT_AFTER_SECONDS then
        return "Finding the best route"
    elseif nearestSearch then
        return "Looking for the nearest " .. nearestSearch.name
    elseif noWayText and clock - noWaySince <= NO_WAY_TEXT_SECONDS and not (hasGoodLine() and not Navigator.line.away) then
        return noWayText
    elseif failedPlan and failedPlan.again and not failedPlan.cast and not Navigator.line then
        return "Stopped with an error, trying again"
    end
    local mapGoal = Navigator.goal.hop or Navigator.goal
    local stagedGroups, waitingGroups = countLegGroups()
    if mapGoal.flew and waitingGroups == 0 and (not Navigator.rest or Navigator.rest[1].afterGoal) then
        return "The way shows after the flight"
    end
    local text
    if mapGoal.teleport then
        text = "Use " .. mapGoal.teleport.name
    elseif mapGoal.via then
        local kind = mapGoal.via.boat
        if kind == 1 then
            text = "Take the portal"
        elseif kind == 2 then
            text = "Take the tram to " .. mapGoal.via.to.name
        else
            text = (kind and "Ride to " or "Fly to ") .. mapGoal.via.to.name
        end
    elseif mapGoal.hop then
        text = "Ride to " .. mapGoal.to
    elseif mapGoal.inside then
        text = "To the dungeon entrance"
    end
    if waitingGroups == 0 then
        return text
    end
    if stagedGroups == 1 then
        return "Finding the best route"
    end
    return string.format("Finding the best route (%d of %d)", stagedGroups - waitingGroups + 1, stagedGroups)
end

function Navigator.busy()
    local hasGoal = Navigator.goal ~= nil
    if not (hasGoal or Navigator.rest) then
        return nil
    end
    local lineReady = hasGoal and hasGoodLine()
    local stagedGroups, waitingGroups = countLegGroups()
    local castWait = failedPlan and failedPlan.cast and clock < failedPlan.again
    if not (nearestSearch or ((planJob or lookNextFrame or castWait) and hasGoal and not lineReady) or waitingGroups > 0) then
        return nil
    end
    return (lineReady and 1 or 0) + stagedGroups - waitingGroups, (hasGoal and 1 or 0) + stagedGroups
end

function Navigator.flight()
    local mapGoal = Navigator.goal and (Navigator.goal.hop or Navigator.goal)
    local via = mapGoal and mapGoal.via
    if via and not via.boat then
        return via.from.name, via.to.name, via.from.node, via.to.node
    end
end

local function doorAt(entranceData, i)
    return {map = entranceData[i], x = entranceData[i + 1], y = entranceData[i + 2], key = entranceData[i + 3],
            triangle = entranceData[i + 4]}
end

local function instanceEntrance(map, x, y)
    local entranceData = BearingsEntrances and BearingsEntrances[map]
    local _, _, playerMap = Navigator.held_position()
    if type(entranceData) ~= "table" or playerMap == map then
        return nil
    end
    local bestIndex, leastDistance
    for i = 1, #entranceData - 6, 7 do
        local distance = distance(entranceData[i + 5], entranceData[i + 6], x, y)
        if routesOf(entranceData[i]) and (not leastDistance or distance < leastDistance) then
            bestIndex, leastDistance = i, distance
        end
    end
    return bestIndex and doorAt(entranceData, bestIndex)
end

do
    local RAID_MAPS = {[249] = true, [309] = true, [409] = true, [469] = true, [509] = true, [531] = true, [533] = true}

    function Navigator.entrance_near(map, x, y, range, wantsRaid)
        local nearestDoor, leastDistance = nil, range
        for instanceMap, entranceData in pairs(BearingsEntrances or {}) do
            if wantsRaid == nil or wantsRaid == (RAID_MAPS[instanceMap] or false) then
                for i = 1, #entranceData - 6, 7 do
                    local doorDistance = distance(entranceData[i + 1], entranceData[i + 2], x, y)
                    if entranceData[i] == map and doorDistance <= leastDistance then
                        nearestDoor, leastDistance = doorAt(entranceData, i), doorDistance
                    end
                end
            end
        end
        return nearestDoor
    end
end

local function closedAreaDoor(map, x, y)
    for _, area in ipairs(BearingsInside and BearingsInside[map] or {}) do
        local isInside, last = false, #area - 1
        for i = 5, #area, 2 do
            local y1, y2 = area[i + 1], area[last + 1]
            if (y1 > y) ~= (y2 > y) and x < (area[last] - area[i]) * (y - y1) / (y2 - y1) + area[i] then
                isInside = not isInside
            end
            last = i
        end
        if isInside then
            return {map = map, x = area[1], y = area[2], key = area[3], triangle = area[4]}
        end
    end
end

do
    local GOAL_IDS_EACH_SECOND = 1024
    local lastGoalId = time and time() % 1048576 * GOAL_IDS_EACH_SECOND or 0
    local NO_REQUEST = {}
    local AT_ENTRANCE_DISTANCE = YD

    function Navigator.set(map, x, y, source, quiet, request)
        if Navigator.tell_if_off(source or quiet) then
            return
        end
        nearestSearch = nil
        local gridX, gridY, inside, fixed = x * YD, y * YD, nil, nil
        local hasMapData, door = routesOf(map), nil
        if not hasMapData then
            door = instanceEntrance(map, gridX, gridY)
        elseif not (request and request.inside) then
            door = closedAreaDoor(map, gridX, gridY)
                    or request and request.entrance and Navigator.entrance_near(map, gridX, gridY, AT_ENTRANCE_DISTANCE) or nil
        end
        if not hasMapData and not door then
            if not source and not quiet then
                say("has no map data for this place.")
            end
            return
        elseif door then
            inside = {map = map, x = gridX, y = gridY}
            fixed = {x = door.x, y = door.y, key = door.key, triangle = door.triangle}
            map, gridX, gridY = door.map, door.x, door.y
        elseif request and request.inside then
            inside, fixed = request.inside, request.fixed
        end

        if not source and not (request and request.restored) then
            Navigator.when_placed(nil)
        end
        local replaced = Navigator.goal
        local previousGoal, skip = Navigator.goal or (clearedGoal and clock - clearedAt <= PREVIOUS_GOAL_SECONDS and clearedGoal) or nil, nil
        local sameFloor = request and request.sameFloor
        if not source and not inside and not sameFloor and previousGoal and not previousGoal.from and previousGoal.map == map
                and distance(previousGoal.x, previousGoal.y, gridX, gridY) <= SAME_CLICK_DISTANCE then
            skip = previousGoal.skip or {}
            if previousGoal.place then
                skip[#skip + 1] = previousGoal.place
            end
        end
        dropGoalSearches()
        if nextSearch and nextSearch.result and nextSearch.map == map and nextSearch.x == gridX and nextSearch.y == gridY
                and lastLookMap == map
                and distance(nextSearch.fromX, nextSearch.fromY, lastLookX, lastLookY) <= NEXT_SEARCH_START_RANGE then
            Route.take_goal_search(routesOf(map), nextSearch.result)
        end
        nextSearch = nil
        if not (request and request.id) then
            lastGoalId = lastGoalId + 1
        end
        request = request or NO_REQUEST
        Navigator.goal = {map = map, x = gridX, y = gridY, from = source, skip = skip, inside = inside, fixed = fixed, title = request.title,
                        id = request.id or lastGoalId, owner = request.owner, hold = request.hold, noTeleports = request.noTeleports,
                        arrived = request.arrived, atThing = request.atThing}
        notifyGoal()
        if not source then
            saveGoal(Navigator.goal)
        end
        local keptRide = type(BearingsSaved) == "table" and BearingsSaved.ride
        if type(keptRide) == "table" and not (keptRide.goalMap == map and type(keptRide.x) == "number" and type(keptRide.y) == "number"
                and math.abs(keptRide.x - gridX) <= YD and math.abs(keptRide.y - gridY) <= YD) then
            saveRide()
        end
        Navigator.line, planJob, nextPlanFull, planErrors = nil, nil, nil, 0
        failedPlan = failedPlan and failedPlan.cast and clock < failedPlan.again and failedPlan or nil
        Navigator.rest = nil
        searchBegan, noWayText, hintText = clock, nil, nil
        lookNextFrame = true
        perf.set, perf.first, perf.complete, perf.long = debugprofilestop(), nil, nil, 0
        notifyLines()
        if replaced and not (request.holdsBack and not replaced.from) then
            Navigator.tell("replaced", replaced)
        end
        if not source and not request.restored and addon.Attend then
            addon.Attend.replace_kept()
        end
        return true
    end
end

function Navigator.nearest(places, name, retry)
    local x, y, map, held = Navigator.held_position()
    if not (x and routesOf(map)) then
        say("has no map data for this place.")
        return
    elseif #places == 0 then
        say("knows no " .. name .. " on this map.")
        return
    end
    local nearestStraight
    for _, candidate in ipairs(places) do
        if not nearestStraight or distance(x, y, candidate.x, candidate.y) < distance(x, y, nearestStraight.x, nearestStraight.y) then
            nearestStraight = candidate
        end
    end

    local function setGoalAt(candidate)
        if Navigator.set(map, candidate.x / YD, candidate.y / YD) then
            Navigator.goal.fixed = {x = candidate.x, y = candidate.y, key = candidate.key, triangle = candidate.triangle}
            Navigator.goal.skip = nil
            return Navigator.goal
        end
    end
    local goal = setGoalAt(nearestStraight)
    if not goal or #places == 1 then
        return
    end
    local placeBefore, allows, swims = lastPlaceMap == map and lastPlace or nil, nil, Navigator.swam
    if not held then
        allows, swims = floorTest(map, routesOf(map), x, y), IsSwimming and IsSwimming()
    end
    x, y, allows, swims = Navigator.start_of_plan(map, x, y, allows, swims)
    nearestSearch = {name = name, map = map, goal = goal, go = setGoalAt, retry = retry, job = coroutine.create(function(budget)
        local mapRoutes = routesOf(map)
        local playerPlace
        playerPlace, budget = Route.place(mapRoutes, x, y, placeBefore, PLAYER_GROUND_RANGE, budget, nil, swims, nil, nil, true, allows)
        if not playerPlace then
            return {again = held}
        end
        Route.stand(mapRoutes, playerPlace)

        local network = addon.Transit.network(map, map, goal.x, goal.y, routesOf)
        local ordered = {}
        for _, candidate in ipairs(places) do
            addon.Transit.aim(network, candidate.x, candidate.y)
            budget = coroutine.yield()
            ordered[#ordered + 1] = {at = candidate, far = candidate == nearestStraight and -1
                    or math.min(distance(playerPlace.x, playerPlace.y, candidate.x, candidate.y),
                            addon.Transit.least(network, playerPlace.x, playerPlace.y) * addon.Transit.pace() * YD)}
        end
        table.sort(ordered, function(a, b)
            return a.far < b.far
        end)
        local bestPlace, leastCost, goalCost = nil, math.huge, nil
        local withWay, plansTried = {}, 0
        for i = 1, #ordered do
            local candidate = ordered[i].at
            if ordered[i].far >= leastCost or #withWay >= MAX_NEAREST_WAYS or plansTried >= 2 * MAX_NEAREST_WAYS then
                break
            end
            local besidePlanned
            for _, other in ipairs(withWay) do
                besidePlanned = besidePlanned or distance(candidate.x, candidate.y, other.x, other.y) <= SAME_SHOP_DISTANCE
            end
            if not besidePlanned then
                plansTried = plansTried + 1
                local travel
                addon.Transit.aim(network, candidate.x, candidate.y)
                travel, budget = Route.travel(network, playerPlace, {x = candidate.x, y = candidate.y, key = candidate.key,
                        triangle = candidate.triangle}, budget)
                local cost = travel and travel.cost
                if candidate == nearestStraight then
                    goalCost = cost
                end
                if cost then
                    withWay[#withWay + 1] = candidate
                    if cost < leastCost then
                        bestPlace, leastCost = candidate, cost
                    end
                end
            end
        end
        return {place = bestPlace, nearer = bestPlace ~= nil and bestPlace ~= nearestStraight
                and (not goalCost or leastCost < goalCost - NEARER_MIN_SAVED_COST)}
    end)}
end

function Navigator.set_on_map(uiMap, u, v, quiet, request)
    local map, point = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(u, v))
    if not map or not point then
        if not quiet then
            say("cannot use this map.")
        end
        return
    end
    local x, y = point:GetXY()
    return Navigator.set(map, x, y, nil, quiet, request)
end

local function goalOnMap(map)
    local finalGoal = Navigator.goal
    if finalGoal.hop and finalGoal.hop.map == map then
        return Navigator.keep_ride(finalGoal.hop)
    end
    local ride = savedRideOn(map)
    local from, to = ride and addon.Transit.entry(map, ride.from), ride and addon.Transit.entry(ride.toMap, ride.to)
    local boardedRide = Navigator.boarded_ride(map)
    if boardedRide then
        from, to = boardedRide.from, boardedRide.to
        saveRide(map, boardedRide)
    end
    finalGoal.hop = from and to and {map = map, x = from.x, y = from.y, place = from.place, to = to.name, ride = {from = from, to = to},
            hop = true, riding = true, slow = RIDE_END_LOOKS - RIDE_START_LOOKS} or nil
    return Navigator.keep_ride(finalGoal.hop or (finalGoal.map == map or addon.Transit and routesOf(map)) and finalGoal or nil)
end

local function planOtherFloors(mapRoutes, fromPlace, goalPlace, way, budget, costOnly, pickFloor)
    local otherFloors = goalPlace.floors
    goalPlace.floors = nil
    local lastPlanned = goalPlace
    if pickFloor and otherFloors and not goalPlace.next and not (way.found
            and (goalPlace.known or way.length <= FLOOR_SWITCH_FACTOR * distance(fromPlace.x, fromPlace.y, goalPlace.x, goalPlace.y))) then
        local firstFloor = goalPlace
        for _, otherFloor in ipairs(otherFloors) do
            if not otherFloor.beside then
                local floorWay
                floorWay, budget = Route.plan(mapRoutes, fromPlace, otherFloor, budget, true, nil, costOnly)
                lastPlanned = otherFloor
                if floorWay.found and not (way.found
                        and way.length <= (goalPlace == firstFloor and FLOOR_SWITCH_FACTOR or 1) * floorWay.length) then
                    way, goalPlace = floorWay, otherFloor
                end
            end
        end
    end
    return way, goalPlace, lastPlanned, budget
end

local function planOtherGrounds(mapRoutes, fromPlace, goalPlace, way, goalX, goalY, skip, budget, costOnly, atThing)
    local avoidParts = {}
    for _ = 2, MAX_GOAL_GROUNDS do
        if way.found or not goalPlace.part then
            break
        end
        avoidParts[goalPlace.part] = true
        local otherGround
        otherGround, budget = Route.place(mapRoutes, goalX, goalY, nil, GOAL_GROUND_RANGE, budget, fromPlace, nil, avoidParts, skip,
                nil, nil, atThing)
        if not (otherGround and otherGround.part) then
            break
        end
        goalPlace = otherGround
        goalPlace.floors = nil
        way, budget = Route.plan(mapRoutes, fromPlace, goalPlace, budget, true, nil, costOnly)
    end
    return way, goalPlace, budget
end

local function crossingIsSure(network, startPlace, goalPoint, travel, budget)
    local crossing, other
    if travel.extra == math.huge then
        return false, budget
    end
    local margin = SURE_CROSSING_SECONDS * addon.Transit.pace() * YD + math.max(travel.extra or 0, 0)
    for _, step in ipairs(travel.steps) do
        local ride = step.ride
        crossing = crossing or ride and ride.from.target ~= ride.to.target and ride
    end
    local rides = crossing.from.rides
    for k, ride in ipairs(rides) do
        if ride == crossing then
            table.remove(rides, k)
        end
    end
    other, budget = Route.travel(network, startPlace, goalPoint, budget, travel.cost + margin)
    table.insert(rides, crossing)
    return not other, budget
end

local function travelTo(network, startPlace, mapGoal, budget)
    local isOtherMap = mapGoal.map ~= network.targets[0].map
    local goalPlace, travel, roughTravel, isSure = mapGoal.fixed or not isOtherMap and mapGoal.place, nil, nil, nil
    if goalPlace and (mapGoal.ride or mapGoal.fixed or goalPlace.part) then
        travel, budget = Route.travel(network, startPlace, goalPlace, budget)
        return travel, goalPlace, budget
    elseif isOtherMap then
        local goalPoint = {x = mapGoal.x, y = mapGoal.y, key = Route.key(mapGoal.x, mapGoal.y)}
        roughTravel, budget = Route.travel(network, startPlace, goalPoint, budget)
        if roughTravel then
            isSure, budget = crossingIsSure(network, startPlace, goalPoint, roughTravel, budget)
        end
        if not roughTravel or isSure then
            return roughTravel, nil, budget
        end
    end
    goalPlace = nil
    local nodes, goalTarget = {}, network.targets[network.goalSide]
    for _, node in ipairs(network.nodes) do
        if node.target == goalTarget then
            nodes[#nodes + 1] = node
        end
    end
    table.sort(nodes, function(a, b)
        return distance(a.x, a.y, mapGoal.x, mapGoal.y) < distance(b.x, b.y, mapGoal.x, mapGoal.y)
    end)
    for i = isOtherMap and 0 or 1, math.min(#nodes, MAX_GOAL_PLACES) do
        local placeBefore = goalPlace
        goalPlace, budget = Route.place(goalTarget.routes, mapGoal.x, mapGoal.y, nil, GOAL_GROUND_RANGE, budget, nodes[i], nil, nil,
                mapGoal.skip, nil, nil, mapGoal.atThing)
        if goalPlace and not (placeBefore and Route.is_same_place(placeBefore, goalPlace)) then
            travel, budget = Route.travel(network, startPlace, goalPlace, budget)
        end
        if travel then
            return travel, goalPlace, budget
        end
    end
    return roughTravel, nil, budget
end

local function planToGoal(mapRoutes, map, startPlace, x, y, mapGoal, budget, fullPlan, forLegs, startNode)
    local route
    local function preferRoads(way, toPlace, target)
        if forLegs or not (way.found and Navigator.prefers_roads) or UnitIsGhost and UnitIsGhost("player") then
            return way
        end
        if way.again and not (target.road and not target.road.chain) then
            way, budget = Route.plan(mapRoutes, startPlace, toPlace, budget, true)
            if not way.found then
                return way
            end
        end
        local line = not mapGoal.landing and Navigator.plan_from and Navigator.plan_from.line
        local trip
        if line and line.onRoads and line.map == map then
            local nearest = Navigator.plan_from.nearest
            local distanceFromLine = distance(startPlace.x, startPlace.y, nearest.px, nearest.py)
            trip = {line = line, at = nearest.at, strayed = math.max((line.strayed or 0) - nearest.here / 10, 0) + distanceFromLine,
                    costLeft = line.mostCost - addon.Highway.cost_walked(line, nearest.here) + distanceFromLine}
        end
        local roadRoutes = mapRoutes.roadRoutes
        if not roadRoutes or roadRoutes.rate ~= addon.Wayfind.RATED then
            roadRoutes = {exact = createRoutes(map, nil, true), coarse = createRoutes(map, true, true), rate = addon.Wayfind.RATED}
            mapRoutes.roadRoutes = roadRoutes
        end
        Route.take_lengths(roadRoutes.coarse, mapRoutes, startPlace)
        local planner = {}
        function planner.between(fromPlace, place, budgetLeft, guide)
            local exact, coarse = roadRoutes.exact, roadRoutes.coarse
            if guide then
                exact.guide = guide
                Route.take_lengths(exact, coarse, startPlace)
            end
            return Route.plan(guide and exact or coarse, fromPlace, place, budgetLeft, true)
        end
        function planner.costs_to(place, backward, nodes, mostCost, budgetLeft)
            return Route.costs_to(roadRoutes.coarse, place, backward, nodes, mostCost, budgetLeft)
        end
        function planner.avoided_length(anyWay, budgetLeft)
            return Route.avoided_length(mapRoutes, anyWay, budgetLeft)
        end
        way, target.road, budget = addon.Highway.way(map, startPlace, toPlace, way, target.road, trip, planner, budget)
        return way
    end
    if mapGoal.via then
        route, budget = Route.plan(mapRoutes, startPlace, mapGoal.via.place, budget, fullPlan)
        route = preferRoads(route, mapGoal.via.place, mapGoal)
        route.map = map
        return route, budget
    end

    if mapGoal.teleport and not forLegs then
        route, budget = Route.plan(mapRoutes, startPlace, startPlace, budget)
        route.map = map
        return route, budget
    end

    local goalNode = mapGoal.ride and mapGoal.ride.from.node
    local function planBetween(fromPlace, toPlace, fromNode, toNode, whole, costOnly)
        if whole and fromNode and toNode and addon.Transit then
            local tableWay = addon.Transit.walk(map, fromNode, toNode, fromPlace, toPlace)
            if tableWay ~= nil then
                return tableWay or {found = false}, budget
            end
        end
        local way
        way, budget = Route.plan(mapRoutes, fromPlace, toPlace, budget, whole, nil, costOnly)
        return way, budget
    end

    local function planToPlace(goalPlace, costOnly)
        local way, lastPlanned
        way, budget = planBetween(startPlace, goalPlace, startNode, goalNode, fullPlan, costOnly)
        way, goalPlace, lastPlanned, budget = planOtherFloors(mapRoutes, startPlace, goalPlace, way, budget, costOnly, not forLegs)
        if lastPlanned ~= goalPlace and not (forLegs or costOnly) then
            way.again = true
        end
        if not mapGoal.ride then
            way, goalPlace, budget = planOtherGrounds(mapRoutes, startPlace, goalPlace, way, mapGoal.x, mapGoal.y, mapGoal.skip, budget,
                    costOnly, mapGoal.atThing)
        end
        return way, goalPlace
    end

    local function tellNoFlights()
        if not addon.Transit.none(map) then
            return
        end
        local _, _, playerMap = Navigator.held_position()
        local where = map ~= playerMap and CONTINENT_NAMES[map]
        if not where then
            hintText, hintMap = "No flights known: route can be longer", map
        end
        if not toldNoFlightsOn[map] then
            toldNoFlightsOn[map] = true
            if where then
                sayNote("no flight paths known in " .. where .. " yet. Speak to a flight master there to add flights to your routes.")
            else
                sayNote("no flight paths known yet. Speak to a flight master to add flights to your routes.")
            end
        end
    end

    local function canChooseFlight()
        return not mapGoal.chose and addon.Transit and not (UnitIsGhost and UnitIsGhost("player"))
    end
    if canChooseFlight() then
        mapGoal.steps = nil
    end
    local travelSpeed = addon.Transit and addon.Transit.pace() * YD

    local function timedLength(leg)
        return math.max(leg.length, leg.cost or 0)
    end

    local network, journey
    local function rideBelow(limitSeconds)
        network = network or addon.Transit.network(map, mapGoal.map, mapGoal.x, mapGoal.y, routesOf, forLegs or mapGoal.ride)
        if journey == nil and network and addon.Transit.least(network, x, y) < limitSeconds then
            local travel, goalPlace
            travel, goalPlace, budget = travelTo(network, startPlace, mapGoal, budget)
            journey = travel and addon.Transit.journey(map, travel) or false
            if journey then
                journey.goalPlace = goalPlace
                journey.mostSeconds = travel.extra == math.huge and math.huge or addon.Transit.end_cost(travel) / travelSpeed
            end
        end
        return journey and (journey.ride or journey.crossing) and journey.seconds < limitSeconds
    end

    local function keepReadyTeleports()
        if not (forLegs or mapGoal.ride or mapGoal.landing) then
            mapGoal.readyTeleports = addon.Transit.ready_teleports()
        end
    end

    local function teleportBelow(limitSeconds, rideLimited)
        if forLegs or mapGoal.ride or mapGoal.landing or mapGoal.noTeleport or not addon.Transit.teleports
                or Navigator.goal and Navigator.goal.noTeleports then
            return nil
        end
        keepReadyTeleports()
        local fastest, candidates, networks = math.max(travelSpeed, addon.Transit.speed() * YD), {}, {}
        for _, teleport in ipairs(addon.Transit.teleports()) do
            local least, landingNetwork = teleport.seconds + distance(teleport.x, teleport.y, mapGoal.x, mapGoal.y) / fastest, nil
            if teleport.map ~= mapGoal.map and teleport.seconds < limitSeconds then
                if networks[teleport.map] == nil then
                    networks[teleport.map] = addon.Transit.network(teleport.map, mapGoal.map, mapGoal.x, mapGoal.y, routesOf) or false
                end
                landingNetwork = networks[teleport.map]
                least = landingNetwork and teleport.seconds + addon.Transit.least(landingNetwork, teleport.x, teleport.y) or math.huge
            end
            local isHere = landingNetwork and teleport.map == map and distance(x, y, teleport.x, teleport.y) <= LEFT_FLIGHT_MASTER_DISTANCE
            if least < math.huge and not isHere then
                candidates[#candidates + 1] = {teleport = teleport, least = least, network = landingNetwork}
            end
        end
        table.sort(candidates, function(a, b)
            return a.least < b.least
        end)
        local best, goalPlace, goalNetwork = nil, nil, nil
        local mostLimit = rideLimited and journey and not journey.goalPlace
                and limitSeconds + journey.mostSeconds - journey.seconds or limitSeconds
        for _, candidate in ipairs(candidates) do
            goalNetwork = goalNetwork or candidate.network and candidate.least < mostLimit and candidate.network
        end
        if goalNetwork then
            goalPlace = mapGoal.fixed or journey and journey.goalPlace or mapGoal.map == map and mapGoal.place
            if not goalPlace then
                local goalTarget, nearest = goalNetwork.targets[goalNetwork.goalSide], nil
                for _, node in ipairs(goalNetwork.nodes) do
                    if node.target == goalTarget and (not nearest or distance(node.x, node.y, mapGoal.x, mapGoal.y)
                            < distance(nearest.x, nearest.y, mapGoal.x, mapGoal.y)) then
                        nearest = node
                    end
                end
                goalPlace, budget = Route.place(goalTarget.routes, mapGoal.x, mapGoal.y, nil, GOAL_GROUND_RANGE, budget, nearest, nil, nil,
                        mapGoal.skip, nil, nil, mapGoal.atThing)
            end
            if goalPlace and rideLimited and journey and not journey.goalPlace then
                local exactRide
                exactRide, budget = Route.travel(network, startPlace, goalPlace, budget)
                if exactRide then
                    limitSeconds = limitSeconds + exactRide.cost / travelSpeed - journey.seconds
                end
            end
        end
        for _, candidate in ipairs(candidates) do
            local teleport, limit = candidate.teleport, best and best.seconds or limitSeconds
            if candidate.least >= limit then
                break
            end
            local landingRoutes, landing = routesOf(teleport.map), teleport.place
            if landingRoutes and not landing then
                landing, budget = Route.place(landingRoutes, teleport.x, teleport.y, nil, GOAL_GROUND_RANGE, budget)
            end
            local landingNetwork = landing and (candidate.network
                    or addon.Transit.network(teleport.map, mapGoal.map, mapGoal.x, mapGoal.y, routesOf, true))
            local travel
            if landingNetwork and goalPlace then
                travel, budget = Route.travel(landingNetwork, landing, goalPlace, budget)
            end
            if landingNetwork and not travel then
                travel, _, budget = travelTo(landingNetwork, landing, mapGoal, budget)
            end
            local crossing = travel and candidate.network and addon.Transit.journey(teleport.map, travel).crossing
            local seconds = travel and (crossing or not candidate.network)
                    and teleport.seconds + (candidate.network and addon.Transit.end_cost(travel) or travel.cost) / travelSpeed
            if seconds and seconds < limit then
                best = {teleport = teleport, landing = landing, seconds = seconds, crossing = crossing, travel = travel,
                        arrivalSeconds = teleport.seconds + addon.Transit.end_cost(travel) / travelSpeed}
            end
        end
        local stillReady = addon.Transit.ready_teleports()
        for key in pairs(mapGoal.readyTeleports) do
            if not stillReady[key] then
                mapGoal.readyTeleports[key] = nil
            end
        end
        if best then
            for _, ready in ipairs(addon.Transit.teleports()) do
                if ready.id == best.teleport.id and ready.map == best.teleport.map and ready.x == best.teleport.x
                        and ready.y == best.teleport.y then
                    return best
                end
            end
        end
        return nil
    end

    local function lineToTeleport(choice)
        local teleport, landing = choice.teleport, choice.landing
        mapGoal.teleport = {name = teleport.name, map = teleport.map, x = landing.x, y = landing.y, place = landing,
                floor = teleport.place and landing or nil, crossing = choice.crossing, readiedAt = mapGoal.readiedAt}
        mapGoal.readiedAt = nil
        local dropped = Navigator.line and Navigator.line.droppedTeleport
        if dropped and dropped.name == teleport.name then
            mapGoal.teleport.fromX, mapGoal.teleport.fromY, mapGoal.teleport.readiedAt = dropped.fromX, dropped.fromY, dropped.readiedAt
        end
        mapGoal.chose, mapGoal.hop, mapGoal.via, mapGoal.afterSeconds = true, nil, nil, choice.arrivalSeconds
        local steps = {{kind = "teleport", seconds = teleport.seconds, name = teleport.name}}
        for _, step in ipairs(addon.Transit.steps(choice.travel)) do
            steps[#steps + 1] = step
        end
        mapGoal.steps, mapGoal.stepsVia = steps, nil
        route, budget = Route.plan(mapRoutes, startPlace, startPlace, budget)
        route.map = map
        return route, budget
    end

    local function lineToRide()
        local target, ride, crossing = mapGoal, journey.ride, journey.crossing
        if crossing then
            local hop = mapGoal.hop
            target = {map = map, x = crossing.from.x, y = crossing.from.y, place = crossing.from.place, to = crossing.to.name,
                    ride = crossing, hop = true}
            if hop and hop.ride.from.node == crossing.from.node and hop.ride.to.node == crossing.to.node then
                target.groups, target.road = hop.groups, hop.road
            end
        end
        if not mapGoal.ride then
            mapGoal.hop = crossing and target or nil
        end
        target.chose, target.steps = true, journey.steps
        if crossing then
            target.beyondSeconds = journey.beyondSeconds
        end
        target.afterSeconds = math.max((journey.afterSeconds or 0) - (journey.beyondSeconds or 0), 0)
        local toPlace, toNode = target.place, crossing and crossing.from.node
        if ride then
            toPlace, toNode = ride.from.place, ride.from.node
            target.via = {place = toPlace, from = ride.from, to = ride.next, boat = ride.from.boat, map = map, path = ride.path,
                    after = {found = true, rough = true, n = 0, x = {}, y = {}}, land = ride.to.place,
                    there = crossing and target.place or journey.goalPlace}
        end
        target.stepsVia = target.via
        route, budget = planBetween(startPlace, toPlace, startNode, toNode, true)
        route = preferRoads(route, toPlace, target)
        route.map = map
        return route, budget
    end

    if mapGoal.map ~= map then
        tellNoFlights()
        local rides = rideBelow(math.huge)
        local teleport = canChooseFlight() and teleportBelow(rides and journey.seconds - MIN_SAVED_SECONDS or math.huge, rides)
        if teleport then
            return lineToTeleport(teleport)
        elseif rides then
            return lineToRide()
        elseif network and addon.Transit.least(network, x, y) < math.huge then
            return {found = false}, budget
        end
        return {found = false, why = "no zeppelin and no ship goes to the map of the goal", short = "No transport to the goal"}, budget
    elseif canChooseFlight() and rideBelow(distance(x, y, mapGoal.x, mapGoal.y) / travelSpeed - MIN_SAVED_SECONDS) then
        mapGoal.chose = true
        local teleport = teleportBelow(journey.seconds - MIN_SAVED_SECONDS, true)
        if teleport then
            return lineToTeleport(teleport)
        end
        return lineToRide()
    end
    local choosing = canChooseFlight()
    local function exactWalk()
        if route.costOnly then
            route, budget = planBetween(startPlace, mapGoal.place, startNode, goalNode, fullPlan)
            route.map = map
        elseif choosing and route.found and not (forLegs or Route.holds(mapRoutes, startPlace, mapGoal.place)) then
            route.again = true
        end
        route = preferRoads(route, mapGoal.place, mapGoal)
        route.map = map
        return route, budget
    end
    local placeBefore = mapGoal.place
    route, mapGoal.place = planToPlace(mapGoal.place, choosing)
    if mapGoal.place ~= placeBefore then
        journey = nil
    end
    route.map = map
    if not canChooseFlight() then
        return exactWalk()
    end
    local walkSeconds = route.found and timedLength(route) / travelSpeed or math.huge

    mapGoal.chose = true
    if not mapGoal.ride then
        mapGoal.hop = nil
    end
    if route.found and route.length < FLIGHT_MIN_WALK_LENGTH then
        keepReadyTeleports()
        return exactWalk()
    end
    tellNoFlights()

    local rides = rideBelow(walkSeconds - MIN_SAVED_SECONDS)
    local teleport = teleportBelow((rides and journey.seconds or walkSeconds) - MIN_SAVED_SECONDS, rides)
    if teleport then
        return lineToTeleport(teleport)
    elseif rides then
        return lineToRide()
    end
    return exactWalk()
end

local function planFromPlace(mapRoutes, map, playerPlace, x, y, mapGoal, budget, fullPlan)
    if mapGoal.map ~= map then
        return (planToGoal(mapRoutes, map, playerPlace, x, y, mapGoal, budget, fullPlan))
    end
    if not mapGoal.place and mapGoal.fixed then
        local ground = mapGoal.fixed
        mapGoal.place = {x = ground.x, y = ground.y, key = ground.key, triangle = ground.triangle}
    end
    if not mapGoal.place then
        mapGoal.place, budget = Route.place(mapRoutes, mapGoal.x, mapGoal.y, nil, GOAL_GROUND_RANGE, budget, playerPlace, nil, nil,
                mapGoal.skip, nil, nil, mapGoal.atThing)
        if not mapGoal.place then
            return {found = false, why = "the goal is not on ground that the map has", short = "No ground at the goal"}
        end
        if mapGoal.skip then
            if not mapGoal.place.next then
                mapGoal.skip = nil
            end
            if not mapGoal.floor then
                mapGoal.floor = true
                if mapGoal.place.all then
                    say("showed each floor at this place: the goal is on the first one again.")
                elseif mapGoal.place.next then
                    say("takes the next floor at this place.")
                end
            end
        end
    end
    local route = planToGoal(mapRoutes, map, playerPlace, x, y, mapGoal, budget, fullPlan)
    if not route.found and playerPlace.steep then
        route.steep = true
    end
    return route
end

local function copyOfGoal(mapGoal)
    local copy = {}
    for key, value in pairs(mapGoal) do
        copy[key] = value
    end
    return copy
end

local function dropLanding()
    local work = landingWork
    landingWork = nil
    if work and work.routes then
        Route.cleared(work.routes)
    end
end

local function startLanding(map, mapGoal, landing, fullPlan, rideLegs)
    local mapRoutes = routesOf(map)
    if not (mapRoutes and landing and landing.place) then
        return
    end
    local copy = copyOfGoal(mapGoal.ride and Navigator.goal or mapGoal)
    copy.flew, copy.riding, copy.slow, copy.quick, copy.teleport, copy.road, copy.landing = nil, nil, nil, nil, nil, nil, true
    if fullPlan or mapGoal.ride then
        copy.via, copy.chose, copy.there = nil, nil, nil
        if not copy.ride then
            copy.place = nil
        end
    end
    local work = {map = map, goal = Navigator.goal, mapGoal = mapGoal, copy = copy, node = landing.node, x = landing.x, y = landing.y,
                  speed = addon.Transit.speed(), routes = mapRoutes, rideLegs = rideLegs}
    work.job = coroutine.create(function(budget)
        local start
        start, budget = Route.place(mapRoutes, landing.x, landing.y, landing.place, PLAYER_GROUND_RANGE, budget, nil, false, nil, nil,
                true)
        if not start then
            return {found = false}
        end
        work.start = start
        Route.stand(mapRoutes, start)
        return planFromPlace(mapRoutes, map, start, landing.x, landing.y, copy, budget, fullPlan)
    end)
    landingWork = work
end

local PLANNED_GOAL_FIELDS = {"place", "skip", "floor", "via", "chose", "hop", "afterSeconds", "steps", "stepsVia", "road"}
local function adoptGoalCopy(mapGoal, copy)
    for _, key in ipairs(PLANNED_GOAL_FIELDS) do
        mapGoal[key] = copy[key]
    end
end

local function takeLanding(work, map, mapGoal, playerPlace)
    local result, start = work.result, work.start
    local usable = result and start and work.map == map and work.goal == Navigator.goal and work.mapGoal == mapGoal
            and start.key == playerPlace.key and distance(start.x, start.y, playerPlace.x, playerPlace.y) <= LANDED_PLACE_RANGE
    local followed = usable and Route.follow(work.routes, playerPlace.x, playerPlace.y, start)
    usable = followed and followed.key == playerPlace.key and followed.triangle == playerPlace.triangle
    if usable and Route.is_same_place(start, playerPlace) and work.speed == addon.Transit.speed() then
        adoptGoalCopy(mapGoal.ride and Navigator.goal or mapGoal, work.copy)
        return result
    end
    if usable and result.found then
        adoptGoalCopy(mapGoal.ride and Navigator.goal or mapGoal, work.copy)
        work.adopted = true
        return nil
    end
    if work.routes then
        Route.cleared(work.routes)
    end
    return nil
end

local function startPlan(playerWaits, adjustTo, full, reason)
    Budget.note_plan(reason or "held")
    idleRead, idleReadDone = nil, nil
    if stand then
        stand.job = nil
    end
    searchBegan = playerWaits and (searchBegan or clock) or nil
    local x, y, map, held = Navigator.held_position()
    local mapGoal = goalOnMap(map)
    if mapGoal then
        mapGoal.news = nil
    end
    local mapRoutes = routesOf(map)

    local fullPlan = nextPlanFull or full
    local allows, swims = nil, Navigator.swam
    if not held then
        allows, swims = floorTest(map, mapRoutes, x, y), IsSwimming and IsSwimming()
    end
    Navigator.plan_from = {x = x, y = y, held = held, trail = {}}
    if Navigator.line then
        local nearest = Navigator.line.nearest
        Navigator.plan_from.line = Navigator.line
        Navigator.plan_from.nearest = {here = nearest.here, at = nearest.at, px = nearest.px, py = nearest.py}
    end
    x, y, allows, swims = Navigator.start_of_plan(map, x, y, allows, swims)
    planJob = coroutine.create(function(budget)
        if not mapGoal then
            return {found = false, why = "the goal is on a different map", short = "The goal is on a different map"}
        end
        local playerPlace
        playerPlace, budget = Route.place(mapRoutes, x, y, lastPlaceMap == map and lastPlace or nil, PLAYER_GROUND_RANGE, budget, nil,
                swims, nil, nil, true, allows)
        if not playerPlace then
            return {found = false, off = true, why = "the player is not on ground that the map has", short = "No ground under you"}
        end
        lastPlace, lastPlaceMap, offFloorCount = playerPlace, map, Navigator.deck and 2 or nil
        Route.stand(mapRoutes, playerPlace)
        if adjustTo then
            local route = Route.plan(mapRoutes, playerPlace, adjustTo, budget, nil, MAX_ADJUST_STATES)
            route.map, route.leastLeft = map, Navigator.line and Navigator.line.leastLeft
            return route
        end
        local work = landingWork
        landingWork = nil
        local landed = work and takeLanding(work, map, mapGoal, playerPlace)
        if landed then
            return landed
        end
        if work and work.adopted then
            mapGoal = goalOnMap(map)
        end
        if mapGoal.ride and not mapGoal.chose then
            mapGoal = Navigator.goal
            mapGoal.chose = nil
        end
        local planFull = fullPlan
        if work and work.adopted then
            planFull = nil
        end
        return planFromPlace(mapRoutes, map, playerPlace, x, y, mapGoal, budget, planFull)
    end)
end

local function withBox(leg)
    local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
    for i = 1, leg.n do
        local x, y = leg.x[i], leg.y[i]
        x0, x1, y0, y1 = math.min(x0, x), math.max(x1, x), math.min(y0, y), math.max(y1, y)
    end
    leg.x0, leg.x1, leg.y0, leg.y1 = x0, x1, y0, y1
    return leg
end

local function walkLeg(map, route)
    if route.n < 2 then
        return nil
    end
    return withBox({map = map, n = route.n, x = route.x, y = route.y, jumps = route.jumps, jumpX = route.jumpX, jumpY = route.jumpY,
            talls = route.talls, tallX = route.tallX, tallY = route.tallY, lifts = route.lifts, liftX = route.liftX, liftY = route.liftY,
            insides = route.insides, insideFrom = route.insideFrom, insideTo = route.insideTo})
end

local function rideLeg(map, ax, ay, bx, by, endMap)
    return withBox({map = map, map2 = endMap, ride = true, n = 2, x = {ax, bx}, y = {ay, by}})
end

local CORNER_CUT_PASSES = 2
local function ridePathLeg(map, row, ax, ay, bx, by)
    local xs, ys = {}, {}
    for i = 3, #row, 2 do
        xs[#xs + 1], ys[#ys + 1] = row[i], row[i + 1]
    end
    for _ = 1, CORNER_CUT_PASSES do
        local n, smoothX, smoothY = #xs, {}, {}
        smoothX[1], smoothY[1] = xs[1], ys[1]
        for i = 2, n - 1 do
            smoothX[#smoothX + 1], smoothY[#smoothY + 1] = 0.75 * xs[i] + 0.25 * xs[i - 1], 0.75 * ys[i] + 0.25 * ys[i - 1]
            smoothX[#smoothX + 1], smoothY[#smoothY + 1] = 0.75 * xs[i] + 0.25 * xs[i + 1], 0.75 * ys[i] + 0.25 * ys[i + 1]
        end
        smoothX[#smoothX + 1], smoothY[#smoothY + 1] = xs[n], ys[n]
        xs, ys = smoothX, smoothY
    end
    if ax then
        table.insert(xs, 1, ax)
        table.insert(ys, 1, ay)
    end
    if bx then
        xs[#xs + 1], ys[#ys + 1] = bx, by
    end
    return withBox({map = map, ride = true, n = #xs, x = xs, y = ys})
end

local function addRideLegs(legs, map, fromNode, toNode, ax, ay, bx, by)
    local rows = addon.Transit.lines(map, fromNode, toNode)
    if not rows then
        legs[#legs + 1] = rideLeg(map, ax, ay, bx, by)
        return
    end
    local pieceBefore
    for k, row in ipairs(rows) do
        local piece = ridePathLeg(map, row, k == 1 and ax or nil, k == 1 and ay or nil, k == #rows and bx or nil, k == #rows and by or nil)
        if pieceBefore then
            legs[#legs + 1] = rideLeg(map, pieceBefore.x[pieceBefore.n], pieceBefore.y[pieceBefore.n], piece.x[1], piece.y[1])
        end
        legs[#legs + 1], pieceBefore = piece, piece
    end
end

local function addWayLegs(legs, via)
    local x, y = via.place.x, via.place.y
    local previousNode = via.from
    for i, node in ipairs(via.path) do
        if node.how == "walk" then
            local route = node.route
            if route then
                legs[#legs + 1] = walkLeg(via.map, route)
                x, y = route.x[route.n], route.y[route.n]
            else
                x, y = node.x, node.y
            end
        else
            local nextNode = via.path[i + 1]
            local walkAfter = via.after
            if nextNode then
                walkAfter = nextNode.how == "walk" and nextNode.route or nil
            end
            local endX, endY = node.x, node.y
            if walkAfter and walkAfter.n > 0 then
                endX, endY = walkAfter.x[1], walkAfter.y[1]
            end
            addRideLegs(legs, via.map, previousNode.node, node.node, x, y, endX, endY)
            x, y = endX, endY
        end
        previousNode = node
    end
    legs[#legs + 1] = walkLeg(via.map, via.after)
end

local function planWalkSteps(mapRoutes, via, budget)
    local previousNode = via.from
    for _, node in ipairs(via.path) do
        local tableWay
        if node.how == "walk" and not node.route then
            tableWay = addon.Transit.walk(via.map, previousNode.node, node.node)
        end
        if tableWay ~= nil then
            node.route = tableWay or nil
        elseif node.how == "walk" and not node.route then
            local fromPlace, toPlace = previousNode.place, node.place
            if not fromPlace then
                fromPlace, budget = Route.place(mapRoutes, previousNode.x, previousNode.y, nil, GOAL_GROUND_RANGE, budget)
            end
            if fromPlace and not toPlace then
                toPlace, budget = Route.place(mapRoutes, node.x, node.y, nil, GOAL_GROUND_RANGE, budget, fromPlace)
            end
            local route
            if fromPlace and toPlace then
                route, budget = Route.plan(mapRoutes, fromPlace, toPlace, budget, true)
            end
            node.route = route and route.found and route or nil
        end
        previousNode = node
    end
    return budget
end

local function forgetWalks(via, removeNow)
    for _, node in ipairs(via.path) do
        node.route = nil
    end
    via.after = removeNow and {found = true, n = 0, x = {}, y = {}} or via.after
    via.after.rough = true
end

local function giveWork(group, isNeededNow, work)
    group.work = work
    if isNeededNow then
        group.staged, group.todo = true, work
    end
end

local waysAfterGoal = {}
local function groundKey(place)
    return place and place.key .. " " .. place.triangle or "unknown"
end

local function makeOnwardGroup(finalGoal, goalPlace)
    local group = {map = finalGoal.map, legs = {}, afterGoal = true, from = goalPlace}
    local placesAfter = finalGoal.after
    local function wayKey(ax, ay, nextPlace)
        return finalGoal.map .. " " .. ax .. " " .. ay .. " " .. nextPlace.x .. " " .. nextPlace.y
    end

    local kept, x, y = {}, finalGoal.x, finalGoal.y
    for _, nextPlace in ipairs(placesAfter) do
        kept[wayKey(x, y, nextPlace)] = waysAfterGoal[wayKey(x, y, nextPlace)]
        x, y = nextPlace.x, nextPlace.y
    end
    waysAfterGoal = kept

    local function fillLegs()
        local legs = {}
        local ax, ay, fromPlace = finalGoal.x, finalGoal.y, goalPlace
        for i, nextPlace in ipairs(placesAfter) do
            local waysByGround = waysAfterGoal[wayKey(ax, ay, nextPlace)]
            local way = waysByGround and waysByGround[groundKey(fromPlace)]
            if way == nil then
                group.legs = legs
                return i, ax, ay, fromPlace
            elseif not way then
                break
            end
            if way.leg then
                way.leg.later = nextPlace.later
                legs[#legs + 1] = way.leg
            end
            ax, ay, fromPlace = nextPlace.x, nextPlace.y, way.to
        end
        group.legs = legs
    end
    local function showLegs()
        if addon.Strokes then
            addon.Strokes.changed()
        end
        return fillLegs()
    end
    giveWork(group, fillLegs() ~= nil, function(budget)
        local mapRoutes = createRoutes(finalGoal.map)
        local i, ax, ay, fromPlace = showLegs()
        while mapRoutes and i do
            local nextPlace = placesAfter[i]
            local key, ground = wayKey(ax, ay, nextPlace), groundKey(fromPlace)
            if not fromPlace then
                fromPlace, budget = Route.place(mapRoutes, ax, ay, nil, GOAL_GROUND_RANGE, budget)
            end
            local toPlace, route
            if fromPlace then
                toPlace, budget = Route.place(mapRoutes, nextPlace.x, nextPlace.y, nil, GOAL_GROUND_RANGE, budget, fromPlace)
            end
            if toPlace then
                route, budget = Route.plan(mapRoutes, fromPlace, toPlace, budget, true)
            end
            waysAfterGoal[key] = waysAfterGoal[key] or {}
            waysAfterGoal[key][ground] = route and route.found and {leg = walkLeg(finalGoal.map, route), to = toPlace} or false
            i, ax, ay, fromPlace = showLegs()
        end
    end)
    return group
end

local function addOnwardGroup(groups, finalGoal, goalPlace)
    goalPlace = goalPlace or finalGoal.knownPlace
    finalGoal.knownPlace = goalPlace
    if finalGoal.after then
        if not finalGoal.onward or goalPlace and groundKey(finalGoal.onward.from) ~= groundKey(goalPlace) then
            finalGoal.onward = makeOnwardGroup(finalGoal, goalPlace)
        end
        groups[#groups + 1] = finalGoal.onward
    end
end

local function goalPlaceOfLegs(goal)
    return goal.teleport and goal.teleport.goalPlace or goal.via and goal.via.there or goal.place
end

local function startOnwardGroupAt(finalGoal, goalPlace)
    if finalGoal.teleport then
        finalGoal.teleport.goalPlace = goalPlace
    elseif finalGoal.place then
        return
    end
    finalGoal.knownPlace = goalPlace
    for i, group in ipairs(Navigator.rest or {}) do
        if group.afterGoal and groundKey(group.from) ~= groundKey(goalPlace) then
            finalGoal.onward = makeOnwardGroup(finalGoal, goalPlace)
            Navigator.rest[i] = finalGoal.onward
        end
    end
end

local function planWalkAfter(mapRoutes, via, hop, budget)
    if via.after.rough and via.land and via.there then
        local landNode = via.path[#via.path]
        local walkAfter = hop and landNode and addon.Transit.walk(via.map, landNode.node, hop.ride.from.node, via.land, via.there)
        if walkAfter == nil then
            walkAfter, budget = Route.plan(mapRoutes, via.land, via.there, budget, true)
        end
        if walkAfter and walkAfter.found then
            via.after = walkAfter
        end
    end
    return budget
end

local function planLegsFromLanding(group, landing, landingPlace, target, skip, legsBefore)
    giveWork(group, true, function(budget)
        local map = group.map
        local mapRoutes = createRoutes(map, true)
        if not mapRoutes then
            return
        end
        local landPlace = landingPlace
        if not landPlace then
            landPlace, budget = Route.place(mapRoutes, landing.x, landing.y, nil, GOAL_GROUND_RANGE, budget)
        end
        local mapGoal = {map = map, x = target.x, y = target.y, skip = skip, hop = target.ride and true, ride = target.ride,
                         atThing = target.atThing}
        local knownGround = target.ride and target.place or target.fixed
        if landPlace and knownGround then
            mapGoal.place = {x = knownGround.x, y = knownGround.y, key = knownGround.key, triangle = knownGround.triangle}
        elseif landPlace then
            mapGoal.place, budget = Route.place(mapRoutes, target.x, target.y, nil, GOAL_GROUND_RANGE, budget, landPlace, nil, nil, skip,
                    nil, nil, target.atThing)
        end
        if not mapGoal.place then
            return
        end
        local route
        route, budget = planToGoal(mapRoutes, map, landPlace, landing.x, landing.y, mapGoal, budget, true, true,
                landingPlace and landing.node)
        if route.found then
            local legs = {}
            for _, leg in ipairs(legsBefore or {}) do
                legs[#legs + 1] = leg
            end
            legs[#legs + 1] = walkLeg(map, route)
            if mapGoal.via then
                budget = planWalkSteps(mapRoutes, mapGoal.via, budget)
                budget = planWalkAfter(mapRoutes, mapGoal.via, mapGoal.ride and mapGoal, budget)
                addWayLegs(legs, mapGoal.via)
            end
            group.legs = legs
            if target == Navigator.goal then
                startOnwardGroupAt(target, goalPlaceOfLegs(mapGoal))
            end
        end
    end)
end

local legsAfterLine

local function flightLegs(map, takeoff, flightNodes)
    local rideLegs, previous = {}, takeoff
    for _, flightNode in ipairs(flightNodes) do
        addRideLegs(rideLegs, map, previous.node, flightNode.node, previous.x, previous.y, flightNode.x, flightNode.y)
        previous = flightNode
    end
    return rideLegs
end

local function showLanding(work)
    local result = work.result
    if not (result.found and result.n) then
        return
    end
    local groupBefore = {map = work.map, legs = {}}
    for _, leg in ipairs(work.rideLegs or {}) do
        groupBefore.legs[#groupBefore.legs + 1] = leg
    end
    groupBefore.legs[#groupBefore.legs + 1] = walkLeg(work.map, result)
    local groups = legsAfterLine(groupBefore, work.copy)
    if not (work.copy.ride or work.copy.hop) then
        addOnwardGroup(groups, Navigator.goal, goalPlaceOfLegs(work.copy))
    end
    Navigator.rest = groups
    notifyLines()
end

function Navigator.legs_from_ride(map, mapGoal)
    local stop = Navigator.ride_stop
    if not stop or stop.map ~= map or mapGoal.map ~= map or mapGoal.hop then
        return nil
    end
    local group = {map = map, legs = stop.rideLegs or {}}
    planLegsFromLanding(group, stop, stop.place, mapGoal, Navigator.goal.skip, stop.rideLegs or {})
    return {group}
end

local function flightEndGroup(map, mapGoal, plannedNode)
    local landing, takeoff, flightNodes = addon.Transit.landing(map)
    if not landing or landing.node == plannedNode then
        return nil
    end
    local rideLegs = flightLegs(map, takeoff, flightNodes)
    local group = {map = map, legs = rideLegs}
    if mapGoal.map == map then
        planLegsFromLanding(group, landing, landing.place, mapGoal, Navigator.goal.skip, rideLegs)
    end
    return group
end

local function crossingGroup(map, startX, startY, fromStop, toStop)
    local rowsHere = addon.Transit.lines(map, fromStop.node, toStop.node)
    local rowsThere = addon.Transit.lines(toStop.map, fromStop.node, toStop.node)
    local legs = {}
    if rowsHere and rowsThere then
        for k, row in ipairs(rowsHere) do
            legs[#legs + 1] = k == 1 and ridePathLeg(map, row, startX, startY) or ridePathLeg(map, row)
        end
        local lastHere, firstThere = legs[#legs], ridePathLeg(toStop.map, rowsThere[1])
        legs[#legs + 1] = rideLeg(map, lastHere.x[lastHere.n], lastHere.y[lastHere.n], firstThere.x[1], firstThere.y[1], toStop.map)
        for k, row in ipairs(rowsThere) do
            legs[#legs + 1] = k == #rowsThere and ridePathLeg(toStop.map, row, nil, nil, toStop.x, toStop.y) or ridePathLeg(toStop.map, row)
        end
    else
        legs[1] = rideLeg(map, startX, startY, toStop.x, toStop.y, toStop.map)
    end
    return {map = map, legs = legs}
end

function legsAfterLine(groupBefore, mapGoal)
    local function crossingGroups(groups, map, x, y, ride, finalGoal)
        groups[#groups + 1] = crossingGroup(map, x, y, ride.from, ride.to)
        while ride do
            local toStop, nextRide = ride.to, ride.nextRide
            if nextRide or toStop.map == finalGoal.map then
                local farGroup = {map = toStop.map, legs = {}}
                planLegsFromLanding(farGroup, toStop, toStop.place, nextRide
                        and {x = nextRide.from.x, y = nextRide.from.y, hop = true, place = nextRide.from.place, ride = nextRide}
                        or finalGoal, not nextRide and finalGoal.skip or nil)
                groups[#groups + 1] = farGroup
            end
            if nextRide then
                groups[#groups + 1] = crossingGroup(toStop.map, nextRide.from.x, nextRide.from.y, nextRide.from, nextRide.to)
            end
            ride = nextRide
        end
        return groups
    end
    local finalGoal = Navigator.goal
    mapGoal = mapGoal or finalGoal
    local hop = mapGoal.ride and mapGoal or mapGoal.hop
    mapGoal = hop or mapGoal
    local via, teleport = mapGoal.via, mapGoal.teleport
    local groups = {groupBefore}
    if teleport then
        if not teleport.groups then
            local crossing, group = teleport.crossing, {map = teleport.map, legs = {}}
            teleport.groups = {group}
            if crossing then
                planLegsFromLanding(group, teleport, teleport.place, {x = crossing.from.x, y = crossing.from.y, hop = true,
                        place = crossing.from.place, ride = crossing})
                crossingGroups(teleport.groups, teleport.map, crossing.from.x, crossing.from.y, crossing, finalGoal)
            else
                planLegsFromLanding(group, teleport, teleport.place, finalGoal, finalGoal.skip)
            end
        end
        for _, group in ipairs(teleport.groups) do
            groups[#groups + 1] = group
        end
    end
    if via then
        if not via.group then
            local group = {map = via.map, legs = {}}
            addWayLegs(group.legs, via)

            local needsPlans = via.after.rough
            for _, node in ipairs(via.path) do
                needsPlans = needsPlans or (node.how == "walk" and not node.route)
            end
            group.via = via
            giveWork(group, needsPlans, function(budget)
                local mapRoutes = createRoutes(via.map, true)
                if mapRoutes then
                    budget = planWalkSteps(mapRoutes, via, budget)
                    budget = planWalkAfter(mapRoutes, via, hop, budget)
                    group.legs = {}
                    addWayLegs(group.legs, via)
                end
            end)
            via.group = group
        end
        groups[#groups + 1] = via.group
    end
    if hop then
        hop.groups = hop.groups or crossingGroups({}, hop.map, hop.x, hop.y, hop.ride, finalGoal)
        for _, group in ipairs(hop.groups) do
            groups[#groups + 1] = group
        end
    elseif not groupBefore then
        addOnwardGroup(groups, finalGoal, goalPlaceOfLegs(finalGoal))
    end
    return groups[1] and groups or nil
end

local function replaceOnwardGroup(groups, goal)
    for i = #groups, 1, -1 do
        if groups[i].afterGoal then
            table.remove(groups, i)
        end
    end
    local work = landingWork
    local shownGoal = work and work.goal == goal and work.result and work.result.found and work.copy or goal
    local goalPlace = goalPlaceOfLegs(shownGoal)
    if (goal.reached or lastLookMap == goal.map) and (goalPlace or goal.knownPlace) and not (shownGoal.ride or shownGoal.hop) then
        addOnwardGroup(groups, goal, goalPlace)
    end
    return groups[1] and groups or nil
end

function Navigator.after(points)
    local doneGoal = Navigator.done
    local goal = Navigator.goal or doneGoal and doneGoal.reached and doneGoal
    if not goal then
        return
    end
    local known, n = goal.after or {}, points and not goal.inside and #points or 0
    local same = #known == n
    for i = 1, same and n or 0 do
        same = same and known[i].x == points[i].x * YD and known[i].y == points[i].y * YD and known[i].later == points[i].later
    end
    if same and (Navigator.goal or Navigator.rest or n == 0) then
        return
    end
    goal.after, goal.onward = n > 0 and {} or nil, nil
    for i = 1, n do
        goal.after[i] = {x = points[i].x * YD, y = points[i].y * YD, later = points[i].later}
    end

    if Navigator.line then
        Navigator.rest = legsAfterLine()
        notifyLines()
    elseif Navigator.rest or goal.riding or goal.flew or goal.reached then
        Navigator.rest = replaceOnwardGroup(Navigator.rest or {}, goal)
        notifyLines()
    end
end

local function routeIsIncomplete(waysOnly)
    if legsWork and not (waysOnly and legsWork.group.afterGoal) then
        return true
    end
    for _, group in ipairs(Navigator.rest or {}) do
        if group.todo and not (waysOnly and group.afterGoal) then
            return true
        end
    end
    return false
end

local function shownAndKeptGroups()
    local groups = {}
    local function add(list)
        for _, group in ipairs(list or {}) do
            groups[#groups + 1] = group
        end
    end
    add(Navigator.rest)
    for _, goal in pairs({Navigator.goal or false, Navigator.goal and Navigator.goal.hop or false, Navigator.done or false}) do
        if goal then
            add({goal.onward})
            add(goal.groups)
            add(goal.via and {goal.via.group})
            add(goal.teleport and goal.teleport.groups)
        end
    end
    return groups
end

local function planLegsAgain(removeNow)
    for _, group in ipairs(shownAndKeptGroups()) do
        if group.via then
            forgetWalks(group.via, removeNow)
        end
        if group.work then
            group.staged, group.todo, group.tries = true, group.work, nil
        end
        if removeNow then
            local rideLegs = {}
            for _, leg in ipairs(group.legs) do
                if leg.ride then
                    rideLegs[#rideLegs + 1] = leg
                end
            end
            if not group.work and #rideLegs < #group.legs then
                group.staged, group.awaitsLanding = true, true
            end
            group.legs = rideLegs
        end
    end
    notifyLines()
end

local function makeLegsWork()
    if legsWork then
        local wayWaits = false
        for _, group in ipairs(Navigator.rest or {}) do
            wayWaits = wayWaits or (group.todo and not group.afterGoal)
        end
        if not (wayWaits and legsWork.group.afterGoal) then
            return legsWork
        end
        legsWork.group.todo = legsWork.todo
    end
    local function takeWork(onlyWithNoLegs)
        for _, group in ipairs(Navigator.rest or {}) do
            local work = group.todo
            if work and not (onlyWithNoLegs and (group.afterGoal or #group.legs > 0)) then
                group.todo = nil
                return {group = group, todo = work, job = coroutine.create(function(budget)
                    work(budget)
                    notifyLines()
                end)}
            end
        end
    end
    return takeWork(true) or takeWork()
end

local advanceOnLine
do
    local WALKED_STEP_SLACK, OTHER_FLOOR_YARDS = 4 * YD, 3
    local MIN_TRAIL_STEP, RETRACED_WIDTH, NEARER_MARGIN = YD, 2 * YD, YD

    local function nearestOnLine(line, x, y, lastAlong, clip, firstAlong)
        local leastDistance, piece, bestX, bestY = math.huge, line.at, line.px, line.py
        local i = line.at
        while firstAlong and i > 1 and line.along[i] > firstAlong do
            i = i - 1
        end
        while i < line.n and line.along[i] <= lastAlong do
            local ax, ay, cx, cy = line.x[i], line.y[i], line.x[i + 1], line.y[i + 1]
            local edgeX, edgeY = cx - ax, cy - ay
            local lengthSquared = edgeX * edgeX + edgeY * edgeY
            local fraction = lengthSquared > 0 and ((x - ax) * edgeX + (y - ay) * edgeY) / lengthSquared or 0
            if clip and lengthSquared > 0 then
                fraction = math.min(fraction, (lastAlong - line.along[i]) / math.sqrt(lengthSquared))
            end
            if firstAlong and lengthSquared > 0 then
                fraction = math.max(fraction, (firstAlong - line.along[i]) / math.sqrt(lengthSquared))
            end
            local nx, ny = ax + fraction * edgeX, ay + fraction * edgeY
            if fraction <= 0 then
                nx, ny = ax, ay
            elseif fraction >= 1 then
                nx, ny = cx, cy
            end
            local distance = distance(x, y, nx, ny)
            if distance <= leastDistance then
                leastDistance, piece, bestX, bestY = distance, i, nx, ny
            end
            i = i + 1
        end
        return leastDistance, piece, bestX, bestY
    end

    local function heightsOnLine(mapRoutes, line, piece, x, y)
        local length = line.along[piece + 1] - line.along[piece]
        local fraction = length > 0 and distance(line.x[piece], line.y[piece], x, y) / length or 0
        if not (line.triangles[piece] and line.triangles[piece + 1]) then
            return nil
        end
        local startLow, startHigh = Route.height(mapRoutes, line.triangleKeys[piece], line.triangles[piece])
        local endLow, endHigh = Route.height(mapRoutes, line.triangleKeys[piece + 1], line.triangles[piece + 1])
        if startLow and endLow then
            return startLow + fraction * (endLow - startLow), startHigh + fraction * (endHigh - startHigh)
        end
    end

    local function isShortcut(line, walkedPiece, walkedX, walkedY, piece, x, y)
        if not lastPlace or lastPlaceMap ~= line.map or offFloorCount then
            return false
        end
        local mapRoutes = routesOf(line.map)
        local low, high = heightsOnLine(mapRoutes, line, piece, x, y)
        local walkedLow, walkedHigh = heightsOnLine(mapRoutes, line, walkedPiece, walkedX, walkedY)
        if low and walkedLow and (low > walkedHigh + OTHER_FLOOR_YARDS or high < walkedLow - OTHER_FLOOR_YARDS) then
            return false
        end
        return Route.straight(mapRoutes, lastPlace, {at = piece, n = line.n, x = line.x, y = line.y, triangles = line.triangles,
            triangleKeys = line.triangleKeys}, IsSwimming and IsSwimming())
    end

    local function lengthAt(line, piece, x, y)
        return line.along[piece] + distance(line.x[piece], line.y[piece], x, y)
    end

    local function moveTo(line, piece, x, y)
        line.at, line.px, line.py = piece, x, y
        line.here = lengthAt(line, piece, x, y)
    end

    local function startOfWayBack(line, firstAlong)
        local i = line.at
        if line.isLanding[i + 1] then
            return line.along[i]
        end
        while i > 1 and line.along[i] > firstAlong and not line.isLanding[i] do
            i = i - 1
        end
        return math.max(line.along[i], firstAlong)
    end

    local function nearestWalked(line, x, y)
        local reach = distance(x, y, line.seenX, line.seenY) + WALKED_STEP_SLACK
        line.seenX, line.seenY = x, y
        local leastDistance, piece, bestX, bestY = nearestOnLine(line, x, y, line.here + reach, true)
        local backDistance, backPiece, backX, backY = nearestOnLine(line, x, y, line.here, true,
            startOfWayBack(line, line.here - reach))
        local hasMargin = line.here > NEARER_MARGIN and leastDistance <= ON_LINE_DISTANCE
        if backDistance + (hasMargin and NEARER_MARGIN or 0) < leastDistance then
            return backDistance, backPiece, backX, backY, reach
        end
        return math.min(leastDistance, backDistance), piece, bestX, bestY, reach
    end

    local function turnsBack(fromX, fromY, cornerX, cornerY, x, y)
        local backX, backY = fromX - cornerX, fromY - cornerY
        local length = math.sqrt(backX * backX + backY * backY)
        local moveX, moveY = x - cornerX, y - cornerY
        return moveX * backX + moveY * backY > 0 and math.abs(moveX * backY - moveY * backX) <= RETRACED_WIDTH * length
    end

    local function withoutRetracedSteps(trail, startX, startY)
        local count, xs, ys = 1, {startX}, {startY}
        for i = 1, #trail, 2 do
            local x, y = trail[i], trail[i + 1]
            while count > 1 and turnsBack(xs[count - 1], ys[count - 1], xs[count], ys[count], x, y) do
                count = count - 1
            end
            if distance(x, y, xs[count], ys[count]) >= MIN_TRAIL_STEP then
                count = count + 1
                xs[count], ys[count] = x, y
            end
        end
        return count, xs, ys
    end

    local function retraceWalk(line, x, y)
        local reach = distance(x, y, line.seenX, line.seenY) + WALKED_STEP_SLACK
        line.seenX, line.seenY = x, y
        local _, piece, bestX, bestY = nearestOnLine(line, x, y, line.here + reach, true, line.here - reach)
        moveTo(line, piece, bestX, bestY)
    end

    local function moveShownPlace(line, x, y, maxStep, distanceFromNearest)
        local leastDistance, piece, bestX, bestY = nearestOnLine(line, x, y, line.here + maxStep)
        local walkedDistance, walkedPiece, walkedX, walkedY, reach = nearestWalked(line, x, y)
        local isPastWalk = lengthAt(line, piece, bestX, bestY) > line.here + reach
        if not isPastWalk or walkedDistance <= ON_LINE_DISTANCE and (walkedDistance <= leastDistance + NEARER_MARGIN
                or not isShortcut(line, walkedPiece, walkedX, walkedY, piece, bestX, bestY)) then
            leastDistance, piece, bestX, bestY = walkedDistance, walkedPiece, walkedX, walkedY
        end
        if leastDistance > ON_LINE_DISTANCE and distanceFromNearest < leastDistance then
            piece, bestX, bestY = line.nearest.at, line.nearest.px, line.nearest.py
        end
        moveTo(line, piece, bestX, bestY)
    end

    function advanceOnLine(line, x, y, maxStep)
        if line.n < 2 then
            return distance(x, y, line.x[1], line.y[1])
        end
        local leastDistance, piece, bestX, bestY = nearestOnLine(line.nearest, x, y, line.nearest.here + maxStep)
        moveTo(line.nearest, piece, bestX, bestY)
        if line.trail then
            local trail = line.trail
            line.trail = nil
            trail[#trail + 1], trail[#trail + 2] = x, y
            local count, xs, ys = withoutRetracedSteps(trail, line.x[1], line.y[1])
            for i = 2, count do
                retraceWalk(line, xs[i], ys[i])
            end
        end
        moveShownPlace(line, x, y, maxStep, leastDistance)
        return leastDistance
    end
end

local function landingsOfLine(line)
    local isLandPoint, isLanding = {}, {}
    for k = 1, line.falls or 0 do
        isLandPoint[line.landX[k] .. ":" .. line.landY[k]] = true
    end
    for i = 1, next(isLandPoint) and line.n or 0 do
        isLanding[i] = isLandPoint[line.x[i] .. ":" .. line.y[i]]
    end
    return isLanding
end

local function finishPlan(route)
    if route.missed then
        local line = Navigator.line
        if line then
            line.missAt = line.missAt or clock
        end
        return
    end
    if not route.found then
        local x, y, held = Navigator.failed_at()

        failedPlan = {x = x or 0, y = y or 0, far = (route.off or route.steep) and SHORT_RETRY_MOVE_DISTANCE or RETRY_MOVE_DISTANCE,
                      held = held}
        planErrors = 0
        if not route.off and not Navigator.goal.hop then
            Navigator.goal.place = nil

            if Navigator.goal.fixed then
                Navigator.goal.fixed, failedPlan.far = nil, -1
            end
        end
        setNoWay(route.short or "No way on foot")

        if not Navigator.line and not Navigator.goal.told and not Navigator.goal.from then
            Navigator.goal.told = true
            say("found no way on foot: " .. (route.why or "the ground does not connect the two places") .. ".")
        end
        return
    end
    local mapGoal = Navigator.goal.hop or Navigator.goal
    failedPlan, nextPlanFull, planErrors = nil, route.again, 0
    if mapGoal.news and not mapGoal.via then
        nextPlanFull = true
    end
    searchBegan, noWayText = nil, nil
    local along = {0}
    for i = 2, route.n do
        along[i] = along[i - 1] + distance(route.x[i - 1], route.y[i - 1], route.x[i], route.y[i])
    end
    route.along, route.at, route.here, route.px, route.py = along, 1, 0, route.x[1], route.y[1]
    route.seenX, route.seenY = route.x[1], route.y[1]
    if Navigator.plan_from then
        route.trail = route.n > 1 and Navigator.plan_from.trail or nil
        Navigator.plan_from.trail = nil
    end
    route.nearest = setmetatable({at = 1, here = 0, px = route.x[1], py = route.y[1]}, {__index = route})

    local function lengthsAlong(count, xs, ys)
        local lengths = {}
        for k = 1, count or 0 do
            local markX, markY, leastDistance = xs[k], ys[k], math.huge
            lengths[k] = 0
            for i = 2, route.n do
                local ax, ay = route.x[i - 1], route.y[i - 1]
                local dx, dy = route.x[i] - ax, route.y[i] - ay
                local fraction = dx * dx + dy * dy
                fraction = fraction > 0 and math.max(0, math.min(1, ((markX - ax) * dx + (markY - ay) * dy) / fraction)) or 0
                local distance = distance(markX, markY, ax + fraction * dx, ay + fraction * dy)
                if distance < leastDistance then
                    leastDistance, lengths[k] = distance, along[i - 1] + fraction * (along[i] - along[i - 1])
                    if distance < 1 then
                        break
                    end
                end
            end
        end
        return lengths
    end
    route.jumpAt = lengthsAlong(route.jumps, route.jumpX, route.jumpY)
    route.isLanding = landingsOfLine(route)
    route.tallAt = lengthsAlong(route.talls, route.tallX, route.tallY)
    route.liftAt = lengthsAlong(route.lifts, route.liftX, route.liftY)

    local x, y, map = Navigator.held_position()
    if x then
        x, y = Navigator.point_for_line(map, x, y)
        advanceOnLine(route, x, y, 2 * distance(x, y, route.x[1], route.y[1]) + MAX_STEP_ALONG_LINE)
    end
    local plannedGoal = Navigator.goal.hop or Navigator.goal
    local from, teleport = Navigator.plan_from, plannedGoal.teleport
    if from and from.held and teleport and not teleport.fromX and not teleport.readiedAt then
        teleport.fromX, teleport.fromY = from.x, from.y
    end
    route.goalPlace = plannedGoal.place
    Navigator.line = route
    Navigator.rest = legsAfterLine()
    perf.first = perf.first or perf.set and (debugprofilestop() - perf.set) / 1000
    notifyLines()
end

local function legsWorkIsShown()
    for _, group in ipairs(Navigator.rest or {}) do
        if group == legsWork.group then
            return true
        end
    end
    return false
end

local function legsFrame()
    local ok, result, done = true, nil, true
    if legsWorkIsShown() then
        ok, result, done = Budget.run(legsWork.job, "waited")
    else
        legsWork.group.todo = legsWork.todo
    end
    if not ok then
        local group = legsWork.group
        group.tries = (group.tries or 0) + 1
        if group.tries < MAX_LEGS_WORK_TRIES then
            group.todo = legsWork.todo
        end
        recordFault(tostring(result))
        notifyLines()
    end
    if not ok or done then
        legsWork = nil
    end
    if not ok and not Navigator.told_more then
        Navigator.told_more = true
        say("cannot show the way after a ride: " .. tostring(result))
    end
end

local function canSearchAtStand()
    return position() and not (UnitOnTaxi and UnitOnTaxi("player")) and not (InCombatLockdown and InCombatLockdown())
end

local function collectFrame()
    if not routeIsIncomplete() then
        Route.unhold()
    end
    Budget.collect()
end

local function landingFrame()
    local work = landingWork
    local ok, result, done = Budget.run(work.job, "background")
    if not ok then
        recordFault(tostring(result))
        Route.cleared(work.routes)
        work.job = nil
    elseif done then
        work.job, work.result = nil, result
        showLanding(work)
    end
end

function Navigator.find_path(map, startX, startY, goalX, goalY, done)
    if Navigator.tell_if_off(true) then
        return false, "Bearings is off"
    end
    if not (BearingsData and BearingsData[map]) then
        return false, "no map data"
    end
    if #pathQueries + (pathQuery and 1 or 0) >= MAX_QUEUED_PATH_QUERIES then
        return false, "queue full"
    end
    local query = {map = map, startX = startX, startY = startY, goalX = goalX, goalY = goalY, done = done}
    local playerX, playerY, playerMap = position()
    if playerMap == map and distance(startX, startY, playerX, playerY) <= PLAYER_GROUND_RANGE then
        local trail = routesOf(map).trail
        query.trail = {n = trail.n, x = {}, y = {}}
        for k = 1, trail.n do
            query.trail.x[k], query.trail.y[k] = trail.x[k], trail.y[k]
        end
        query.placeBefore = lastPlaceMap == map and lastPlace or nil
        query.swims = IsSwimming and IsSwimming() and true or false
        local ok, limits = pcall(addon.Ribbon.measure, map, playerX, playerY, clock)
        query.limits = ok and limits or nil
        query.playerX, query.playerY = playerX, playerY
    end
    pathQueries[#pathQueries + 1] = query
    return true
end

local function goalIsNear(place, query)
    return distance(place.x, place.y, query.goalX, query.goalY) <= GOAL_GROUND_RANGE
end

local function pathQueryJob(query)
    return coroutine.create(function(budget)
        local mapRoutes = createRoutes(query.map, nil, true)
        local atPlayer = query.trail ~= nil
        if atPlayer then
            mapRoutes.trail = query.trail
        end
        local allows = query.limits and floorTest(query.map, mapRoutes, query.playerX, query.playerY, query.limits)
        local startPlace, goalPlace, route, _
        startPlace, budget = Route.place(mapRoutes, query.startX, query.startY, query.placeBefore,
                atPlayer and PLAYER_GROUND_RANGE or GOAL_GROUND_RANGE, budget, nil, query.swims, nil, nil, true, allows)
        if not startPlace then
            return {found = false, why = "the start is not on ground that the map has"}
        end
        goalPlace, budget = Route.place(mapRoutes, query.goalX, query.goalY, nil, GOAL_GROUND_RANGE, budget, startPlace)
        if not goalPlace then
            return {found = false, why = "the goal is not on ground that the map has"}
        end
        if not goalIsNear(goalPlace, query) then
            return {found = false, why = "the start has no way to ground at the goal"}
        end
        route, budget = Route.plan(mapRoutes, startPlace, goalPlace, budget, true)
        route, goalPlace, _, budget = planOtherFloors(mapRoutes, startPlace, goalPlace, route, budget, nil, true)
        route, goalPlace, budget = planOtherGrounds(mapRoutes, startPlace, goalPlace, route, query.goalX, query.goalY, nil, budget)
        if route.found and not goalIsNear(goalPlace, query) then
            return {found = false, why = "the start has no way to ground at the goal"}
        end
        return route
    end)
end

local function pathQueryFrame()
    if not pathQuery then
        pathQuery = table.remove(pathQueries, 1)
    end
    local query = pathQuery
    query.job = query.job or pathQueryJob(query)
    local ok, result, done = Budget.run(query.job, "background")
    if not ok then
        recordFault(tostring(result))
        result, done = {found = false, why = "the search stopped with an error"}, true
    end
    if done then
        pathQuery = nil
        query.done(result)
    end
end

local legsTurn = false
function Navigator.watch_next(map)
    local goal, line = Navigator.goal, Navigator.line
    if nextSearch and (nextSearch.map ~= map or not goal and clock - nextSearch.goalAt > PREVIOUS_GOAL_SECONDS) then
        nextSearch = nil
    end
    if not goal then
        return
    end
    local nextPlace = goal.nextPlace
    local nextX, nextY = nextPlace and nextPlace.x * YD, nextPlace and nextPlace.y * YD
    if nextSearch and nextSearch.fromX == goal.x and nextSearch.fromY == goal.y and nextSearch.x == nextX and nextSearch.y == nextY then
        nextSearch.goalAt = clock
        return
    end
    nextSearch = nil
    if not nextPlace or goal.map ~= map or goal.hop or goal.via or not goal.place or not line or line.map ~= map
            or line.along[line.n] - line.nearest.here > NEXT_SEARCH_LINE_LENGTH then
        return
    end
    local mapRoutes, fromPlace = createRoutes(map), goal.place
    local search = {map = map, x = nextX, y = nextY, fromX = goal.x, fromY = goal.y, goalAt = clock}
    search.job = coroutine.create(function(budget)
        local toPlace
        toPlace, budget = Route.place(mapRoutes, search.x, search.y, nil, GOAL_GROUND_RANGE, budget, fromPlace, nil, nil, nil, nil,
                nil, goal.atThing)
        if toPlace then
            Route.plan(mapRoutes, fromPlace, toPlace, budget, true)
            search.result = Route.goal_search(mapRoutes)
        end
    end)
    nextSearch = search
end

local function exactPartEndsSoon(line)
    local speed = Budget.speed() or 0
    return line and line.ahead and speed > 0 and not line.stale and not line.away
            and line.along[line.near] - line.nearest.here < URGENT_SECONDS * speed * YD
end

local function workFrame()
    if not planJob then
        if nearestSearch then
            local search = nearestSearch
            local ok, result, done = Budget.run(search.job, "waited")
            if not ok then
                nearestSearch = nil
                recordFault(tostring(result))
            elseif done then
                nearestSearch = nil

                if result.nearer and Navigator.goal == search.goal then
                    local setAt, longestFrame, searchRoutes = perf.set, perf.long, routesOf(search.map)
                    local placeLengths = searchRoutes and Route.place_lengths(searchRoutes)
                    search.go(result.place)
                    if searchRoutes then
                        Route.place_lengths(searchRoutes, placeLengths)
                    end
                    perf.set, perf.long = setAt, longestFrame
                elseif result.again and search.retry and Navigator.goal == search.goal then
                    Navigator.when_placed(function()
                        if Navigator.goal == search.goal then
                            search.retry()
                        end
                    end)
                end
            end
            if not nearestSearch then
                lookNextFrame = true
            end
        elseif legsWork and not (legsWork.group.afterGoal and landingWork and landingWork.job and legsWorkIsShown()) then
            legsFrame()
        elseif landingWork and landingWork.job then
            landingFrame()
        elseif nextSearch and nextSearch.job and not routeIsIncomplete() and canSearchAtStand() then
            local ok, result, done = Budget.run(nextSearch.job, "idle")
            if not ok and not perf.fault then
                recordFault(tostring(result))
            end
            if not ok or done then
                nextSearch.job = nil
            end
        elseif idleRead and (not Navigator.goal or Navigator.route_state() == "arrived") then
            local ok, _, done = Budget.run(idleRead.job, "idle")
            if not ok or done then
                idleReadDone, idleRead = idleRead, nil
            end
        elseif stand and stand.job and (not Navigator.goal or Navigator.route_state() == "arrived") and canSearchAtStand() then
            local ok, result, done = Budget.run(stand.job, "idle")
            if not ok and not perf.fault then
                recordFault(tostring(result))
            end
            if not ok or done then
                stand.job, stand.done = nil, true
            end
        elseif (pathQuery or pathQueries[1]) and not routeIsIncomplete() and not (InCombatLockdown and InCombatLockdown()) then
            collectFrame()
            Budget.begin_job()
            pathQueryFrame()
        elseif not (InCombatLockdown and InCombatLockdown()) then
            collectFrame()
        end
        return
    end

    local playerWaits = not hasGoodLine()
    local line = Navigator.line
    local isUrgent = exactPartEndsSoon(line)
    if legsWork and not playerWaits and not isUrgent then
        legsTurn = not legsTurn
        if legsTurn then
            legsFrame()
            return
        end
    end
    local walksAhead = line and line.ahead and (Budget.speed() or 1) > 0
    local ok, result, done = Budget.run(planJob, isUrgent and "urgent"
            or (playerWaits or walksAhead or line and line.away) and "waited" or "background")
    if not ok then
        planJob = nil
        local x, y, held = Navigator.failed_at()
        planErrors = planErrors + 1
        failedPlan = {x = x or 0, y = y or 0, far = RETRY_MOVE_DISTANCE, held = held,
                      again = clock + ERROR_RETRY_SECONDS[math.min(planErrors, #ERROR_RETRY_SECONDS)]}
        local mapGoal = Navigator.goal and (Navigator.goal.hop or Navigator.goal)
        if mapGoal and not mapGoal.via then
            mapGoal.chose = nil
        end
        setNoWay("Stopped with an error")
        recordFault(tostring(result))
        if planErrors == 1 then
            say("stopped with an error: " .. tostring(result))
        end
    elseif done then
        planJob = nil
        finishPlan(result)
    end
end

local function rideStop(map, mapGoal)
    local to = mapGoal.ride and mapGoal.ride.to
    local via = mapGoal.via
    local rideLegs
    if via and via.boat and via.boat ~= 1 and via.boat ~= 2 then
        to, rideLegs = via.to, {}
        addRideLegs(rideLegs, map, via.from.node, via.to.node, via.place.x, via.place.y, via.to.x, via.to.y)
    end
    local place = to and to.place
    return place and {map = to.map, node = to.node, x = place.x, y = place.y, place = place, rideLegs = rideLegs} or nil
end

local function keepLanding(map, mapGoal, onFlight)
    local finalGoal, work = Navigator.goal, landingWork
    if not mapGoal then
        if work and work.map ~= map then
            landingWork = nil
        end
        return
    end
    local landing, takeoff, flightNodes
    if onFlight then
        landing, takeoff, flightNodes = addon.Transit.landing(map)
    else
        landing = Navigator.ride_stop and Navigator.ride_stop.map == map and Navigator.ride_stop or nil
    end
    if work and (work.mapGoal ~= mapGoal or work.goal ~= finalGoal or not work.failed and (not landing or work.node ~= landing.node)) then
        dropLanding()
    end
    if landing and not landingWork then
        local rideLegs = onFlight and (takeoff and flightLegs(map, takeoff, flightNodes) or {}) or landing.rideLegs
        startLanding(map, mapGoal, landing, not onFlight or nil, rideLegs)
    end
end

local function watchLanding(map, mapGoal, onFlight)
    local ok, fault = pcall(keepLanding, map, mapGoal, onFlight)
    if not ok then
        recordFault(tostring(fault))
        landingWork = {map = map, goal = Navigator.goal, mapGoal = mapGoal, failed = true}
    end
end

function Navigator.plan_from_held_place()
    local x, y, map, held = Navigator.held_position()
    local falling = IsFalling and IsFalling()
    if not (held and Navigator.goal) or planJob or nearestSearch or hasGoodLine() or (isReadable(falling) and falling and Navigator.line) then
        return
    end
    local mapGoal = goalOnMap(map)
    if not mapGoal or mapGoal.riding or mapGoal.flew
            or failedPlan and distance(x, y, failedPlan.x, failedPlan.y) <= failedPlan.far
            and not (failedPlan.again and clock >= failedPlan.again) then
        return
    end
    startPlan(true)
end

local function lookAtPlayer()
    if Navigator.line then
        Navigator.line.ahead = nil
    end
    local x, y, map = position()
    if not x then
        Navigator.lose_position()
        if Navigator.goal then
            Navigator.goal.atGoal = nil
        end
        return true
    end
    if nearestSearch and map ~= nearestSearch.map then
        nearestSearch = nil
    end
    local keptRide = type(BearingsSaved) == "table" and BearingsSaved.ride
    if type(keptRide) == "table" and keptRide.map ~= map then
        saveRide()
    end
    local onFlight = UnitOnTaxi and UnitOnTaxi("player") and true or false
    local landedPlace = addon.Transit and x and addon.Transit.flying(map, x, y, onFlight, clock)
    if addon.Transit then
        addon.Transit.recall(map, x, y)
    end

    local speed = x and lastLookX and lastLookMap == map and clock > lastLookAt
            and distance(x, y, lastLookX, lastLookY) / (clock - lastLookAt)
    local mapChanged = x and lastLookMap and lastLookMap ~= map
    if mapChanged then
        watchLanding(map)
        routesByMap[lastLookMap] = nil
        Route.forget(sharedMeshesByMap[lastLookMap])
        sharedMeshesByMap[lastLookMap] = nil
        if idleRead and idleRead.map ~= map then
            idleRead = nil
        end
        if idleReadDone and idleReadDone.map ~= map then
            idleReadDone = nil
        end
    end
    if x then
        if planJob then
            local trail = Navigator.plan_from.trail
            trail[#trail + 1], trail[#trail + 2] = Navigator.point_for_line(map, x, y)
        end
        lastLookMap, lastLookX, lastLookY, lastLookAt = map, x, y, clock
    end

    local routesOnGround = x and not onFlight and routesOf(map)
    if routesOnGround then
        Route.seen(routesOnGround, x, y)
    end
    if landedPlace and routesOnGround and not (UnitIsGhost and UnitIsGhost("player")) then
        landedPlace.landed = true
        lastPlace, lastPlaceMap, offFloorCount = landedPlace, map, nil
    end
    Navigator.look_at_motion(x, y)
    local teleported = Navigator.has_teleported(map, speed)
    speed = Navigator.speed_of_look(not teleported and speed or nil)
    if Navigator.became_ghost() or onFlight or not routesOf(map) or teleported then
        if Navigator.ride then
            saveRide()
        end
        Navigator.forget_ride()
    end
    local finalGoal = Navigator.goal
    if not finalGoal then
        if Navigator.ride and not (x and Navigator.ride_ends(Navigator.ride, map, x, y, speed)) then
            return
        end
        if lastPlace then
            local followed = routesOnGround and lastPlaceMap == map and not Navigator.stands_on_deck()
                    and Route.follow(routesOnGround, x, y, lastPlace) or nil
            offFloorCount = not followed and (offFloorCount or 0) + 1 or nil
            Navigator.look_at_deck(map, x, y, speed)
            if followed or not (Navigator.deck or lastPlace.landed and routesOnGround and lastPlaceMap == map
                    and distance(x, y, lastPlace.x, lastPlace.y) <= LANDED_PLACE_RANGE) then
                lastPlace = followed
            end
        end
        return
    end
    local arrivedOnRide = false
    if mapChanged then
        Navigator.line, planJob, failedPlan, nextPlanFull, lastPlace = nil, nil, nil, nil, nil
        saveRide()

        local mapGoal, groups = finalGoal.hop or finalGoal, Navigator.rest
        arrivedOnRide = mapGoal.riding and true or false
        local cast = mapGoal.teleport and mapGoal.teleport.castUntil and mapGoal.teleport
        local keptGroups
        if groups and (groups.carried or mapGoal.there or mapGoal.riding or cast) then
            local carried, reached = not routesOf(map), false
            for _, group in ipairs(groups) do
                reached = reached or carried or group.map == map
                if reached then
                    keptGroups = keptGroups or {carried = carried}
                    keptGroups[#keptGroups + 1] = group
                end
            end
        end
        Navigator.rest = keptGroups
        searchBegan, noWayText = nil, nil
        finalGoal.hop, finalGoal.via, finalGoal.chose, finalGoal.there, finalGoal.place, finalGoal.flew, finalGoal.riding = nil, nil, nil,
                nil, nil, nil, nil
        finalGoal.teleport = nil
        if cast and cast.floor and cast.map == map and x and distance(x, y, cast.x, cast.y) <= LEFT_FLIGHT_MASTER_DISTANCE then
            lastPlace, lastPlaceMap = addon.Transit.landed_at(cast.floor), map
        end
        notifyLines()
    end
    local mapGoal = goalOnMap(map)
    if arrivedOnRide and mapGoal then
        mapGoal.riding, mapGoal.slow, mapGoal.quick = true, 0, nil
    end
    if not mapGoal then
        if Navigator.line then
            Navigator.line = nil
            notifyLines()
        end
        if x then
            if Navigator.rest and routesOf(map) then
                Navigator.rest = nil
                notifyLines()
            end
            setNoWay(routesOf(map) and "No transport to the goal" or "The goal is on a different map")
        end
        return
    end
    if onFlight then
        if not mapGoal.flew then
            local plannedNode = Navigator.rest and mapGoal.via and not mapGoal.via.boat and mapGoal.via.to.node
            mapGoal.flew, mapGoal.via, mapGoal.chose, mapGoal.there, mapGoal.teleport = true, nil, nil, nil, nil
            if not mapGoal.hop then
                mapGoal.place = nil
            end
            Navigator.line, planJob, failedPlan, nextPlanFull, lastPlace = nil, nil, nil, nil, nil
            searchBegan, noWayText = nil, nil
            local shown, flightGroup = pcall(flightEndGroup, map, mapGoal, plannedNode)
            if not shown then
                recordFault(tostring(flightGroup))
            elseif flightGroup then
                Navigator.rest = legsAfterLine(flightGroup)
            elseif not Navigator.rest and mapGoal.hop then
                Navigator.rest = legsAfterLine()
            end
            notifyLines()
        end
        watchLanding(map, mapGoal, true)
        return
    end
    mapGoal.flew = nil

    if mapGoal.riding then
        if not Navigator.ride_ends(mapGoal, map, x, y, speed) then
            if not Navigator.rest then
                Navigator.rest = mapGoal.hop and legsAfterLine() or Navigator.legs_from_ride(map, mapGoal)
                if Navigator.rest then
                    notifyLines()
                end
            end
            if not Navigator.ride_stop and type(keptRide) == "table" and keptRide.map == map and mapGoal.ride
                    and mapGoal.ride.to.node == keptRide.to then
                Navigator.ride_stop = rideStop(map, mapGoal)
            end
            watchLanding(map, mapGoal, false)
            return
        end
        saveRide()
        mapGoal.via, mapGoal.chose, mapGoal.there = nil, nil, nil
        if not mapGoal.hop then
            mapGoal.place = nil
        end
        nextPlanFull = true
    else
        mapGoal.quick = Navigator.looks_on_ride(mapGoal.quick, map, x, y, speed)
        if mapGoal.quick >= RIDE_START_LOOKS then
            Navigator.ride_stop = rideStop(map, mapGoal) or Navigator.deck and Navigator.deck.rideStop or Navigator.ride_stop
            mapGoal.quick, mapGoal.teleport = nil, nil
            saveRide(map, mapGoal.hop and not mapGoal.via and mapGoal.ride)
            Navigator.ride_begins(mapGoal, map, x, y)
            Navigator.line, planJob, failedPlan, lastPlace = nil, nil, nil, nil
            searchBegan, noWayText = nil, nil
            notifyLines()
            return
        end
    end

    local teleport = mapGoal.teleport
    if teleport and not teleport.fromX and (not teleport.readiedAt or (speed and speed < STILL_MAX_SPEED)
            or clock >= teleport.readiedAt + addon.Transit.TELEPORT_NOTICE_SECONDS) then
        teleport.fromX, teleport.fromY = x, y
    end
    if teleport and (teleport.fromX and distance(x, y, teleport.fromX, teleport.fromY) > LEFT_FLIGHT_MASTER_DISTANCE
            or teleport.castUntil and clock >= teleport.castUntil) then
        mapGoal.teleport, mapGoal.there = nil, nil
        Navigator.line, planJob, nextPlanFull = nil, nil, true
        if teleport.castUntil then
            mapGoal.chose, mapGoal.place, lastPlace = nil, nil, nil
            if teleport.floor and teleport.map == map and distance(x, y, teleport.x, teleport.y) <= LEFT_FLIGHT_MASTER_DISTANCE then
                lastPlace, lastPlaceMap = addon.Transit.landed_at(teleport.floor), map
            end
        else
            mapGoal.noTeleport, mapGoal.chose = true, nil
        end
        notifyLines()
    end

    local via = mapGoal.via
    if via and mapGoal.there and distance(x, y, via.place.x, via.place.y) > LEFT_FLIGHT_MASTER_DISTANCE then
        if not via.boat then
            mapGoal.via, mapGoal.there, mapGoal.chose = nil, nil, "declined"
            Navigator.line, planJob, nextPlanFull = nil, nil, true
            notifyLines()
        elseif distance(x, y, via.to.x, via.to.y) < distance(x, y, via.place.x, via.place.y) then
            mapGoal.via, mapGoal.chose, mapGoal.there = nil, nil, nil
            if not mapGoal.hop then
                mapGoal.place = nil
            end
            Navigator.line, planJob, nextPlanFull = nil, nil, true
            notifyLines()
        end
    end

    if lastPlace and lastPlaceMap == map then
        local mapRoutes = routesOf(map)
        local followed = offFloorCount and Navigator.line and not Navigator.deck
                and Route.land(mapRoutes, x, y, lastPlace, Navigator.line, offFloorCount)
                or not Navigator.stands_on_deck() and Route.follow(mapRoutes, x, y, lastPlace)
        if followed then
            lastPlace, offFloorCount = followed, nil
        else
            offFloorCount = (offFloorCount or 0) + 1
        end
    end
    Navigator.look_at_deck(map, x, y, speed)
    if Navigator.deck and Navigator.deck.boards then
        Navigator.deck.rideStop, Navigator.deck.ride, Navigator.deck.boards = rideStop(map, mapGoal), not mapGoal.via and mapGoal.ride or nil, nil
    end
    local line = Navigator.line
    if floorHold and (floorHold.map ~= map or distance(x, y, floorHold.x, floorHold.y) > FLOOR_HOLD_DISTANCE) then
        floorHold = nil
    end
    if not (line and not line.stale and lastPlace and lastPlaceMap == map and not offFloorCount and not floorHold) then
        floorDoubts = 0
    elseif clock - floorCheckAt >= FLOOR_CHECK_SECONDS then
        floorCheckAt = clock
        local mapRoutes = routesOf(map)
        local allows = Route.height(mapRoutes, lastPlace.key, lastPlace.triangle) and floorTest(map, mapRoutes, x, y)
        if allows and not allows(lastPlace.key, lastPlace.triangle) then
            floorDoubts = floorDoubts + 1
            if floorDoubts >= 2 and clock - floorReplanAt >= FLOOR_REPLAN_SECONDS then
                floorDoubts, floorReplanAt, floorHold = 0, clock, {map = map, x = x, y = y}
                local teleport = mapGoal.teleport
                local casts = teleport and (teleport.castUntil or UnitCastingInfo and select(11, UnitCastingInfo("player")) ~= nil)
                local stop = mapGoal.via and mapGoal.via.place or mapGoal
                local waits = not teleport and mapGoal.there and distance(x, y, stop.x, stop.y) <= LEFT_FLIGHT_MASTER_DISTANCE
                if mapGoal.chose ~= "declined" and not waits and not casts then
                    line.droppedTeleport = teleport
                    mapGoal.via, mapGoal.chose, mapGoal.there, mapGoal.teleport = nil, nil, nil, nil
                end
                line.stale, planJob, failedPlan, nextPlanFull = true, nil, nil, true
            end
        else
            floorDoubts = 0
        end
    end
    local needPlan, offLine, adjustTo, fullAfterWait
    if line then
        local lineX, lineY = Navigator.point_for_line(map, x, y)
        local distanceFromLine = advanceOnLine(line, lineX, lineY, MAX_STEP_ALONG_LINE)
        offLine = distanceFromLine > REPLAN_DISTANCE_FROM_LINE
        if not offLine and distanceFromLine > ON_LINE_DISTANCE then
            local playerPlace = lastPlaceMap == map and lastPlace
            if not playerPlace then
                offLine = true
            elseif offFloorCount then
                offLine = not Route.keeps_place(playerPlace, x, y, offFloorCount)
            else
                offLine = not Route.straight(routesOf(map), playerPlace, line.nearest, IsSwimming and IsSwimming())
            end
        end
        offLine = offLine and not mapGoal.teleport and not Navigator.deck
        line.away, line.ahead = offLine, nil

        local nearEnd = not line.stale and distanceFromLine <= ARRIVED_DISTANCE
                and line.along[line.n] - line.nearest.here <= ARRIVED_DISTANCE
        local goalPlace = mapGoal.place
        local playerPlace = lastPlaceMap == map and lastPlace and (not offFloorCount or Route.keeps_place(lastPlace, x, y, offFloorCount))
                and lastPlace
        local linePlace = line.goalPlace
        local lineFitsGoal = goalPlace and linePlace and linePlace.key == goalPlace.key and linePlace.triangle == goalPlace.triangle
        local missedFloors = mapGoal.missedFloors
        if missedFloors and distance(x, y, missedFloors.x, missedFloors.y) > ARRIVED_DISTANCE then
            mapGoal.missedFloors = nil
        end
        if nearEnd and not (mapGoal.via or mapGoal.hop or mapGoal.teleport) and not (lineFitsGoal and playerPlace
                and Route.on_floor(routesOf(map), playerPlace, goalPlace)) then
            nearEnd = false
            local heldPlace = playerPlace or {}
            local placeOfGoal = goalPlace or {}
            local missed = string.format("%s:%s:%s:%s", tostring(placeOfGoal.key), tostring(placeOfGoal.triangle),
                    tostring(heldPlace.key), tostring(heldPlace.triangle))
            mapGoal.missedFloors = mapGoal.missedFloors or {x = x, y = y}
            if not mapGoal.missedFloors[missed] and not planJob and clock - floorReplanAt >= FLOOR_REPLAN_SECONDS then
                mapGoal.missedFloors[missed] = true
                floorReplanAt, nextPlanFull, failedPlan = clock, true, nil
            end
        end
        if nearEnd then
            if mapGoal.via or mapGoal.hop or mapGoal.teleport then
                mapGoal.there = true
                Navigator.reach_stop(map)
                return
            end
            if finalGoal.hold then
                line.at, line.here, line.px, line.py = line.nearest.at, line.nearest.here, line.nearest.px, line.nearest.py
                if not finalGoal.arrived then
                    finalGoal.arrived = true
                    say("you are at the goal.")
                    if addon.Attend then
                        addon.Attend.clear_pin_at(finalGoal)
                    end
                    finalGoal.pinned = nil
                    Navigator.drop_road_routes()
                    Navigator.tell("arrived", finalGoal)
                end
                finalGoal.atGoal = line
                return
            end
            if not finalGoal.from then
                say("you are at the goal.")
            end
            Navigator.done = finalGoal
            if addon.Attend then
                addon.Attend.clear_pin_at(finalGoal)
            end

            local onwardGroup = finalGoal.onward
            Navigator.clear("arrived")
            finalGoal.reached = true
            if onwardGroup then
                Navigator.rest = {onwardGroup}
                notifyLines()
            end
            return
        end
        finalGoal.atGoal = nil
        local lengthLeft = distanceFromLine + line.along[line.n] - line.nearest.here
        line.leastLeft = math.min(line.leastLeft or lengthLeft, lengthLeft)
        if offLine and mapGoal.chose and lengthLeft > line.leastLeft + RETRY_MOVE_DISTANCE then
            mapGoal.via, mapGoal.chose, mapGoal.there = nil, nil, nil
            line.stale, line.leastLeft, planJob, failedPlan = true, lengthLeft, nil, nil
        end
        local legsFirst = not line.stale and routeIsIncomplete(true)
        line.ahead = line.near < line.n and line.along[line.near] - line.nearest.here < REPLAN_MESH_LENGTH_AHEAD
        needPlan = line.stale or line.ahead or (nextPlanFull and not legsFirst)
        if not offLine then
            if line.missAt and clock - line.missAt >= ADJUST_WAIT_SECONDS then
                line.missAt = nil
            end
        elseif not needPlan then
            needPlan = true
            if not nextPlanFull and not line.onRoads then
                adjustTo = mapGoal.via and mapGoal.via.place
                        or (mapGoal.chose or (UnitIsGhost and UnitIsGhost("player"))) and mapGoal.place or nil
            end
            if adjustTo and line.missAt then
                if clock - line.missAt >= ADJUST_WAIT_SECONDS then
                    adjustTo, fullAfterWait = nil, true
                else
                    needPlan = distance(x, y, line.missX, line.missY) >= ADJUST_RETRY_MOVE_DISTANCE
                end
            end
        end
    else
        needPlan = true
    end

    local falling = IsFalling and IsFalling()

    if needPlan and not planJob and not (falling and line) and not nearestSearch
            and not (failedPlan and (failedPlan.held and failedPlan.again
                    or not failedPlan.held and distance(x, y, failedPlan.x, failedPlan.y) <= failedPlan.far)
            and not (failedPlan.again and clock >= failedPlan.again)) then
        startPlan(not hasGoodLine(), adjustTo, fullAfterWait, not line and "no line" or line.stale and "stale" or line.ahead and "ahead"
                or nextPlanFull and "full" or adjustTo and "adjust" or "away")
        if adjustTo then
            line.missX, line.missY = x, y
        end
    end
end

SLASH_BEARINGSROUTE1 = "/bearings"
SlashCmdList.BEARINGSROUTE = function(message)
    local word, argument = (message or ""):match("^(%S*)%s*(.-)%s*$")
    local u, v = tonumber(word), tonumber(argument)
    if word == "clear" then
        if Navigator.tell_if_off() then
            return
        end
        Navigator.when_placed(nil)
        Navigator.done = Navigator.goal or Navigator.done
        if Navigator.done then
            Navigator.done.reached = nil
        end
        Navigator.clear()
        say("has no goal now.")
    elseif word == "options" or word == "" then
        addon.Prefs.open()
        if word == "" then
            say("Type /bearings help for the route and the commands.")
        end
    elseif word == "setup" then
        addon.Launch.open()
    elseif word == "steps" then
        local enabled = not addon.Prefs.get("steps")
        addon.Prefs.set("steps", enabled)
        say(enabled and "shows the next guide steps." or "hides the next guide steps.")
    elseif word == "pin" then
        local waypoint = C_Map.GetUserWaypoint and C_Map.GetUserWaypoint()
        if waypoint and waypoint.uiMapID and waypoint.position then
            Navigator.set_on_map(waypoint.uiMapID, waypoint.position.x, waypoint.position.y)
        else
            say("found no pin on the map.")
        end
    elseif word == "services" or word == "wayfinder" then
        local enabled = not addon.Prefs.get("panel")
        addon.Prefs.set("panel", enabled)
        say(enabled and "shows the Wayfinder." or "hides the Wayfinder.")
    elseif addon.Amenities and addon.Amenities.has(word) then
        addon.Amenities.go(word)
    elseif word == "save" then
        addon.Spots.save(argument)
    elseif word == "spots" then
        addon.Menu.open_page("Spots")
    elseif word == "go" then
        local spot = addon.Spots.find(argument)
        if spot then
            addon.Spots.go(spot)
        else
            say("has no saved spot called \"" .. argument .. "\". Type /bearings spots to see them.")
        end
    elseif word == "way" then
        addon.Waypoint.command(argument)
    elseif word == "report" then
        local lines = Navigator.report()
        if not (addon.Strokes and pcall(addon.Strokes.copy, "Bearings report: Ctrl+C copies the text, Escape closes",
                table.concat(lines, "\n"))) then
            for _, text in ipairs(lines) do
                say(text)
            end
        end
    elseif u and v then
        local uiMap = C_Map.GetBestMapForUnit("player")
        if uiMap then
            Navigator.set_on_map(uiMap, u / 100, v / 100)
        else
            say("cannot find the map of this zone.")
        end
    else
        local isOff, line = Navigator.tell_if_off(), Navigator.line
        if line then
            say(string.format("shows a way of %d yd.", (line.along[line.n] - line.here) / YD))
        elseif Navigator.goal then
            say(planJob and "is looking for the way." or "has a goal and no way to it" .. (noWayText and ": " .. noWayText or "") .. ".")
        elseif not isOff then
            say("has no goal.")
        end
        if Navigator.goal and Navigator.goal.from then
            say("The goal is from " .. Navigator.goal.from .. ".")
        end
        say("Commands: /bearings (the options), /bearings <x> <y>, /bearings pin, /bearings clear, /bearings help."
                .. " Or click a map with the click keys of the options.")
        say("/bearings wayfinder: the panel for the nearest service or trainer. /bearings inn goes to the nearest inn.")
        say("/bearings mailbox: the nearest mailbox.")
        if addon.Amenities and addon.Amenities.has("reagent") then
            say("/bearings reagent: the nearest reagent vendor for your class.")
        end
        say("/bearings trainer: a trainer of your class. /bearings <profession>: a trainer of that profession.")
        say("/bearings setup: the guided setup.")
        say("/bearings report: a text to copy for a bug report.")
        say("/bearings way [zone] <x> <y> [title]: a goal on a map, also as /way when no other addon has that command.")
    end
end

function Navigator.up(visit)
    local uiMap = C_Map.GetBestMapForUnit("player")
    for _ = 1, 8 do
        if not uiMap or uiMap <= 0 then
            return nil
        end
        local a, b, c = visit(uiMap)
        if a then
            return a, b, c
        end
        local info = C_Map.GetMapInfo(uiMap)
        uiMap = info and info.parentMapID
    end
end

function Navigator.map_point(map, x, y, usable)
    return Navigator.up(function(uiMap)
        local u, v = addon.Strokes.on_map(uiMap, map, x, y)
        if u and u >= 0 and u <= 1 and v >= 0 and v <= 1 and (not usable or usable(uiMap)) then
            return uiMap, u, v
        end
    end)
end

local cursorOnWorldMap, setAtEntranceIcon, setAtWorldMapCursor, updateClickKeys
do
    local function setMapPin(map, x, y, clickedMap, clickedU, clickedV)
        if not (C_Map.SetUserWaypoint and C_Map.CanSetUserWaypointOnMap and UiMapPoint) then
            return
        end
        local uiMap, u, v = clickedMap, clickedU, clickedV
        if not (uiMap and C_Map.CanSetUserWaypointOnMap(uiMap)) then
            uiMap, u, v = Navigator.map_point(map, x, y, C_Map.CanSetUserWaypointOnMap)
        end
        if uiMap and pcall(C_Map.SetUserWaypoint, UiMapPoint.CreateFromCoordinates(uiMap, u, v))
                and C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
            pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
        end
        if addon.Attend then
            addon.Attend.pin_of_addon()
        end
    end

    function cursorOnWorldMap()
        return WorldMapFrame and WorldMapFrame:IsShown() and WorldMapFrame.ScrollContainer
                and WorldMapFrame.ScrollContainer:IsMouseOver()
    end

    local ICON_TO_ENTRANCE_DISTANCE = 750 * YD

    local function setAtEntrance(map, x, y, isRaid, uiMap, u, v)
        local door = Navigator.entrance_near(map, x * YD, y * YD, ICON_TO_ENTRANCE_DISTANCE, isRaid)
        if door then
            x, y = door.x / YD, door.y / YD
            if uiMap then
                u, v = addon.Strokes.on_map(uiMap, map, x, y)
                uiMap = u and u >= 0 and u <= 1 and v >= 0 and v <= 1 and uiMap or nil
            end
        end
        if not Navigator.set(map, x, y, nil, nil, {entrance = door ~= nil}) then
            return false
        end
        if addon.Attend then
            addon.Attend.replace_open_map_waypoint()
        end
        if not (InCombatLockdown and InCombatLockdown()) then
            pcall(setMapPin, map, x, y, uiMap, u, v)
        elseif addon.Attend then
            addon.Attend.pin_of_addon()
        end
        return true
    end

    function setAtEntranceIcon(isMouseClick)
        local entrance, isCovered
        if addon.Emblems then
            entrance, isCovered = addon.Emblems.entrance_under_cursor()
        end
        if not entrance or isMouseClick and not isCovered and IsControlKeyDown() then
            return false
        end
        local map, point = C_Map.GetWorldPosFromMapPos(entrance.uiMap, CreateVector2D(entrance.u, entrance.v))
        if not map or not point then
            return false
        end
        local x, y = point:GetXY()
        return setAtEntrance(map, x, y, entrance.isRaid, entrance.uiMap, entrance.u, entrance.v)
    end

    function setAtWorldMapCursor(withPin)
        local stitched, uiMap, u, v
        if addon.Strokes then
            stitched, uiMap, u, v = pcall(addon.Strokes.stitched_place)
        end
        if not (stitched and uiMap and u and v) then
            uiMap = WorldMapFrame:GetMapID()
            u, v = WorldMapFrame:GetNormalizedCursorPosition()
        end
        if not (u and v and uiMap) then
            return false
        end
        if not Navigator.set_on_map(uiMap, u, v) then
            return false
        end
        local map, point = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(u, v))
        if withPin and map and point then
            local x, y = point:GetXY()
            pcall(setMapPin, map, x, y, uiMap, u, v)
        end
        return true
    end

    local function setAtMinimapCursor()
        local icon = addon.Emblems and addon.Emblems.on_minimap()
        local map, x, y
        if icon then
            map, x, y = addon.Strokes.under_mouse(icon.x, icon.y)
            if map then
                return setAtEntrance(map, x, y, icon.isRaid)
            end
        end
        if addon.Strokes then
            map, x, y = addon.Strokes.under_mouse()
        end
        if not map then
            return false
        end
        if not Navigator.set(map, x, y) then
            return false
        end
        pcall(setMapPin, map, x, y)
        return true
    end

    function Navigator.set_at_cursor()
        if cursorOnWorldMap() then
            return setAtEntranceIcon() or setAtWorldMapCursor(true)
        end
        return setAtMinimapCursor()
    end

    local minimapCatcher, keysHeld
    function updateClickKeys()
        if addon.Emblems then
            addon.Emblems.cover(addon.Prefs.get("enabled") and addon.Prefs.held_on_entrance() and cursorOnWorldMap())
        end
        local held = addon.Prefs.get("enabled") and addon.Prefs.held(false)
        if held == keysHeld or not Minimap then
            return
        end
        keysHeld = held
        if not minimapCatcher then
            minimapCatcher = CreateFrame("Frame", nil, Minimap)
            minimapCatcher:SetAllPoints(Minimap)
            minimapCatcher:SetFrameLevel(Minimap:GetFrameLevel() + 100)
            minimapCatcher:SetScript("OnMouseDown", function(_, button)
                if button == "LeftButton" then
                    setAtMinimapCursor()
                end
            end)
        end
        minimapCatcher:EnableMouse(held)
    end
end

local fasterMountSeen
local walksOnWater, slowFall, swimsInForm = false, false, false
local avoidState = ""
function Navigator.update_road_option()
    local wantsRoads = addon.Highway and addon.Highway.available() and addon.Prefs.get("roads") or false
    if planJob or wantsRoads == (Navigator.prefers_roads or false) then
        return
    end
    Navigator.prefers_roads = wantsRoads
    Navigator.drop_road_routes()
    dropLanding()
    failedPlan, nextPlanFull = failedPlan and failedPlan.cast and clock < failedPlan.again and failedPlan or nil, true
    local finalGoal = Navigator.goal
    if finalGoal then
        finalGoal.road = nil
        if finalGoal.hop then
            finalGoal.hop.road = nil
        end
    end
    if Navigator.line then
        Navigator.line.stale = true
    end
end
local function updateTravelOptions()
    local rides = addon.Transit
    if not rides then
        return
    end
    fasterMountSeen = rides.ridden() or fasterMountSeen
    local finalGoal = Navigator.goal
    if not planJob and rides.teleports_changed() and finalGoal then
        finalGoal.hop, finalGoal.via, finalGoal.chose, finalGoal.there, finalGoal.place = nil, nil, nil, nil, nil
        finalGoal.teleport, finalGoal.noTeleport = nil, nil
        if Navigator.line then
            Navigator.line.stale = true
        end
        nextPlanFull, failedPlan = true, nil
    end
    local run = rides.wanted()
    local wet = rides.afloat()
    local diver = rides.diver()
    local wantsSlowFall = rides.gentle()
    local setAvoid, avoidHigh, avoidHostile, level, side, wantedAvoidState = addon.Wayfind.avoid, false, false, nil, nil, ""
    if setAvoid then
        avoidHigh, avoidHostile = addon.Prefs.get("avoidHigh") and true or false, addon.Prefs.get("avoidHostile") and true or false
        if avoidHigh or avoidHostile then
            level, side = UnitLevel and UnitLevel("player"), UnitFactionGroup and UnitFactionGroup("player")
            wantedAvoidState = tostring(avoidHigh) .. " " .. tostring(avoidHostile) .. " " .. tostring(level) .. " " .. tostring(side)
        end
    end
    if run == rides.pace() and wet == walksOnWater and diver == swimsInForm and wantsSlowFall == slowFall
            and wantedAvoidState == avoidState then
        fasterMountSeen = nil
        return
    end
    local fewerDrops = (slowFall and not wantsSlowFall) or (wet and not wantsSlowFall and not (walksOnWater and not slowFall))
    if fewerDrops then
        if legsWork then
            legsWork.group.todo = legsWork.todo
        end
        planJob, legsWork, nearestSearch = nil, nil, nil
    elseif planJob or legsWork or nearestSearch then
        return
    end
    if pathQuery then
        pathQuery.job = nil
    end
    dropLanding()
    if wantedAvoidState ~= avoidState then
        avoidState = wantedAvoidState
        setAvoid(avoidHigh, avoidHostile, level, side)
    end

    idleRead, idleReadDone, stand, nextSearch = nil, nil, nil, nil
    local dropsChange = wantsSlowFall ~= slowFall or wet ~= walksOnWater
    rides.pace(run)
    walksOnWater, slowFall, swimsInForm = wet, wantsSlowFall, diver
    rides.ground(wantsSlowFall, addon.Wayfind.avoiding(), wet, diver)
    local swimSpeed = diver and rides.WATER * rides.AQUATIC or rides.WATER
    addon.Wayfind.rates((wet or run <= swimSpeed) and 1 or run / swimSpeed, HOP * run * YD, run / rides.RUN)
    if dropsChange then
        Route.drops(wantsSlowFall, wet and not wantsSlowFall)
        idleRead, idleReadDone = nil, nil
        failedPlan = nil
        if fewerDrops and Navigator.line and (Navigator.line.falls or 0) + (Navigator.line.talls or 0) > 0 then
            Navigator.line = nil
            notifyLines()
        end
    end
    for _, mapRoutes in pairs(routesByMap) do
        if mapRoutes then
            Route.rated(mapRoutes, dropsChange)
        end
    end
    nextPlanFull, waysAfterGoal = true, {}
    planLegsAgain(fewerDrops)
    local finalGoal = Navigator.goal
    if finalGoal then
        local mapGoal = finalGoal.hop or finalGoal
        if mapGoal.via and not (mapGoal.there or mapGoal.riding) then
            mapGoal.via = nil
            if Navigator.line then
                Navigator.line.stale, failedPlan = true, nil
            end
        end
        if mapGoal.teleport then
            mapGoal.there = nil
            if Navigator.line then
                Navigator.line.stale, failedPlan = true, nil
            end
        end
        mapGoal.chose, mapGoal.flew, mapGoal.teleport = nil, nil, nil
        if dropsChange then
            finalGoal.place = nil
        end
    end
    if fasterMountSeen and run > rides.RUN then
        say(string.format("uses the speed of your mount for travel times now (%d%% of the run speed).", run / rides.RUN * 100 + 0.5))
    end
    fasterMountSeen = nil
end

function Navigator.check_ready_teleports()
    local finalGoal, rides = Navigator.goal, addon.Transit
    local mapGoal = finalGoal and (finalGoal.hop or finalGoal)
    local planWaits = failedPlan and not failedPlan.cast
    local atGoal = finalGoal and finalGoal.atGoal ~= nil and finalGoal.atGoal == Navigator.line
    local boards = (UnitOnTaxi and UnitOnTaxi("player")) or (mapGoal and (mapGoal.quick or 0) > 0) or Navigator.deck
    local x, y = position()
    local stop = mapGoal and (mapGoal.via and mapGoal.via.place or mapGoal)
    local atStop = mapGoal and mapGoal.there and (not x or distance(x, y, stop.x, stop.y) <= LEFT_FLIGHT_MASTER_DISTANCE)
    if planJob or not (rides and mapGoal and (mapGoal.chose or planWaits)) or boards or atGoal or atStop or finalGoal.noTeleport
            or finalGoal.noTeleports or mapGoal.teleport or mapGoal.noTeleport or mapGoal.riding or mapGoal.flew then
        return
    end
    local readyTeleports = rides.teleport_readied(finalGoal.readyTeleports or {})
    if readyTeleports then
        local lineToRide = mapGoal.via or finalGoal.hop
        finalGoal.readyTeleports, mapGoal.via, mapGoal.chose, mapGoal.there, nextPlanFull = readyTeleports, nil, nil, nil, true
        finalGoal.readiedAt = clock
        dropLanding()
        if lineToRide and Navigator.line then
            Navigator.line.stale = true
        end
        if planWaits then
            failedPlan = nil
        end
    end
end

local frame = CreateFrame("Frame")
do
    local sinceLook, frameSeconds = 0, 0

    local function reportFault(fault)
        if not perf.fault then
            recordFault(tostring(fault))
        end
        return geterrorhandler()(fault)
    end

    local function lookFrame()
        Navigator.sample_motion()
        updateClickKeys()
        sinceLook = sinceLook + frameSeconds
        if sinceLook < 0.2 and not lookNextFrame then
            return
        end
        sinceLook, lookNextFrame = 0, nil
        Navigator.update_road_option()
        updateTravelOptions()
        if addon.Attend then
            addon.Attend.look()
        end
        if lookAtPlayer() then
            Navigator.plan_from_held_place()
        else
            Navigator.swam = IsSwimming and IsSwimming()
            Navigator.run_waiting()
        end
        Navigator.check_ready_teleports()
        legsWork = makeLegsWork()
        Navigator.watch_state()
        local x, y, map = position()
        local onFlight = UnitOnTaxi and UnitOnTaxi("player")
        Navigator.watch_next(map)
        local goalIsSettled = not Navigator.goal or Navigator.route_state() == "arrived"
        if goalIsSettled and not planJob and not legsWork and not idleRead and not onFlight then
            local mapRoutes = x and routesByMap[map]
            if mapRoutes then
                local tilesAround = Route.around(x, y)
                local tilesRead = idleReadDone and idleReadDone.map == map and idleReadDone.at
                if not (tilesRead and tilesRead.key == tilesAround.key and tilesRead.dx == tilesAround.dx
                        and tilesRead.dy == tilesAround.dy) then
                    idleRead = {at = tilesAround, map = map, job = coroutine.create(function(budget)
                        Route.warm(mapRoutes, tilesAround, budget)
                    end)}
                end
            end
        end
        if x and stand and not (stand.map == map and stand.x == x and stand.y == y) then
            if not planJob and not nearestSearch and routesByMap[stand.map] then
                Route.stand(routesByMap[stand.map])
            end
            stand = nil
        end
        if x and not stand then
            stand = {map = map, x = x, y = y, since = clock}
        end
        if stand then
            local mapRoutes = x and routesByMap[map]
            local canSearch = mapRoutes and goalIsSettled and not planJob and not legsWork and not nearestSearch and not idleRead
                    and canSearchAtStand()
            if not canSearch then
                stand.job = nil
            elseif not stand.job and not stand.done and clock - stand.since >= STAND_SECONDS then
                local placeBefore, swims = lastPlaceMap == map and lastPlace or nil, IsSwimming and IsSwimming()
                local allows, standing = floorTest(map, mapRoutes, x, y), stand
                x, y, allows, swims = Navigator.start_of_plan(map, x, y, allows, swims)
                stand.job = coroutine.create(function(budget)
                    local playerPlace
                    playerPlace, budget = Route.place(mapRoutes, x, y, placeBefore, PLAYER_GROUND_RANGE, budget, nil, swims, nil,
                            nil, true, allows)
                    if playerPlace then
                        standing.place = playerPlace
                        Route.stand_lengths(mapRoutes, playerPlace, budget)
                    end
                end)
            end
            if stand.job or planJob or nearestSearch then
                stand.stopped = nil
            else
                stand.stopped = stand.stopped or clock
                if clock - stand.stopped >= STOPPED_SEARCH_KEPT_SECONDS and routesByMap[stand.map] then
                    Route.drop_stand_search(routesByMap[stand.map])
                end
            end
        end
    end

    local function drawFrame()
        if perf.first and not perf.complete and Navigator.line and not routeIsIncomplete() then
            perf.complete = (debugprofilestop() - perf.set) / 1000
        end
        if addon.Strokes then
            addon.Strokes.frame(frameSeconds)
        end
    end

    frame:SetScript("OnUpdate", function(_, elapsed)
        Budget.begin_frame(elapsed)
        clock, frameSeconds = clock + elapsed, elapsed
        xpcall(lookFrame, reportFault)
        Budget.begin_job()
        xpcall(workFrame, reportFault)
        Budget.begin_draw()
        xpcall(drawFrame, reportFault)
        local spentMs = Budget.end_frame()
        perf.long, perf.top = math.max(perf.long, spentMs), math.max(perf.top, spentMs)
    end)
end
frame:RegisterEvent("GLOBAL_MOUSE_DOWN")
frame:RegisterEvent("TAXIMAP_OPENED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("HEARTHSTONE_BOUND")
if frame.RegisterUnitEvent then
    frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
else
    frame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
end
local function chooseFlightAgain()
    local mapGoal = Navigator.goal and (Navigator.goal.hop or Navigator.goal)
    if mapGoal and not mapGoal.via then
        mapGoal.chose, mapGoal.news, nextPlanFull = nil, true, true
    end
end
local function importFlightNodes()
    if addon.Transit then
        local ok, importedNode = pcall(addon.Transit.import)
        if ok and importedNode then
            chooseFlightAgain()
        end
    end
end

do
    local isOn = true

    local function refusePathQueries()
        local refused = pathQueries
        if pathQuery then
            table.insert(refused, 1, pathQuery)
        end
        pathQueries, pathQuery = {}, nil
        for _, query in ipairs(refused) do
            query.done({found = false, why = "Bearings is off"})
        end
    end

    local function forgetMaps()
        for _, shared in pairs(sharedMeshesByMap) do
            Route.forget(shared)
        end
        routesByMap, sharedMeshesByMap, waysAfterGoal = {}, {}, {}
        lastLookMap, lastLookX, lastLookY, lastLookAt = nil, nil, nil, nil
        lastPlace, lastPlaceMap, offFloorCount, floorHold = nil, nil, nil, nil
        legsWork, idleRead, idleReadDone, stand, nextSearch = nil, nil, nil, nil, nil
        failedPlan, clearedGoal, lookNextFrame = nil, nil, nil
        Navigator.deck = nil
        Navigator.forget_ride()
        Navigator.forget_fall()
        if addon.Transit then
            addon.Transit.forget_travel()
        end
    end

    local function stop()
        frame:Hide()
        Navigator.when_placed(nil)
        if addon.Attend then
            addon.Attend.stop()
        end
        Navigator.clear()
        forgetMaps()
        updateClickKeys()
        if addon.Strokes and clock > 0 then
            addon.Strokes.set_shown(false)
        end
        refusePathQueries()
    end

    local function start()
        if addon.Strokes then
            addon.Strokes.set_shown(true)
        end
        importFlightNodes()
        lookNextFrame = true
        frame:Show()
    end

    function Navigator.apply_enabled()
        local wantsOn = addon.Prefs.get("enabled") and true or false
        if wantsOn ~= isOn then
            isOn = wantsOn
            if isOn then
                start()
            else
                stop()
            end
        end
    end
end

frame:SetScript("OnEvent", function(_, event, buttonOrLogin, reloads, spell)
    local isOff = Navigator.tell_if_off(true)
    if event == "HEARTHSTONE_BOUND" or event == "UNIT_SPELLCAST_SUCCEEDED" and not isOff then
        local x, y, map = position()
        local teleport = Navigator.goal and Navigator.goal.teleport
        local cast = addon.Transit and addon.Transit.cast(event, buttonOrLogin, spell, map, x, y,
                lastPlaceMap == map and not offFloorCount and lastPlace or nil, stand and stand.map == map and stand.place or nil)
        if cast then
            Navigator.teleport_cast()
            failedPlan = x and {x = x, y = y, far = SHORT_RETRY_MOVE_DISTANCE, again = clock + addon.Transit.TELEPORT_LANDING_SECONDS,
                    cast = true} or nil
        end
        if cast and teleport then
            teleport.castUntil = clock + addon.Transit.TELEPORT_LANDING_SECONDS
        elseif cast and Navigator.goal then
            local mapGoal = Navigator.goal.hop or Navigator.goal
            mapGoal.via, mapGoal.chose, mapGoal.there = nil, nil, nil
            planJob, nextPlanFull = nil, true
            if Navigator.line then
                Navigator.line.stale = true
            end
        elseif event == "HEARTHSTONE_BOUND" and teleport then
            Navigator.goal.teleport, Navigator.goal.there = nil, nil
            if Navigator.line then
                Navigator.line.stale = true
            end
            chooseFlightAgain()
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        Navigator.forget_held_place()
        Navigator.forget_fall()
        if not isOff then
            importFlightNodes()
        end
        local savedGoal = type(BearingsSaved) == "table" and BearingsSaved.goal
        if buttonOrLogin == true then
            Navigator.forget_earlier_goal()
            saveRide()
        elseif reloads == true and savedGoal and not Navigator.goal and not isOff then
            local valid = type(savedGoal) == "table" and type(savedGoal[1]) == "number" and type(savedGoal[2]) == "number"
                    and type(savedGoal[3]) == "number"
            local title = valid and type(savedGoal[4]) == "string" and savedGoal[4] or nil
            local owner = valid and type(savedGoal.owner) == "string" and savedGoal.owner or nil
            local inside = valid and type(savedGoal.inside) == "table" and savedGoal.inside
            if inside and not (type(inside[1]) == "number" and type(inside[2]) == "number" and type(inside[3]) == "number") then
                inside = nil
            end
            local request = {title = title, owner = owner, noTeleports = valid and savedGoal.noTeleports == true or nil,
                             atThing = valid and savedGoal.atThing == true or nil, entrance = inside and true or nil}
            local isSet = inside and Navigator.set(inside[1], inside[2], inside[3], nil, true, request)
            request.inside = inside and {map = inside[1], x = inside[2] * YD, y = inside[3] * YD}
            if not (isSet or valid and Navigator.set(savedGoal[1], savedGoal[2], savedGoal[3], nil, true, request)) then
                saveGoal(nil)
            end
        end
    elseif event == "TAXIMAP_OPENED" then
        if addon.Transit then
            local ok, learnedNode = pcall(addon.Transit.learn)
            if ok and learnedNode then
                chooseFlightAgain()
            end
        end
    elseif event == "GLOBAL_MOUSE_DOWN" and not isOff and addon.Spots and addon.Spots.map_click(buttonOrLogin, cursorOnWorldMap()) then
        return
    elseif event == "GLOBAL_MOUSE_DOWN" and not isOff and buttonOrLogin == "LeftButton" and cursorOnWorldMap() then
        if not (addon.Prefs.held_on_entrance() and setAtEntranceIcon(true)) and addon.Prefs.held(true) then
            setAtWorldMapCursor(not addon.Prefs.click_sets_game_pin())
        end
    end
end)

local function timesAndMemory()
    local lines = {}
    if not perf.set then
        lines[1] = "No goal since the login."
    elseif not perf.first then
        lines[1] = "Last goal: no line yet."
    else
        lines[1] = string.format("Last goal: first line %.2f s, ", perf.first)
            .. (perf.complete and string.format("complete route %.2f s.", perf.complete) or "the route is not complete.")
    end
    lines[2] = string.format("Longest frame work: %.1f ms since the last goal, %.1f ms since the login.", perf.long, perf.top)
    lines[3] = Budget.report()
    local addonKb
    if UpdateAddOnMemoryUsage and GetAddOnMemoryUsage then
        local ok, kb = pcall(function()
            UpdateAddOnMemoryUsage()
            return GetAddOnMemoryUsage("XalsBearings")
        end)
        addonKb = ok and type(kb) == "number" and kb or nil
    end
    lines[#lines + 1] = "Memory: " .. (addonKb and string.format("%.1f MiB Bearings, ", addonKb / 1024) or "")
        .. string.format("%.1f MiB all addons.", collectgarbage("count") / 1024)
    return lines
end

function Navigator.report()
    local lines = {}
    local function add(text)
        lines[#lines + 1] = text
    end
    local function describePlace(place)
        return place and string.format("tile %d, triangle %d%s", place.key, place.triangle, place.steep and ", steep" or "")
                or "no place yet"
    end
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("XalsBearings", "Version")
    local game, build
    if GetBuildInfo then
        game, build = GetBuildInfo()
    end
    add(string.format("Bearings %s, client %s (%s)", tostring(version or "?"), tostring(game or "?"), tostring(build or "?")))
    local x, y, map = position()
    local gateGraphs = map and BearingsFar and BearingsFar[map]
    add(string.format("Data: gate form %s, gate graph form %s, floors %s, build %s",
        addon.Doorway and addon.Doorway.FORM and tostring(addon.Doorway.FORM - 2 ^ 40) or "?", gateGraphs
        and tostring(gateGraphs.form) or "none",
        map and BearingsFloors and BearingsFloors[map] and "yes" or "no", tostring(BearingsBuild or "not in the data")))
    if x then
        add(string.format("Player: map %d, %.1f %.1f, %s", map, x / YD, y / YD, describePlace(lastPlaceMap == map and lastPlace or nil)))
    else
        add("Player: no position from the client")
    end
    local probed, probeLines = pcall(addon.Ribbon.probe, map, x, y)
    for _, text in ipairs(probed and probeLines or {"Floor: error " .. tostring(probeLines)}) do
        add(text)
    end
    local placeRoutes = x and lastPlaceMap == map and lastPlace and routesOf(map)
    if placeRoutes then
        local low, high = Route.height(placeRoutes, lastPlace.key, lastPlace.triangle)
        local allows = floorTest(map, placeRoutes, x, y)
        add(string.format("  ground of the place: %s, %s", low and string.format("%.1f to %.1f yd", low, high) or "no heights",
                not allows and "no limit" or allows(lastPlace.key, lastPlace.triangle) and "allowed" or "excluded"))
    end
    local goal = Navigator.goal
    if goal then
        add(string.format("Goal: map %d, %.1f %.1f, from %s, %s%s", goal.map, goal.x / YD, goal.y / YD, goal.from or "the player",
            describePlace(goal.place), goal.hop and ", by a ride to " .. tostring(goal.hop.to) or ""))
    else
        add("Goal: none")
    end
    local line = Navigator.line
    add((line and string.format("Line: %d yd, %d points", (line.along[line.n] - line.here) / YD, line.n) or "Line: none")
        .. ", status: " .. (Navigator.status() or noWayText or "none") .. (planJob and ", a plan is in work" or ""))
    if addon.Strokes then
        add(addon.Strokes.world_report())
    end
    add(string.format("Options: %s, speed %s, water %s (%s), fall %s (%s), aquatic %s (%s)",
            addon.Prefs.get("enabled") and "on" or "off", tostring(addon.Prefs.get("speed")),
            tostring(addon.Prefs.get("water")), walksOnWater and "on" or "off", tostring(addon.Prefs.get("fall")),
            slowFall and "on" or "off", tostring(addon.Prefs.get("aquatic")), swimsInForm and "on" or "off"))
    for _, text in ipairs(timesAndMemory()) do
        add(text)
    end
    add("Last error: " .. (perf.fault and string.format("%s (%d s before)", perf.fault, clock - perf.fault_at) or "none"))
    return lines
end
