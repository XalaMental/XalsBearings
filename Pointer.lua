local _, addon = ...
local Navigator = addon.Navigator

local YD = 60
local TITLE = "Bearings"
local MIN_POINT_AHEAD = 5 * YD
local QUEST_OBJECTIVE = "TomTom/poi"
local FREE_ARROW_TEXTURE, FREE_ARROW_SIZE = "Interface\\AddOns\\XalsBearings\\Drifter", 48
local FREE_ARROW_TOP_GAP, FREE_ARROW_FONT_SIZE = 150, 12
local GUIDE_CALLS = {"RegisterCallback", "HijackCrazyArrow", "ReleaseCrazyArrow", "CrazyArrowIsHijacked", "SetCrazyArrowDirection",
                     "SetCrazyArrowColor", "SetCrazyArrowTitle", "GetFormattedDistance"}

local Arrow = {}
addon.Pointer = Arrow

local watched, arrowUid, automaticUid, goalAtChange
local choice, choiceBefore, changeTime, letTomTomSelect
local guiding, pointMap, pointX, pointY
local iconMap, iconX, iconY
local freeArrow

local function arrowTargetChanged(uid)
    local wasCorpse = type(arrowUid) == "table" and arrowUid.corpse
    arrowUid, automaticUid, goalAtChange = uid, nil, Navigator.goal
    if changeTime ~= GetTime() then
        choiceBefore, changeTime = choice, GetTime()
    end
    if type(uid) ~= "table" then
        choice = wasCorpse and choice or nil
        letTomTomSelect = choice ~= nil
    elseif not uid.corpse then
        choice = uid.from ~= QUEST_OBJECTIVE and {uid = uid} or nil
    end
end

local function targetIsAutomatic()
    if changeTime == GetTime() then
        choice, automaticUid = choiceBefore, arrowUid
    end
end

local turnArrow

local function watch(tomtomAddon)
    if watched == tomtomAddon then
        return
    end
    watched = tomtomAddon
    if type(tomtomAddon.RegisterCallback) == "function" then
        tomtomAddon.RegisterCallback(Arrow, "ArrowTargetChanged", function(_, uid)
            arrowTargetChanged(uid)
        end)
        tomtomAddon.RegisterCallback(Arrow, "WaypointsReloaded", targetIsAutomatic)
    else
        hooksecurefunc(tomtomAddon, "SetCrazyArrow", function(_, uid)
            arrowTargetChanged(uid)
        end)
    end
    if type(tomtomAddon.SetClosestWaypoint) == "function" then
        hooksecurefunc(tomtomAddon, "SetClosestWaypoint", function(_, isCommand)
            if not isCommand then
                targetIsAutomatic()
            end
        end)
    end
    if type(tomtomAddon.HijackCrazyArrow) == "function" then
        hooksecurefunc(tomtomAddon, "HijackCrazyArrow", function(_, onUpdate)
            guiding = onUpdate == turnArrow
        end)
    end
end

local function watchedTomTom()
    local tomtomAddon = TomTom
    if type(tomtomAddon) == "table" and tomtomAddon.SetCrazyArrow and tomtomAddon.IsCrazyArrowEmpty then
        watch(tomtomAddon)
        return tomtomAddon
    end
end
watchedTomTom()

function Arrow.target()
    local tomtomAddon = watchedTomTom()
    if tomtomAddon and type(arrowUid) == "table" and not tomtomAddon:IsCrazyArrowEmpty() then
        return arrowUid
    end
end

function Arrow.choice()
    return watchedTomTom() and choice
end

function Arrow.chosen_by_tomtom(uid)
    return uid ~= nil and (uid == automaticUid or uid.from == QUEST_OBJECTIVE or uid.corpse == true)
end

local function guidableTomTom()
    local tomtomAddon = watchedTomTom()
    if not (tomtomAddon and C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("TomTom")) then
        return nil
    end
    for _, name in ipairs(GUIDE_CALLS) do
        if type(tomtomAddon[name]) ~= "function" then
            return nil
        end
    end
    return tomtomAddon
end

function Arrow.available()
    return guidableTomTom() ~= nil
end

local function isLeftOf(ax, ay, bx, by, x, y)
    return (bx - ax) * (y - ay) > (by - ay) * (x - ax)
end

local function bordersCrossed(map, ax, ay, bx, by)
    local most = 0
    for _, area in ipairs(BearingsInside and BearingsInside[map] or {}) do
        local last, count = #area - 1, 0
        for i = 5, #area, 2 do
            local cx, cy, dx, dy = area[last], area[last + 1], area[i], area[i + 1]
            if isLeftOf(ax, ay, bx, by, cx, cy) ~= isLeftOf(ax, ay, bx, by, dx, dy)
                    and isLeftOf(cx, cy, dx, dy, ax, ay) ~= isLeftOf(cx, cy, dx, dy, bx, by) then
                count = count + 1
            end
            last = i
        end
        most = math.max(most, count)
    end
    return most
end

local function wayCrossesInstance(line, i)
    local x, y = Navigator.position()
    if not (x and bordersCrossed(line.map, x, y, line.x[i], line.y[i]) > 1) then
        return false
    end
    for k = line.at + 1, i do
        if bordersCrossed(line.map, line.x[k - 1], line.y[k - 1], line.x[k], line.y[k]) > 0 then
            return false
        end
    end
    return true
end

local function nextTurnPoint()
    local line = Navigator.line
    if not (Navigator.goal and line and line.n and line.n >= 1 and line.at) then
        return nil
    end
    local i = math.min(line.at + 1, line.n)
    if wayCrossesInstance(line, i) then
        local x, y = Navigator.position()
        if bordersCrossed(line.map, x, y, line.px, line.py) > 1 then
            return nil
        end
        return line.map, line.px, line.py
    end
    while i < line.n and line.along and line.here and line.along[i] - line.here < MIN_POINT_AHEAD and not wayCrossesInstance(line, i + 1) do
        i = i + 1
    end
    return line.map, line.x[i], line.y[i]
end

local function directionTo(targetMap, targetX, targetY)
    local x, y, map = Navigator.position()
    local facing = GetPlayerFacing()
    if not (x and facing and map == targetMap) then
        return nil
    end
    local north, west = targetX - x, targetY - y
    return math.atan2(west, north) - facing, math.sqrt(north * north + west * west) / YD
end

local function showDirection()
    local angle, yards = directionTo(pointMap, pointX, pointY)
    if angle then
        watched:SetCrazyArrowDirection(angle)
        watched:SetCrazyArrowTitle(TITLE, watched:GetFormattedDistance(yards), "")
    end
end

function turnArrow()
    pcall(showDirection)
end

local function release(tomtomAddon)
    if guiding then
        guiding = false
        if tomtomAddon:CrazyArrowIsHijacked() then
            tomtomAddon:ReleaseCrazyArrow()
            local uid = Arrow.target()
            if uid then
                tomtomAddon:SetCrazyArrowTitle(uid.title or "Unknown waypoint", "", "")
            end
        end
    end
end

local function arrowSettings(tomtomAddon)
    local profile = tomtomAddon.profile
    return type(profile) == "table" and type(profile.arrow) == "table" and profile.arrow or {}
end

local function targetKeepsArrow(settings)
    local uid = Arrow.target()
    if not uid then
        return false
    elseif uid.corpse and settings.stickycorpse then
        return true
    end
    if not goalAtChange or not Navigator.goal or Arrow.chosen_by_tomtom(uid) then
        return false
    elseif addon.Attend.goal_is_at_waypoint(uid) then
        goalAtChange = nil
        return false
    elseif Navigator.goal.from and addon.Attend.is_tomtom_goal(goalAtChange) then
        goalAtChange = Navigator.goal
    end
    return goalAtChange == Navigator.goal
end

local function iconDirection()
    return iconMap and directionTo(iconMap, iconX, iconY)
end

local function placeFreeArrow()
    local frame, anchor = freeArrow.frame, addon.Shifter.keptAnchor("arrowAt")
    frame:ClearAllPoints()
    if not (anchor and pcall(frame.SetPoint, frame, anchor[1], UIParent, anchor[2], anchor[3], anchor[4])) then
        frame:ClearAllPoints()
        frame:SetPoint("TOP", UIParent, "TOP", 0, -FREE_ARROW_TOP_GAP)
    end
    addon.Shifter.keepOnScreen(frame)
end

local function showFreeArrowTooltip(frame)
    if GameTooltip then
        GameTooltip:SetOwner(frame, "ANCHOR_BOTTOM")
        GameTooltip:SetText(TITLE)
        local hint = addon.Prefs.get("arrowLocked") and "Right-click to unlock." or "Drag to move. Right-click to lock."
        GameTooltip:AddLine(hint, 1, 1, 1, true)
        GameTooltip:Show()
    end
end

local function endFreeArrowDrag(frame)
    if not freeArrow.moving then
        return
    end
    freeArrow.moving = nil
    frame:StopMovingOrSizing()
    local x, y = frame:GetCenter()
    local screenX, screenY = UIParent:GetCenter()
    if x and y and screenX and screenY then
        addon.Prefs.set("arrowAt", {"CENTER", "CENTER", x - screenX, y - screenY})
    end
    placeFreeArrow()
end

local function createFreeArrow()
    local frame = CreateFrame("Frame", nil, UIParent)
    frame:Hide()
    frame:SetSize(FREE_ARROW_SIZE, FREE_ARROW_SIZE)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    local texture = frame:CreateTexture(nil, "ARTWORK")
    texture:SetAllPoints(frame)
    texture:SetTexture(FREE_ARROW_TEXTURE)
    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetFont(STANDARD_TEXT_FONT, FREE_ARROW_FONT_SIZE, "OUTLINE")
    label:SetPoint("TOP", frame, "BOTTOM", 0, -2)
    frame:SetScript("OnDragStart", function(self)
        if not addon.Prefs.get("arrowLocked") then
            freeArrow.moving = true
            self:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", endFreeArrowDrag)
    frame:SetScript("OnHide", endFreeArrowDrag)
    frame:SetScript("OnMouseUp", function(self, mouseButton)
        if mouseButton == "RightButton" then
            addon.Prefs.set("arrowLocked", not addon.Prefs.get("arrowLocked"))
            if GameTooltip and GameTooltip:IsOwned(self) then
                showFreeArrowTooltip(self)
            end
        end
    end)
    frame:SetScript("OnEnter", showFreeArrowTooltip)
    frame:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    frame:RegisterEvent("DISPLAY_SIZE_CHANGED")
    frame:RegisterEvent("UI_SCALE_CHANGED")
    frame:SetScript("OnEvent", function()
        pcall(placeFreeArrow)
    end)
    freeArrow = {frame = frame, texture = texture, label = label}
    placeFreeArrow()
end

local function yardsToGoal()
    local line = Navigator.line
    if line and line.along and line.n and line.here and line.along[line.n] then
        return math.max(0, line.along[line.n] - line.here) / YD
    end
end

local function showFreeArrow(angle, color)
    if not freeArrow then
        createFreeArrow()
    end
    local frame, texture = freeArrow.frame, freeArrow.texture
    frame:SetShown(angle ~= nil)
    if not angle then
        return
    end
    if angle ~= freeArrow.angle then
        texture:SetRotation(angle)
        freeArrow.angle = angle
    end
    texture:SetVertexColor(color[1], color[2], color[3], 1)
    local yards = yardsToGoal()
    freeArrow.label:SetText(yards and string.format("%d yd", math.floor(yards + 0.5)) or "")
end

function Arrow.turn_icon()
    local ok, angle = pcall(iconDirection)
    angle = ok and angle or nil
    local color = addon.Prefs.get("colorWalk")
    local place = addon.Prefs.get("arrowPlace")
    addon.Amenities.point(place == "icon" and angle or nil, color)
    if freeArrow or place == "free" and angle then
        showFreeArrow(place == "free" and angle or nil, color)
    end
end

function Arrow.update()
    iconMap = nil
    local place = addon.Prefs.get("arrowPlace")
    if place == "free" or place == "icon" and addon.Prefs.get("panel") then
        iconMap, iconX, iconY = nextTurnPoint()
    end
    local tomtomAddon = guidableTomTom()
    if not tomtomAddon then
        return
    end
    pointMap = nil
    local settings = arrowSettings(tomtomAddon)
    if addon.Prefs.get("tomtom") and settings.enable ~= false and not targetKeepsArrow(settings) then
        pointMap, pointX, pointY = nextTurnPoint()
    end
    local ok, angle = pcall(directionTo, pointMap, pointX, pointY)
    if letTomTomSelect or not (pointMap and ok and angle) then
        letTomTomSelect = nil
        release(tomtomAddon)
    elseif not tomtomAddon:CrazyArrowIsHijacked() then
        tomtomAddon:HijackCrazyArrow(turnArrow)
        tomtomAddon:SetCrazyArrowColor(1, 1, 1, 1)
        turnArrow()
    end
end
