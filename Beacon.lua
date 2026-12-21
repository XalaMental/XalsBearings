-- Xal's own file (not from PathLab): when you pick a destination, Waypoint UI shows its on-screen marker there.
-- One way only: Bearings tells Waypoint UI. It sets the marker once per destination and removes it when the route ends.
local _, addon = ...
local Navigator = addon.Navigator

local FLAG = "Bearings_Destination"
local SAME_YARDS = 3

local marked          -- the destination we put a marker on: {id = ...}
local finishedId      -- the destination we arrived at, so the marker does not come back
local waitsForCombat = false

local function waypointUi()
    local api = _G.WaypointUIAPI
    return api and api.Navigation
end

local function wanted()
    return not (addon.Prefs and addon.Prefs.get("waypointMarker") == false)
end

local function nativePinAt(map, x, y)
    local pin = C_Map and C_Map.GetUserWaypoint and C_Map.GetUserWaypoint()
    if not (pin and pin.uiMapID and pin.position) then
        return false
    end
    local ok, pinMap, point = pcall(C_Map.GetWorldPosFromMapPos, pin.uiMapID, CreateVector2D(pin.position.x, pin.position.y))
    if not (ok and pinMap == map and point) then
        return false
    end
    local px, py = point:GetXY()
    local dx, dy = px - x, py - y
    return dx * dx + dy * dy <= SAME_YARDS * SAME_YARDS
end

local function takeMarkerAway()
    local nav = waypointUi()
    if marked and nav then
        local ok, ours = pcall(nav.IsUserNavigationFlagged, FLAG)
        if ok and ours then
            pcall(nav.ClearUserNavigation)
        end
    end
    marked = nil
end

local function putMarker(goal)
    local nav = waypointUi()
    if not (nav and nav.NewUserNavigation and C_Map and C_Map.CanSetUserWaypointOnMap) then
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        waitsForCombat = true
        return
    end
    if nativePinAt(goal.map, goal.x, goal.y) then
        marked = {id = goal.id, native = true}
        return
    end
    local ok, uiMap, u, v = pcall(Navigator.map_point, goal.map, goal.x, goal.y, C_Map.CanSetUserWaypointOnMap)
    if not (ok and uiMap and u and v) then
        return
    end
    local placed = pcall(nav.NewUserNavigation, {
        mapID = uiMap, x = u * 100, y = v * 100, name = goal.title, flags = FLAG,
        suppressPathfinding = true, suppressAudio = true,
    })
    if placed then
        marked = {id = goal.id}
        if addon.Attend and addon.Attend.pin_of_addon then
            addon.Attend.pin_of_addon()
        end
    end
end

local function sync()
    local goal = BearingsAPI and BearingsAPI.GetGoal()
    local ours = goal and not goal.source and wanted() and goal.id ~= finishedId
    if marked and not (ours and goal.id == marked.id) then
        if marked.native then
            marked = nil
        else
            takeMarkerAway()
        end
    end
    if ours and not marked then
        putMarker(goal)
    end
end

local function onEvent(event, id)
    if event == "arrived" then
        finishedId = id
    end
    pcall(sync)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:SetScript("OnEvent", function()
    if waitsForCombat then
        waitsForCombat = false
        pcall(sync)
    end
end)

if BearingsAPI and BearingsAPI.Subscribe then
    BearingsAPI.Subscribe(onEvent)
end
