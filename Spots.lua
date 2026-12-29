-- Spots.lua
-- Xal's own file (not from PathLab): saved spots. Save the place you are standing with a name,
-- go back to it with one click, and see the last places you went.
local _, addon = ...
local Navigator = addon.Navigator

local Spots = {}
addon.Spots = Spots

local YD = 60
local MAX_SPOTS = 8
local MAX_RECENT = 5
local SAME_PLACE = 30 -- yards: two goals this close are the same place
local NAME_LENGTH = 40

local lastGoalId

local function say(text)
    print("|cff66ccffXal's Bearings|r " .. text)
end

local function store()
    BearingsOptions = BearingsOptions or {}
    local options = BearingsOptions
    if type(options.spots) ~= "table" then options.spots = {} end
    if type(options.recent) ~= "table" then options.recent = {} end
    return options
end

local function clean(name)
    if type(name) ~= "string" then
        return nil
    end
    name = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", ""):gsub("%c", ""):match("^%s*(.-)%s*$")
    if name == "" then
        return nil
    end
    return name:sub(1, NAME_LENGTH)
end

-- the zone a world point is in, for a goal that came without a name
local function areaName(map, x, y)
    local ok, name = pcall(function()
        local uiMap = C_Map.GetMapPosFromWorldPos(map, CreateVector2D(x, y))
        local info = uiMap and C_Map.GetMapInfo(uiMap)
        return info and info.name
    end)
    return ok and type(name) == "string" and name or nil
end

local function near(a, b)
    if a.map ~= b.map then
        return false
    end
    local dx, dy = a.x - b.x, a.y - b.y
    return dx * dx + dy * dy <= SAME_PLACE * SAME_PLACE
end

function Spots.list()
    return store().spots
end

function Spots.recent()
    return store().recent
end

function Spots.go(spot)
    if not (spot and BearingsAPI and BearingsAPI.SetWorldGoal) then
        return false
    end
    local ok, set = pcall(BearingsAPI.SetWorldGoal, spot.map, spot.x, spot.y, spot.name)
    if ok and set then
        return true
    end
    say("could not find a way to " .. tostring(spot.name) .. ".")
    return false
end

-- the first saved spot (or recent place) whose name starts with, or contains, the words
function Spots.find(words)
    words = clean(words)
    if not words then
        return nil
    end
    words = words:lower()
    local found
    for _, spot in ipairs(Spots.list()) do
        local name = spot.name:lower()
        if name == words then
            return spot
        elseif not found and name:find(words, 1, true) then
            found = spot
        end
    end
    return found
end

function Spots.save(name)
    local here = {pcall(Navigator.position)}
    local x, y, map = here[2], here[3], here[4]
    if not (here[1] and x and y and map) then
        say("cannot tell where you are right now.")
        return false
    end
    local spots = Spots.list()
    if #spots >= MAX_SPOTS then
        say("keeps " .. MAX_SPOTS .. " spots. Delete one to save another.")
        return false
    end
    name = clean(name)
    if not name then
        local sub, zone = GetSubZoneText(), GetZoneText()
        name = clean(sub ~= "" and zone ~= "" and sub ~= zone and (sub .. ", " .. zone) or (zone ~= "" and zone or sub)) or "A spot"
    end
    local spot = {name = name, map = map, x = x / YD, y = y / YD}
    for _, other in ipairs(spots) do
        if near(spot, other) then
            other.name = name
            say("renamed the spot here to " .. name .. ".")
            return true
        end
    end
    spots[#spots + 1] = spot
    say("saved this spot as " .. name .. ".")
    return true
end

function Spots.delete(spot)
    local spots = Spots.list()
    for i, other in ipairs(spots) do
        if other == spot then
            table.remove(spots, i)
            return true
        end
    end
    return false
end

local function remember(goal)
    local place = goal.inside or goal
    if not (place.map and place.x and place.y) then
        return
    end
    local entry = {map = place.map, x = place.x / YD, y = place.y / YD}
    local recent = Spots.recent()
    for i = #recent, 1, -1 do
        if near(entry, recent[i]) then
            table.remove(recent, i)
        end
    end
    entry.name = clean(goal.title) or areaName(entry.map, entry.x, entry.y) or "A place on the map"
    table.insert(recent, 1, entry)
    while #recent > MAX_RECENT do
        table.remove(recent)
    end
end

local function onGoalEvent()
    local goal = Navigator.goal
    if not goal or goal.id == lastGoalId then
        return
    end
    lastGoalId = goal.id
    if goal.from then
        return -- a step of a guide, not a place you chose
    end
    pcall(remember, goal)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function()
    if BearingsAPI and BearingsAPI.Subscribe then
        BearingsAPI.Subscribe(onGoalEvent)
    end
end)
