local _, addon = ...
local Navigator = addon.Navigator

local YD = 60
local SAME_PLACE_YARDS = 3
local STILL_AT_PLACE_YARDS = 8
local MAX_PLACES_AFTER_GOAL = 6
local MAX_STEP_YARDS = 1500

local Follow = {}
addon.Attend = Follow

local function worldPlace(uiMap, u, v)
    local map, point = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(u, v))
    if map and point then
        local x, y = point:GetXY()
        return map, x, y
    end
end

local function arrowPlace(element)
    if type(element.wx) == "number" and type(element.wy) == "number" and type(element.instance) == "number" then
        return element.instance, element.wy, element.wx
    end
end

local function restedPlacesAfter(guide, element, map, x, y)
    local placesAfter, afterArrow = {}, false

    local function leavesByFlightOrHearth(step)
        for _, part in ipairs(step and step.elements or {}) do
            if part.tag == "fly" or part.tag == "hs" then
                return true
            end
        end
    end
    if leavesByFlightOrHearth(element.step) then
        return placesAfter
    end
    for _, waypoint in ipairs(type(guide.activeWaypoints) == "table" and guide.activeWaypoints or {}) do
        if waypoint == element then
            afterArrow = true
        elseif afterArrow and not (waypoint.skip or waypoint.hidden or waypoint.lowPrio
                or (waypoint.parent and (waypoint.parent.completed or waypoint.parent.skip))) then
            local waypointMap, ox, oy = arrowPlace(waypoint)
            if waypointMap then
                local stepYards = math.sqrt((ox - x) * (ox - x) + (oy - y) * (oy - y))
                if waypointMap ~= map or stepYards > MAX_STEP_YARDS or #placesAfter >= MAX_PLACES_AFTER_GOAL then
                    break
                end
                if stepYards > SAME_PLACE_YARDS then
                    placesAfter[#placesAfter + 1] = {x = ox, y = oy, later = not (waypoint.step and waypoint.step.active) or nil}
                    x, y = ox, oy
                end
                if leavesByFlightOrHearth(waypoint.step) then
                    break
                end
            end
        end
    end
    return placesAfter
end

local function restedPlace()
    local arrow, guide = RXPG_ARROW, RXP
    local element = arrow and guide and not guide.hideArrow and arrow.element
    local step = element and element.step
    if step and step.active then
        local map, x, y = arrowPlace(element)
        if map then
            local ok, placesAfter = pcall(restedPlacesAfter, guide, element, map, x, y)
            return map, x, y, ok and placesAfter or nil
        end
    end
end

local function guidelimePlace()
    local element = GuidelimeArrow and GuidelimeArrow.element
    if element and not element.completed then
        return arrowPlace(element)
    end
end

local function polestarPlace()
    local api = Polestar and Polestar.Nav and Polestar.Nav.API
    local target = api and api.version == 1 and api.Target and api.Target()
    local place = target and (target.next or target)
    if place and place.map and place.x and place.y then
        return worldPlace(place.map, place.x, place.y)
    end
end

local replacedWaypoint
local function tomtomPlace()
    local uid = addon.Pointer.target()
    if uid and uid ~= replacedWaypoint then
        return worldPlace(uid[1], uid[2], uid[3])
    end
end

function Follow.replace_open_map_waypoint()
    local uid = addon.Pointer.target()
    if uid and uid.from == "OpenMap" then
        replacedWaypoint = uid
    end
end

local function goalIsAt(goal, map, x, y)
    goal = goal and goal.inside or goal
    if not goal or goal.map ~= map then
        return false
    end
    local dx, dy = goal.x / YD - x, goal.y / YD - y
    return dx * dx + dy * dy <= SAME_PLACE_YARDS * SAME_PLACE_YARDS
end

function Follow.goal_is_at_waypoint(uid)
    local map, x, y = worldPlace(uid[1], uid[2], uid[3])
    return map ~= nil and goalIsAt(Navigator.goal, map, x, y)
end

local function pinPlace()
    local waypoint = C_Map.GetUserWaypoint()
    if waypoint and waypoint.uiMapID and waypoint.position then
        return worldPlace(waypoint.uiMapID, waypoint.position.x, waypoint.position.y)
    end
end

local function saved()
    if type(BearingsSaved) ~= "table" then
        BearingsSaved = {}
    end
    return BearingsSaved
end

local NOT_PLAYER_CALLERS = {
    "[/\\]RXPGuides[/\\]",
    "[/\\]Guidelime[/\\]",
    "[/\\]Polestar[^/\\]*[/\\]",
    "[/\\]Blizzard_QuestSuperTracking%.lua",
}
local function calledByPlayer()
    local stack = debugstack and debugstack(1)
    if (issecretvalue and issecretvalue(stack)) or type(stack) ~= "string" then
        return true
    end
    for _, pattern in ipairs(NOT_PLAYER_CALLERS) do
        if stack:find(pattern) then
            return false
        end
    end
    return true
end

local SAME_PIN = 0.0001
local pinChoices, pinChoicesSeen = 0, 0
if hooksecurefunc and C_Map and C_Map.SetUserWaypoint then
    hooksecurefunc(C_Map, "SetUserWaypoint", function(point)
        local ok, byPlayer = pcall(calledByPlayer)
        local position = type(point) == "table" and point.position
        saved().chosenPin = ok and byPlayer and position and {point.uiMapID, position.x, position.y} or nil
        if saved().chosenPin then
            pinChoices = pinChoices + 1
            if addon.Prefs.get("guides") then
                Navigator.when_placed(nil)
            end
        end
    end)
end
function Follow.pin_of_addon()
    pinChoicesSeen = pinChoices
end

local keptGoal
local donePlaceOf = {}

function Follow.clear_pin_at(goal)
    local ok, map, x, y = pcall(pinPlace)
    if ok and map and goalIsAt(goal, map, x, y) and C_Map.ClearUserWaypoint then
        pcall(C_Map.ClearUserWaypoint)
        if keptGoal and goalIsAt(keptGoal, map, x, y) then
            keptGoal.pinned = nil
        end
    end
end

local function pinIsChosen()
    local chosen = type(BearingsSaved) == "table" and BearingsSaved.chosenPin
    local waypoint = chosen and C_Map.GetUserWaypoint()
    local position = waypoint and waypoint.position
    return position ~= nil and waypoint.uiMapID == chosen[1] and math.abs(position.x - chosen[2]) <= SAME_PIN
            and math.abs(position.y - chosen[3]) <= SAME_PIN
end

local PIN_SOURCE_NAME = "the pin of the map"
local pinReturns
local function trackedPinPlace()
    if not pinIsChosen() then
        pinReturns = nil
        return nil
    end
    local goal = Navigator.goal
    if goal and goal.from == PIN_SOURCE_NAME then
        pinReturns = nil
    end
    if pinReturns or C_SuperTrack.IsSuperTrackingUserWaypoint() then
        return pinPlace()
    end
    if goal and goal.from == PIN_SOURCE_NAME then
        local map, x, y = pinPlace()
        if map and goalIsAt(goal, map, x, y) then
            return map, x, y
        end
    end
end

local QUEST_PLACE_SECONDS, FLIGHT_PLACE_RETRY_SECONDS = 2, 2
local trackedNode, trackedNodeReadTime, trackedNodeMap, trackedNodeX, trackedNodeY
local function trackedFlightPlace()
    local kind, id = C_SuperTrack.GetSuperTrackedMapPin()
    if not id or kind ~= Enum.SuperTrackingMapPinType.TaxiNode then
        return nil
    end
    if id ~= trackedNode or not trackedNodeMap and GetTime() - trackedNodeReadTime >= FLIGHT_PLACE_RETRY_SECONDS then
        trackedNode, trackedNodeReadTime, trackedNodeMap = id, GetTime(), nil
        trackedNodeMap, trackedNodeX, trackedNodeY = Navigator.up(function(uiMap)
            for _, taxiNode in ipairs(C_TaxiMap.GetTaxiNodesForMap(uiMap) or {}) do
                if taxiNode.nodeID == id and taxiNode.position then
                    return worldPlace(uiMap, taxiNode.position.x, taxiNode.position.y)
                end
            end
        end)
    end
    return trackedNodeMap, trackedNodeX, trackedNodeY
end

local questId, questReadTime, questMap, questX, questY
local function chosenQuest()
    return type(BearingsSaved) == "table" and BearingsSaved.chosenQuest or nil
end
if hooksecurefunc and C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
    hooksecurefunc(C_SuperTrack, "SetSuperTrackedQuestID", function(id)
        local ok, byPlayer = pcall(calledByPlayer)
        saved().chosenQuest = ok and byPlayer and type(id) == "number" and id > 0 and id or nil
    end)
end
local function questMarker(id, uiMap)
    for _, questOnMap in ipairs(C_QuestLog.GetQuestsOnMap(uiMap) or {}) do
        if questOnMap.questID == id and type(questOnMap.x) == "number" and type(questOnMap.y) == "number" then
            return worldPlace(uiMap, questOnMap.x, questOnMap.y)
        end
    end
end
local function trackedQuestPlace()
    local id = C_SuperTrack.GetSuperTrackedQuestID()
    if type(id) ~= "number" or id <= 0 or id ~= chosenQuest() then
        questId = nil
        return nil
    end
    local now = GetTime()
    if id ~= questId or now - questReadTime >= QUEST_PLACE_SECONDS then
        questId, questReadTime, questMap = id, now, nil
        local questUiMap = GetQuestUiMapID and GetQuestUiMapID(id)
        local map, x, y
        if type(questUiMap) == "number" and questUiMap > 0 then
            map, x, y = questMarker(id, questUiMap)
        end
        if not map then
            map, x, y = Navigator.up(function(uiMap)
                return questMarker(id, uiMap)
            end)
        end
        if not map and C_QuestLog.GetNextWaypoint then
            local uiMap, u, v = C_QuestLog.GetNextWaypoint(id)
            if uiMap and u and v then
                map, x, y = worldPlace(uiMap, u, v)
            end
        end
        questMap, questX, questY = map, x, y
    end
    return questMap, questX, questY
end

local PIN_ICON = "Interface\\Minimap\\Minimap-Waypoint-MapPin-Tracked"
local FLIGHT_ICON = "Interface\\Minimap\\Tracking\\FlightMaster"
local QUEST_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"
local GUIDE_ICON = "Interface\\Minimap\\Tracking\\Class"
local CORPSE_ICON = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"

local sources = {
    {PIN_SOURCE_NAME, trackedPinPlace, "Goal: map pin", PIN_ICON},
    {"the flight master that the map tracks", trackedFlightPlace, "Goal: tracked flight master", FLIGHT_ICON},
    {"the quest that the client tracks", trackedQuestPlace, "Goal: tracked quest", QUEST_ICON},
    {"Polestar", polestarPlace, "Goal: Polestar guide", GUIDE_ICON},
    {"RestedXP", restedPlace, "Goal: RestedXP guide", GUIDE_ICON},
    {"Guidelime", guidelimePlace, "Goal: Guidelime guide", GUIDE_ICON},
    {"TomTom", tomtomPlace, "Goal: TomTom waypoint", PIN_ICON},
}

local CORPSE_SOURCE_NAME = "your corpse"

function Follow.source()
    local goal = Navigator.goal
    if not goal then
        return nil
    elseif not goal.from then
        return "Goal: " .. (goal.title or goal.owner or "set by you"), PIN_ICON
    elseif goal.from == CORPSE_SOURCE_NAME then
        return "Goal: your corpse", CORPSE_ICON
    end
    for _, source in ipairs(sources) do
        if source[1] == goal.from then
            return source[3], source[4]
        end
    end
end

local DUNGEON_KINDS = {party = true, raid = true}
local DOOR_FROM_OUTSIDE_YARDS = 300
local STALE_CORPSE_YARDS = 1500

local function nearestDoor(entranceData, map, x, y, mostYards)
    local bestIndex, leastDistance
    for i = 1, #entranceData - 6, 7 do
        if entranceData[i] == map then
            local dx, dy = entranceData[i + 1] / YD - x, entranceData[i + 2] / YD - y
            local distance = dx * dx + dy * dy
            if distance <= mostYards * mostYards and (not leastDistance or distance < leastDistance) then
                bestIndex, leastDistance = i, distance
            end
        end
    end
    return bestIndex
end

local function noteOutside()
    local _, kind = GetInstanceInfo()
    if kind ~= "none" or UnitIsDeadOrGhost("player") then
        return
    end
    local x, y, map = Navigator.position()
    if not map then
        return
    end
    local place = saved().outside
    if type(place) ~= "table" then
        place = {}
        saved().outside = place
    end
    place.map, place.x, place.y = map, x / YD, y / YD
end

local function keepInstanceOfDeath()
    local _, kind, _, _, _, _, _, instanceMap = GetInstanceInfo()
    local entranceData = BearingsEntrances and BearingsEntrances[instanceMap]
    if not (DUNGEON_KINDS[kind] and type(entranceData) == "table" and #entranceData >= 7) then
        saved().corpse = nil
        return
    end
    local x, y, map = Navigator.position()
    if map == instanceMap then
        saved().corpse = {instanceMap, x / YD, y / YD}
        return
    end
    local outside = saved().outside
    local door = type(outside) == "table" and type(outside.x) == "number" and type(outside.y) == "number"
            and nearestDoor(entranceData, outside.map, outside.x, outside.y, DOOR_FROM_OUTSIDE_YARDS)
    if door then
        saved().corpse = {instanceMap, entranceData[door + 5] / YD, entranceData[door + 6] / YD}
    elseif type(outside) == "table" and type(outside.x) == "number" and type(outside.y) == "number" then
        saved().corpse = {instanceMap, enteredMap = outside.map, enteredX = outside.x, enteredY = outside.y}
    else
        saved().corpse = {instanceMap}
    end
end

local deathFrame = CreateFrame("Frame")
deathFrame:RegisterEvent("PLAYER_DEAD")
deathFrame:RegisterEvent("PLAYER_UNGHOST")
deathFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_DEAD" then
        if addon.Prefs.get("enabled") then
            pcall(keepInstanceOfDeath)
        end
    elseif type(BearingsSaved) == "table" then
        BearingsSaved.corpse = nil
    end
end)

local function clientCorpsePlace()
    return Navigator.up(function(uiMap)
        local position = C_DeathInfo.GetCorpseMapPosition(uiMap)
        if position then
            return worldPlace(uiMap, position:GetXY())
        end
    end)
end

local function instanceCorpsePlace()
    local corpse = type(BearingsSaved) == "table" and BearingsSaved.corpse
    if type(corpse) ~= "table" or type(corpse[1]) ~= "number" then
        return nil
    end
    local entranceData = BearingsEntrances and BearingsEntrances[corpse[1]]
    if type(entranceData) ~= "table" or #entranceData < 7 then
        return nil
    end
    local ok, map, x, y = pcall(clientCorpsePlace)
    local door
    if ok and map and x and y then
        door = nearestDoor(entranceData, map, x, y, STALE_CORPSE_YARDS)
        if not door then
            return nil
        end
        if corpse.enteredMap == map and type(corpse.enteredX) == "number" and type(corpse.enteredY) == "number" then
            local dx, dy = corpse.enteredX - x, corpse.enteredY - y
            if dx * dx + dy * dy <= DOOR_FROM_OUTSIDE_YARDS * DOOR_FROM_OUTSIDE_YARDS then
                return nil
            end
        end
    end
    if type(corpse[2]) ~= "number" or type(corpse[3]) ~= "number" then
        if not door then
            return nil
        end
        corpse[2], corpse[3] = entranceData[door + 5] / YD, entranceData[door + 6] / YD
    end
    return corpse[1], corpse[2], corpse[3]
end

local CORPSE_PLACES = {instanceCorpsePlace, clientCorpsePlace}

local HOLDS_BACK = {holdsBack = true}

function Follow.kept()
    return keptGoal
end

local function dropKeptGoal(event)
    local goal = keptGoal
    keptGoal = nil
    if type(BearingsSaved) == "table" then
        BearingsSaved.goal = nil
    end
    Navigator.tell(event, goal)
end

local function endKeptGoal(event)
    for i, source in ipairs(sources) do
        if source[2] == trackedPinPlace then
            donePlaceOf[i] = keptGoal
        end
    end
    dropKeptGoal(event)
end

function Follow.drop_kept(id)
    if not (keptGoal and keptGoal.id == id) then
        return false
    end
    endKeptGoal("cleared")
    return true
end

function Follow.replace_kept()
    local goal = keptGoal
    if goal then
        keptGoal = nil
        Navigator.tell("replaced", goal)
    end
end

local function runToCorpse(goal)
    if not UnitIsGhost("player") or not addon.Prefs.get("corpse") then
        if Navigator.done and Navigator.done.from == CORPSE_SOURCE_NAME then
            Navigator.done = nil
        end
        local previousGoal = keptGoal
        keptGoal = nil
        if not previousGoal then
            return false
        elseif goal and not goal.from then
            Navigator.tell("replaced", previousGoal)
            return false
        end
        local request = {restored = true, id = previousGoal.id, title = previousGoal.title, owner = previousGoal.owner,
                         hold = previousGoal.hold, noTeleports = previousGoal.noTeleports, arrived = previousGoal.arrived,
                         inside = previousGoal.inside, fixed = previousGoal.fixed, atThing = previousGoal.atThing}
        if Navigator.set(previousGoal.map, previousGoal.x / YD, previousGoal.y / YD, nil, nil, request) then
            Navigator.goal.pinned, Navigator.goal.skip = previousGoal.pinned, previousGoal.skip
            return true
        end
        if type(BearingsSaved) == "table" then
            BearingsSaved.goal = nil
        end
        Navigator.tell("cleared", previousGoal)
        return false
    end
    local hasPlace = false
    for _, place in ipairs(CORPSE_PLACES) do
        local ok, map, x, y = pcall(place)
        if ok and map and x and y then
            hasPlace = true
            if Navigator.done and Navigator.done.from == CORPSE_SOURCE_NAME and goalIsAt(Navigator.done, map, x, y) then
                return false
            end
            if goal and goal.from == CORPSE_SOURCE_NAME and goalIsAt(goal, map, x, y) then
                return true
            end
            if Navigator.set(map, x, y, CORPSE_SOURCE_NAME, nil, HOLDS_BACK) then
                if goal and not goal.from then
                    if keptGoal and keptGoal ~= goal then
                        Navigator.tell("replaced", keptGoal)
                    end
                    keptGoal = goal
                end
                return true
            end
        end
    end
    return not hasPlace and goal ~= nil and goal.from == CORPSE_SOURCE_NAME
end

local playerAtDone, freeWhenGone = {}, {}
local function playerLeftDonePlace(i)
    local x, y, map = Navigator.position()
    local before = playerAtDone[i]
    if not before.x then
        return true
    elseif not x then
        return false
    end
    local dx, dy = (x - before.x) / YD, (y - before.y) / YD
    return map ~= before.map or dx * dx + dy * dy > STILL_AT_PLACE_YARDS * STILL_AT_PLACE_YARDS
end

local watchedDone
local sourceMap, sourceX, sourceY, sourcePlacesAfter, sourceFailed = {}, {}, {}, {}, {}
local TOMTOM_SOURCE = #sources
local tomtomChoice, tomtomChoiceSeen, tomtomFirst
local function readSources(newTomtom)
    for i = 1, #sources do
        sourceMap[i] = nil
    end
    if not addon.Prefs.get("guides") then
        return
    end
    for i = 1, #sources do
        local ok, map, x, y, placesAfter = pcall(sources[i][2])
        sourceFailed[i] = not ok
        if ok and map and x and y then
            sourceMap[i], sourceX[i], sourceY[i], sourcePlacesAfter[i] = map, x, y, placesAfter
        end
    end
    local done = Navigator.done
    local isNewDone = done ~= watchedDone
    watchedDone = done
    for i = 1, #sources do
        local map, x, y = sourceMap[i], sourceX[i], sourceY[i]
        local isPin = sources[i][2] == trackedPinPlace
        if map and isNewDone and goalIsAt(done, map, x, y) and (isPin or not done.aside) then
            local playerX, playerY, playerMap = Navigator.position()
            donePlaceOf[i], freeWhenGone[i] = done, nil
            playerAtDone[i] = {x = playerX, y = playerY, map = playerMap}
        elseif donePlaceOf[i] and not sourceFailed[i] then
            local isAside = isNewDone and (done == nil or done.aside)
            freeWhenGone[i] = freeWhenGone[i] or isNewDone and done and not done.from
            if not map or not goalIsAt(donePlaceOf[i], map, x, y)
                    or not isPin and (isAside or (isNewDone or freeWhenGone[i]) and playerLeftDonePlace(i)) then
                donePlaceOf[i] = nil
            end
        end
    end
    if newTomtom then
        donePlaceOf[TOMTOM_SOURCE] = nil
    elseif donePlaceOf[TOMTOM_SOURCE] and tomtomChoice and tomtomChoice.uid == addon.Pointer.target() then
        tomtomFirst = nil
    end
end

local TOMTOM_PLAYER_PREFIX = "TomTom/"
local QUEST_OBJECTIVE = "TomTom/poi"
local function setByPlayer(uid)
    local from = type(uid) == "table" and uid.from
    return type(from) == "string" and from:sub(1, #TOMTOM_PLAYER_PREFIX) == TOMTOM_PLAYER_PREFIX
end

local function pointsAtThing(i)
    if i == TOMTOM_SOURCE then
        local uid = addon.Pointer.target()
        local isQuest = uid.from == QUEST_OBJECTIVE
        return isQuest or not (setByPlayer(uid) or uid.corpse or uid.from == "OpenMap") or nil
    end
    return sources[i][1] ~= PIN_SOURCE_NAME or nil
end

function Follow.is_tomtom_goal(goal)
    return goal.from == sources[TOMTOM_SOURCE][1]
end

local function newTomtomChoice()
    local ok, choice = pcall(addon.Pointer.choice)
    choice = ok and choice and setByPlayer(choice.uid) and choice or nil
    local isNew = tomtomChoiceSeen and choice ~= nil and choice ~= tomtomChoice
    tomtomChoiceSeen, tomtomChoice = true, choice
    if choice == nil then
        tomtomFirst = nil
    end
    return isNew
end

local function sameSourcePlace(i, j)
    local dx, dy = sourceX[i] - sourceX[j], sourceY[i] - sourceY[j]
    return sourceMap[i] == sourceMap[j] and dx * dx + dy * dy <= SAME_PLACE_YARDS * SAME_PLACE_YARDS
end

local function tomtomGoesFirst()
    if not (tomtomFirst and sourceMap[TOMTOM_SOURCE] and tomtomChoice.uid == addon.Pointer.target()) then
        return false
    end
    for i = 1, #sources - 1 do
        if sourceMap[i] and sameSourcePlace(i, TOMTOM_SOURCE) then
            return false
        end
    end
    return true
end

local sourcesInOrder = {}
local function sourceOrder()
    local first = tomtomGoesFirst() and TOMTOM_SOURCE or nil
    sourcesInOrder[1] = first
    local count = first and 1 or 0
    for i = 1, #sources do
        if i ~= first then
            count = count + 1
            sourcesInOrder[count] = i
        end
    end
    return ipairs(sourcesInOrder)
end

function Follow.look()
    local goal = Navigator.goal
    pcall(noteOutside)
    local newTomtom = newTomtomChoice() and addon.Prefs.get("guides")
    local newPinChoice = pinChoices ~= pinChoicesSeen and addon.Prefs.get("guides") and pinIsChosen()
    if newTomtom and goal and not goal.from then
        goal.aside = true
        Navigator.done = goal
        Navigator.clear("replaced")
        goal = nil
    end
    if newTomtom then
        tomtomFirst = true
        Navigator.when_placed(nil)
    elseif newPinChoice then
        tomtomFirst = nil
    end
    local ok, onCorpseRun = pcall(runToCorpse, goal)
    if keptGoal and (newTomtom or newPinChoice) then
        local found, map, x, y = pcall(newTomtom and sources[TOMTOM_SOURCE][2] or pinPlace)
        if not (found and map and goalIsAt(keptGoal, map, x, y)) then
            endKeptGoal("replaced")
        end
        if ok and onCorpseRun then
            pinChoicesSeen = pinChoices
        end
    end
    if ok and onCorpseRun then
        goal = Navigator.goal
        if newTomtom and goal and not goal.from then
            goal.aside = true
            Navigator.done = goal
            Navigator.clear("replaced")
        end
        readSources(newTomtom)
        return
    end
    goal = Navigator.goal
    local keepsPlayerGoal = false
    if goal and not goal.from then
        local ok, map, x, y = pcall(pinPlace)
        local pinAtGoal = ok and map and goalIsAt(goal, map, x, y)
        if pinAtGoal and not goal.hold then
            goal.pinned = true
        end
        if not ok or pinAtGoal or not (goal.pinned or newPinChoice) then
            keepsPlayerGoal = true
        else
            Navigator.done = goal
            Navigator.clear((newPinChoice or ok and map) and "replaced" or "cleared")
            goal = nil
        end
    end
    pinChoicesSeen = pinChoices
    readSources(newTomtom)
    if keepsPlayerGoal then
        return
    end
    local sourceAtDonePlace, stepsGiven
    local showSteps = addon.Prefs.get("steps")
    for _, i in sourceOrder() do
        local map, x, y = sourceMap[i], sourceX[i], sourceY[i]
        if map then
            if donePlaceOf[i] then
                sourceAtDonePlace = true
                if not goal and not stepsGiven and donePlaceOf[i] == Navigator.done and Navigator.done.from
                        and Navigator.done.from ~= CORPSE_SOURCE_NAME then
                    stepsGiven = true
                    Navigator.after(showSteps and sourcePlacesAfter[i] or nil)
                end
            elseif goalIsAt(goal, map, x, y) and goal.atThing == pointsAtThing(i)
                    or Navigator.set(map, x, y, sources[i][1], nil, {atThing = pointsAtThing(i)}) then
                Navigator.after(showSteps and sourcePlacesAfter[i] or nil)
                Navigator.goal.nextPlace = not Navigator.goal.inside and sourcePlacesAfter[i] and sourcePlacesAfter[i][1] or nil
                return
            end
        end
    end

    if goal or (Navigator.rest and not sourceAtDonePlace) then
        Navigator.clear()
    end
end

function Follow.stop()
    local ok, map, x, y = pcall(pinPlace)
    pinReturns = pinReturns or ok and map ~= nil and (goalIsAt(Navigator.goal, map, x, y) or goalIsAt(keptGoal, map, x, y))
    if pinReturns then
        tomtomFirst = nil
    end
    if keptGoal then
        dropKeptGoal("cleared")
    end
    Navigator.done, watchedDone = nil, nil
    donePlaceOf, freeWhenGone, playerAtDone = {}, {}, {}
    if type(BearingsSaved) == "table" then
        BearingsSaved.outside = nil
    end
end
