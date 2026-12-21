local _, addon = ...

local MapIcons = {}
addon.Emblems = MapIcons

local IS_RAID_OF_PICTURE = {dungeon = false, multipled = false, multiplem = false, raid = true, multipler = true}
local SHARED_PICTURE = "mnl4"

local function pictureOf(name)
    return type(name) == "string" and name:lower():match("([^/\\.]+)[^/\\]*$") or nil
end

local function isRaidOfTooltip(frame)
    if not GameTooltip:IsOwned(frame) then
        return nil
    end
    for i = 1, GameTooltip:NumLines() do
        local text = _G["GameTooltipTextLeft" .. i]:GetText()
        local firstPicture = text and pictureOf(text:match("|T([^:|]+)"))
        if firstPicture then
            return IS_RAID_OF_PICTURE[firstPicture]
        end
    end
end

local function isRaidOfIcon(frame)
    for _, region in ipairs({frame:GetRegions()}) do
        if region:IsObjectType("Texture") and region:IsShown() then
            local filePicture = pictureOf(region:GetTextureFilePath())
            local isRaid = IS_RAID_OF_PICTURE[pictureOf(region:GetAtlas()) or filePicture]
            if isRaid == nil and filePicture == SHARED_PICTURE then
                isRaid = isRaidOfTooltip(frame)
            end
            if isRaid ~= nil then
                return isRaid
            end
        end
    end
end

local function placeOfIcon(frame)
    if type(frame.GetMap) == "function" and type(frame.GetGlobalPosition) == "function" then
        local u, v = frame:GetGlobalPosition()
        return frame:GetMap():GetMapID(), u, v
    elseif type(frame.u) == "number" and type(frame.v) == "number" then
        return addon.Strokes.stitched_place(frame.u, frame.v)
    end
end

local function readEntrance(frame)
    if frame:IsForbidden() or not frame:IsVisible() then
        return nil
    end
    local isRaid = isRaidOfIcon(frame)
    if isRaid == nil then
        return nil
    end
    local uiMap, u, v = placeOfIcon(frame)
    return uiMap and u and v and {uiMap = uiMap, u = u, v = v, isRaid = isRaid} or nil
end

local function entranceOf(frame)
    local ok, entrance = pcall(readEntrance, frame)
    return ok and entrance or nil
end

local catcher, coveredIcon, coveredEntrance, isClicked

local function coveredIconStays()
    if isClicked and not IsMouseButtonDown("LeftButton") then
        return false
    end
    local ok, uiMap, u, v = pcall(placeOfIcon, coveredIcon)
    return ok and coveredIcon:IsVisible() and catcher:IsMouseOver() and uiMap == coveredEntrance.uiMap and u == coveredEntrance.u
            and v == coveredEntrance.v
end

local function iconUnderCursor()
    for _, frame in ipairs(GetMouseFoci and GetMouseFoci() or {}) do
        local entrance = entranceOf(frame)
        if entrance then
            return frame, entrance
        end
    end
end

function MapIcons.entrance_under_cursor()
    if coveredIcon and coveredIconStays() then
        isClicked = IsControlKeyDown()
        return coveredEntrance, true
    end
    local _, entrance = iconUnderCursor()
    return entrance, false
end

local function makeCatcher()
    catcher = CreateFrame("Frame", nil, UIParent)
    catcher:Hide()
    catcher:SetFrameStrata("TOOLTIP")
    catcher:EnableMouse(true)
    if catcher.SetPassThroughButtons then
        catcher:SetPassThroughButtons("RightButton", "MiddleButton", "Button4", "Button5")
    end
end

function MapIcons.cover(keysAreHeld)
    if not catcher then
        if InCombatLockdown() then
            return
        end
        makeCatcher()
    end
    if coveredIcon and not (keysAreHeld and coveredIconStays()) then
        coveredIcon, coveredEntrance, isClicked = nil, nil, nil
        catcher:Hide()
        catcher:ClearAllPoints()
        return
    end
    if not keysAreHeld or coveredIcon or IsMouseButtonDown("LeftButton") then
        return
    end
    coveredIcon, coveredEntrance = iconUnderCursor()
    if coveredIcon then
        catcher:SetAllPoints(coveredIcon)
        catcher:Show()
    end
end

local function readMinimapIcon()
    for _, frame in ipairs({Minimap:GetChildren()}) do
        if not frame:IsForbidden() and frame:IsVisible() and frame:IsMouseOver() then
            local isRaid = isRaidOfIcon(frame)
            if isRaid ~= nil then
                local x, y = frame:GetCenter()
                local scale = frame:GetEffectiveScale()
                return {x = x * scale, y = y * scale, isRaid = isRaid}
            end
        end
    end
end

function MapIcons.on_minimap()
    local ok, icon = pcall(readMinimapIcon)
    return ok and icon or nil
end
