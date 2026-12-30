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

local function keep(spot, here)
    local spots = Spots.list()
    for _, other in ipairs(spots) do
        if near(spot, other) then
            other.name = spot.name
            say("renamed the spot " .. (here and "here" or "there") .. " to " .. spot.name .. ".")
            return true
        end
    end
    if #spots >= MAX_SPOTS then
        say("keeps " .. MAX_SPOTS .. " spots. Delete one to save another.")
        return false
    end
    spots[#spots + 1] = spot
    say("saved " .. (here and "this spot" or here == false and "your goal" or "that spot") .. " as " .. spot.name .. ".")
    return true
end

-- Ctrl+Shift+click on the world map: ask for a name, then save the place that was clicked
StaticPopupDialogs["XALSBEARINGS_NAME_SPOT"] = {
    text = "Name this spot:",
    button1 = "Save",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = NAME_LENGTH,
    OnShow = function(self, spot)
        local box = self.editBox or self.EditBox
        box:SetText(spot and spot.name or "")
        box:HighlightText()
        box:SetFocus()
    end,
    OnAccept = function(self, spot)
        local box = self.editBox or self.EditBox
        if spot then
            spot.name = clean(box:GetText()) or spot.name
            keep(spot)
        end
    end,
    EditBoxOnEnterPressed = function(box)
        local dialog = box:GetParent()
        local spot = dialog.data
        if spot then
            spot.name = clean(box:GetText()) or spot.name
            keep(spot)
        end
        dialog:Hide()
    end,
    EditBoxOnEscapePressed = function(box)
        box:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

-- Right-click on the world map: a small menu with "Save this spot" appears at the cursor
local mapMenu, mapMenuSpot

local function hideMapMenu()
    if mapMenu then
        mapMenu:Hide()
    end
end

local function showMapMenu()
    if not mapMenu then
        local frame = CreateFrame("Button", nil, UIParent)
        frame:SetSize(130, 28)
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        frame:SetClampedToScreen(true)
        frame:Hide()
        local rim = frame:CreateTexture(nil, "BACKGROUND")
        rim:SetAllPoints(frame)
        rim:SetColorTexture(0.85, 0.45, 0.1, 1)
        local fill = frame:CreateTexture(nil, "BORDER")
        fill:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
        fill:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
        fill:SetColorTexture(0.09, 0.08, 0.16, 0.97)
        local glow = frame:CreateTexture(nil, "ARTWORK")
        glow:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
        glow:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
        glow:SetColorTexture(0.85, 0.45, 0.1, 0.25)
        glow:Hide()
        local label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        label:SetPoint("CENTER", frame, "CENTER", 0, 0)
        label:SetText("Save this spot")
        frame:SetScript("OnEnter", function() glow:Show() end)
        frame:SetScript("OnLeave", function() glow:Hide() end)
        frame:SetScript("OnClick", function()
            local spot = mapMenuSpot
            frame:Hide()
            if spot then
                StaticPopup_Show("XALSBEARINGS_NAME_SPOT", nil, nil, spot)
            end
        end)
        if WorldMapFrame and WorldMapFrame.HookScript then
            WorldMapFrame:HookScript("OnHide", function() frame:Hide() end)
        end
        mapMenu = frame
    end
    local scale = UIParent:GetEffectiveScale()
    local cursorX, cursorY = GetCursorPosition()
    mapMenu:ClearAllPoints()
    mapMenu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", cursorX / scale + 6, cursorY / scale - 6)
    mapMenu:Show()
end

-- called for every mouse press while the map is the target; true means the press was the menu's own
function Spots.map_click(button, onMap)
    if mapMenu and mapMenu:IsShown() and mapMenu:IsMouseOver() then
        return true
    end
    hideMapMenu()
    if button == "RightButton" and onMap then
        local spot = Spots.spot_at_cursor()
        if spot then
            mapMenuSpot = spot
            showMapMenu()
        end
    end
    return false
end

function Spots.spot_at_cursor()
    if not (WorldMapFrame and WorldMapFrame.GetMapID and WorldMapFrame.GetNormalizedCursorPosition) then
        return nil
    end
    local ok, uiMap, u, v = pcall(function()
        local id = WorldMapFrame:GetMapID()
        local cursorU, cursorV = WorldMapFrame:GetNormalizedCursorPosition()
        return id, cursorU, cursorV
    end)
    if not (ok and uiMap and u and v and u >= 0 and u <= 1 and v >= 0 and v <= 1) then
        return nil
    end
    local worldOk, map, point = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(u, v))
    if not (worldOk and map and point) then
        return nil
    end
    local x, y = point:GetXY()
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(uiMap)
    return {name = clean(info and info.name) or "A place on the map", map = map, x = x, y = y}
end

-- the place your route is going to, saved with a name
function Spots.save_goal(name)
    local goal = Navigator.goal
    local place = goal and (goal.inside or goal)
    if not (place and place.map and place.x and place.y) then
        say("has no goal to save. Set a goal on the map first.")
        return false
    end
    local spot = {map = place.map, x = place.x / YD, y = place.y / YD}
    spot.name = clean(name) or clean(goal.title) or areaName(spot.map, spot.x, spot.y) or "A place on the map"
    return keep(spot, false)
end

function Spots.save(name)
    local lowered = type(name) == "string" and name:lower()
    if lowered == "goal" or lowered and lowered:sub(1, 5) == "goal " then
        return Spots.save_goal(name:sub(6))
    end
    local here = {pcall(Navigator.position)}
    local x, y, map = here[2], here[3], here[4]
    if not (here[1] and x and y and map) then
        say("cannot tell where you are right now.")
        return false
    end
    name = clean(name)
    if not name then
        local sub, zone = GetSubZoneText(), GetZoneText()
        name = clean(sub ~= "" and zone ~= "" and sub ~= zone and (sub .. ", " .. zone) or (zone ~= "" and zone or sub)) or "A spot"
    end
    return keep({name = name, map = map, x = x / YD, y = y / YD}, true)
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
