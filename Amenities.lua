local _, addon = ...
local Navigator = addon.Navigator

local Services = {}
addon.Amenities = Services

local SERVICE_KINDS = {
    {word = "repair", title = "Repair", name = "repair vendor", texture = "Interface\\Icons\\Ability_Repair"},
    {word = "inn", title = "Inn", name = "inn", texture = "Interface\\Icons\\INV_Misc_Rune_01"},
    {word = "flight", title = "Flight master", name = "flight master", texture = "Interface\\Icons\\Ability_Mount_Gryphon_01",
            hordeTexture = "Interface\\Icons\\Ability_Mount_Wyvern_01"},
    {word = "auction", title = "Auction house", name = "auction house", texture = "Interface\\Icons\\INV_Misc_Coin_01"},
    {word = "bank", title = "Bank", name = "bank", texture = "Interface\\Icons\\INV_Misc_Bag_10"},
    {word = "mailbox", title = "Mailbox", name = "mailbox", texture = "Interface\\Icons\\INV_Letter_15"},
    {word = "reagent", title = "Reagent vendor", name = "reagent vendor", texture = "Interface\\Icons\\INV_Misc_Dust_01",
            forClass = true, hiddenAtFirst = true},
}
local NUMBERS_PER_PLACE = 6
local NUMBERS_PER_ROW_OF_KIND = {inn = 7, class = 8, trade = 8, reagent = 7}
local NEUTRAL_STANDING = 4
local CLASS_ICON_TEXTURE = "Interface\\Icons\\ClassIcon_"
local ICON_BORDER_CROP = 0.08

local function professionTrainerKinds(kinds)
    local slots = {GetProfessions()}
    for slot = 1, table.maxn(slots) do
        if slots[slot] then
            local name, icon, rank, _, _, _, skillLine = GetProfessionInfo(slots[slot])
            if type(name) == "string" and type(skillLine) == "number" then
                kinds[#kinds + 1] = {word = (name:lower():gsub("%s", "")), title = name .. " trainer", name = name:lower() .. " trainer",
                        texture = icon, data = "trade", id = skillLine, reached = rank or 0}
            end
        end
    end
end

local function trainerKinds()
    local kinds = {}
    local className, classFile, classId = UnitClass("player")
    if type(className) == "string" and type(classFile) == "string" and type(classId) == "number" then
        kinds[1] = {word = "trainer", title = className .. " trainer", name = className:lower() .. " trainer",
                texture = CLASS_ICON_TEXTURE .. classFile, data = "class", id = classId, reached = UnitLevel("player") or 0}
    end
    if GetProfessions and GetProfessionInfo then
        pcall(professionTrainerKinds, kinds)
    end
    return kinds
end

local function playerClassBit()
    local _, _, classId = UnitClass("player")
    return type(classId) == "number" and bit.lshift(1, classId - 1) or 0
end

local function rowServesClass(classes, classBit)
    return type(classes) == "number" and bit.band(classes, classBit) ~= 0
end

local function classHasRows(word)
    local classBit = playerClassBit()
    for _, data in pairs(BearingsServices or {}) do
        local rows = data[word] or {}
        for i = 7, #rows, NUMBERS_PER_ROW_OF_KIND[word] do
            if rowServesClass(rows[i], classBit) then
                return true
            end
        end
    end
    return false
end

local function allKinds()
    local kinds = {}
    for _, kind in ipairs(SERVICE_KINDS) do
        if not kind.forClass or classHasRows(kind.word) then
            kinds[#kinds + 1] = kind
        end
    end
    local ok, trainers = pcall(trainerKinds)
    for _, kind in ipairs(ok and trainers or {}) do
        kinds[#kinds + 1] = kind
    end
    return kinds
end

function Services.kinds()
    return allKinds()
end

function Services.hidden(kind, hidden)
    if type(hidden) ~= "table" or hidden[kind.word] == nil then
        return kind.hiddenAtFirst == true
    end
    return hidden[kind.word] and true or false
end

local function shownKinds()
    local hidden, kinds = addon.Prefs.get("panelHidden"), {}
    for _, kind in ipairs(allKinds()) do
        if not Services.hidden(kind, hidden) then
            kinds[#kinds + 1] = kind
        end
    end
    return kinds
end

local function kindOfWord(word)
    for _, kind in ipairs(allKinds()) do
        if kind.word == word then
            return kind
        end
    end
end

function Services.has(word)
    return kindOfWord(word) ~= nil
end

local function factionServesPlayer(faction)
    if not faction or faction == 0 then
        return true
    end
    local ok, standing = pcall(function()
        if GetFactionInfoByID then
            local _, _, standingId = GetFactionInfoByID(faction)
            return standingId
        end
        local factionData = C_Reputation and C_Reputation.GetFactionDataByID and C_Reputation.GetFactionDataByID(faction)
        return factionData and factionData.reaction
    end)
    return not (ok and type(standing) == "number" and standing < NEUTRAL_STANDING)
end

local function placesOfKind(map, kind)
    local side = UnitFactionGroup and UnitFactionGroup("player")
    local sideBit = side == "Alliance" and 1 or side == "Horde" and 2 or 0
    local list = {}
    if kind.word == "flight" then
        local data = BearingsRides and BearingsRides[map]
        for _, row in pairs(data and data.nodes or {}) do
            if row[6] and (row[4] == 3 or row[4] == sideBit) then
                list[#list + 1] = {x = row[2], y = row[3], key = row[5], triangle = row[6]}
            end
        end
        return list
    end
    local data = BearingsServices and BearingsServices[map]
    local rows = data and data[kind.data or kind.word] or {}
    local width = NUMBERS_PER_ROW_OF_KIND[kind.data or kind.word] or NUMBERS_PER_PLACE
    local reachedList, classBit = {}, playerClassBit()
    for i = 1, #rows - width + 1, width do
        local serves = (rows[i + 2] == 3 or rows[i + 2] == sideBit) and (not kind.data or rows[i + 6] == kind.id)
                and (not kind.forClass or rowServesClass(rows[i + 6], classBit))
        if serves and factionServesPlayer(rows[i + 5]) then
            local place = {x = rows[i], y = rows[i + 1], key = rows[i + 3], triangle = rows[i + 4]}
            list[#list + 1] = place
            if kind.data and rows[i + 7] >= kind.reached then
                reachedList[#reachedList + 1] = place
            end
        end
    end
    return #reachedList > 0 and reachedList or list
end

function Services.go(word)
    if Navigator.tell_if_off() then
        return
    end
    local kind = kindOfWord(word)
    local _, _, map = Navigator.held_position()
    if not kind then
        return
    elseif not map then
        Navigator.when_placed(function()
            Services.go(word)
        end)
        print("|cff66ccffXal's Bearings|r has no position from the client now. It looks for the " .. kind.name .. " when it has one.")
        return
    end
    if kind.word ~= "flight" and not (BearingsServices and BearingsServices[map]) and BearingsRides and BearingsRides[map] then
        print("|cff66ccffXal's Bearings|r has no services in its map data: the data is of a build before them.")
        return
    end
    Navigator.nearest(placesOfKind(map, kind), kind.name, function()
        Services.go(word)
    end)
end

local ICON_SIZE, ICON_GAP, PANEL_PADDING, HANDLE_LENGTH = 26, 4, 4, 16
local PANEL_THICKNESS = ICON_SIZE + 2 * PANEL_PADDING
local CLOSED_HANDLE_INSET = PANEL_PADDING + ICON_SIZE / 2
local HANDLE_END_OF_DIRECTION = {left = "RIGHT", right = "LEFT", up = "BOTTOM", down = "TOP"}
local MINIMAP_CORNER_POINT = {RIGHT = "TOPRIGHT", LEFT = "TOPLEFT", BOTTOM = "BOTTOMRIGHT", TOP = "TOPRIGHT"}
local MINIMAP_GAP = 4
local OUTWARD = {RIGHT = {1, 0}, LEFT = {-1, 0}, TOP = {0, 1}, BOTTOM = {0, -1}}
local ARROW_TEX_COORDS = {
    RIGHT = {0, 0, 0, 1, 1, 0, 1, 1},
    LEFT = {1, 0, 1, 1, 0, 0, 0, 1},
    BOTTOM = {0, 1, 1, 1, 0, 0, 1, 0},
    TOP = {1, 0, 0, 0, 1, 1, 0, 1},
}
local ARROW_TEXTURE = "Interface\\ChatFrame\\ChatFrameExpandArrow"
local ADDON_ICON_TEXTURE = "Interface\\AddOns\\XalsBearings\\Crest"
local SPINNER_TEXTURE, SPINNER_SIZE = "Interface\\AddOns\\XalsBearings\\Whirl", 24
local POINTER_TEXTURE, POINTER_SIZE = "Interface\\AddOns\\XalsBearings\\Needle", 44
local GEAR_TEXTURE = "Interface\\Buttons\\UI-OptionsButton"
local LOCK_TEXTURE = "Interface\\LFGFrame\\UI-LFG-ICON-LOCK"
local CLEAR_TEXTURE = "Interface\\Buttons\\UI-GroupLoot-Pass-Up"
local CONTROL_SIZE, CONTROL_ICON_INSET = 16, 1
local CONTROL_CLICK_MARGIN = 2
local CONTROLS_LENGTH = 3 * CONTROL_SIZE + 2 * ICON_GAP
local DIVIDER_LENGTH, DIVIDER_ALPHA = 1, 0.22
local POWER_TEXTURE = "Interface\\AddOns\\XalsBearings\\Charge"
local POWER_ON_COLOR, POWER_OFF_COLOR = {0.45, 0.9, 0.45}, {0.95, 0.35, 0.3}
local TILE_BACKDROP_COLOR = {0.063, 0.09, 0.114}
local BADGE_HALO_TEXTURE = "Interface\\AddOns\\XalsBearings\\Bead"
local BADGE_SIZE, BADGE_HALO_SIZE, BADGE_CORNER_INSET = 14, 20, 4
local BADGE_CORNER = {RIGHT = "TOPRIGHT", LEFT = "TOPLEFT", TOP = "TOPRIGHT", BOTTOM = "BOTTOMRIGHT"}
local BADGE_BAR_INSET = 2
local panel, faultReported
local editModeOpen = false

local function optionValue(key)
    return addon.Prefs.get(key)
end

local function arrowOnIcon()
    return optionValue("arrowPlace") == "icon"
end

local function panelScale()
    local size = tonumber(optionValue("panelSize")) or 100
    return math.max(50, math.min(300, size)) / 100
end

local function keptAnchor()
    return addon.Shifter.keptAnchor("panelAt")
end

local function lineCounts()
    local services, trainers = 0, 0
    for _, kind in ipairs(panel and panel.kinds or {}) do
        if kind.data then
            trainers = trainers + 1
        else
            services = services + 1
        end
    end
    return services, trainers
end

local function hasTwoLines()
    local services, trainers = lineCounts()
    return services > 0 and trainers > 0
end

local function servicesLength()
    local slots = math.max(lineCounts())
    return slots > 0 and slots * (ICON_SIZE + ICON_GAP) + DIVIDER_LENGTH + ICON_GAP or 0
end

local function controlsLength()
    return hasTwoLines() and CONTROL_SIZE or CONTROLS_LENGTH
end

local function openHandleLength()
    return arrowOnIcon() and ICON_SIZE or HANDLE_LENGTH
end

local function panelLength()
    return 2 * PANEL_PADDING + servicesLength() + controlsLength() + ICON_GAP + openHandleLength()
end

local function openThickness()
    return hasTwoLines() and PANEL_THICKNESS + ICON_SIZE + ICON_GAP or PANEL_THICKNESS
end

local function frameSize()
    local direction = optionValue("panelOpens")
    if direction == "up" or direction == "down" then
        return openThickness(), panelLength()
    end
    return panelLength(), openThickness()
end

local function currentHandleEnd()
    local fixedEnd, anchor = HANDLE_END_OF_DIRECTION[optionValue("panelOpens")], keptAnchor()
    if fixedEnd then
        return fixedEnd
    elseif not anchor then
        return "RIGHT"
    elseif anchor[1] == "LEFT" or anchor[1] == "RIGHT" then
        return anchor[1]
    elseif OUTWARD[anchor[1]] and anchor[2] == "CENTER" then
        return anchor[3] > 0 and "RIGHT" or "LEFT"
    end
    local x, screenX = panel.frame:GetCenter(), UIParent:GetCenter()
    return x and screenX and x > screenX and "RIGHT" or "LEFT"
end

local function frameAnchor(handleEnd)
    local anchor = keptAnchor()
    local keptOutward = anchor and OUTWARD[anchor[1]]
    if not keptOutward or anchor[1] == handleEnd then
        return anchor
    end
    local outward = OUTWARD[handleEnd]
    return {handleEnd, anchor[2], anchor[3] + CLOSED_HANDLE_INSET * (outward[1] - keptOutward[1]),
            anchor[4] + CLOSED_HANDLE_INSET * (outward[2] - keptOutward[2])}
end

local function placeAtMinimap(frame, handleEnd)
    local point = MINIMAP_CORNER_POINT[handleEnd]
    local outward = OUTWARD[handleEnd]
    return Minimap and pcall(frame.SetPoint, frame, point, Minimap, "BOTTOMLEFT", -MINIMAP_GAP * outward[1],
            handleEnd == "BOTTOM" and 0 or -MINIMAP_GAP)
end

local function placeFrame()
    local handleEnd = currentHandleEnd()
    local frame, anchor = panel.frame, frameAnchor(handleEnd)
    frame:SetSize(frameSize())
    local scale = panelScale()
    frame:SetScale(scale)
    frame:ClearAllPoints()
    if not (anchor and pcall(frame.SetPoint, frame, anchor[1], UIParent, anchor[2], anchor[3] / scale, anchor[4] / scale)) then
        frame:ClearAllPoints()
        if not placeAtMinimap(frame, handleEnd) then
            frame:ClearAllPoints()
            frame:SetPoint("RIGHT", UIParent, "RIGHT", -240, 0)
        end
    end
    addon.Shifter.keepOnScreen(frame)
end

local function refreshIcons()
    local map
    if optionValue("enabled") then
        map = select(3, Navigator.held_position())
    end
    for i, kind in ipairs(panel.kinds) do
        local button = panel.icons[i]
        button.none = not (map and #placesOfKind(map, kind) > 0)
        button.icon:SetDesaturated(button.none)
        button:SetAlpha(button.none and 0.4 or 1)
    end
end

local function refreshGoalParts()
    local hasGoal = Navigator.goal ~= nil
    panel.clear.icon:SetDesaturated(not hasGoal)
    panel.clear:SetAlpha(hasGoal and 1 or 0.4)
    local _, texture = addon.Attend.source()
    panel.badge.icon:SetTexture(texture)
    panel.badge:SetShown(texture ~= nil)
end

local function refreshPower()
    local enabled = optionValue("enabled")
    panel.power.icon:SetVertexColor(unpack(enabled and POWER_ON_COLOR or POWER_OFF_COLOR))
    panel.mark:SetDesaturated(not enabled)
end

local function setInsetPoint(part, panelEnd, inset)
    local outward = OUTWARD[panelEnd]
    part:ClearAllPoints()
    part:SetPoint(panelEnd, panel.frame, panelEnd, -inset * outward[1], -inset * outward[2])
end

local function applyLayout()
    local bar, handle = panel.bar, panel.grip
    local open, locked = not optionValue("panelShut"), optionValue("panelLocked") and true or false
    local handleEnd = currentHandleEnd()
    local vertical = handleEnd == "TOP" or handleEnd == "BOTTOM"
    local firstEnd = vertical and "TOP" or "LEFT"
    panel.handleEnd = handleEnd

    local function setDraggable(part)
        if editModeOpen or not locked then
            part:RegisterForDrag("LeftButton")
        else
            part:RegisterForDrag()
        end
    end
    local function setRowSize(part, along, across)
        part:SetSize(vertical and across or along, vertical and along or across)
    end
    setDraggable(bar)
    setDraggable(handle)
    setInsetPoint(bar, handleEnd, 0)
    setRowSize(bar, open and panelLength() or PANEL_THICKNESS, open and openThickness() or PANEL_THICKNESS)
    setInsetPoint(handle, handleEnd, PANEL_PADDING)
    setRowSize(handle, open and openHandleLength() or ICON_SIZE, open and openThickness() - 2 * PANEL_PADDING or ICON_SIZE)
    local showsIcon = not open or arrowOnIcon()
    panel.arrow:SetShown(not showsIcon)
    panel.mark:SetShown(showsIcon)
    panel.rim:SetShown(showsIcon)
    panel.under:SetShown(showsIcon)
    panel.arrow:SetTexCoord(unpack(ARROW_TEX_COORDS[handleEnd]))
    local arrowShift = locked and 6 or 0
    panel.arrow:ClearAllPoints()
    panel.arrow:SetPoint("CENTER", handle, "CENTER", vertical and -arrowShift or 0, vertical and 0 or arrowShift)
    panel.lock:ClearAllPoints()
    if showsIcon then
        panel.lock:SetPoint("BOTTOMRIGHT", panel.rim, "BOTTOMRIGHT", 2, -2)
    else
        panel.lock:SetPoint("CENTER", handle, "CENTER", vertical and 6 or 0, vertical and 0 or -6)
    end
    local function setBarPoint(part, along, across)
        part:ClearAllPoints()
        part:SetPoint("TOPLEFT", panel.frame, "TOPLEFT", vertical and across or along, vertical and -along or -across)
    end
    local slotStep = ICON_SIZE + ICON_GAP
    local twoLines, afterServices = hasTwoLines(), PANEL_PADDING + servicesLength()
    local servicesAt, dividerAt, controlsAt = PANEL_PADDING, afterServices - ICON_GAP - DIVIDER_LENGTH, afterServices
    if handleEnd == firstEnd then
        controlsAt = PANEL_PADDING + openHandleLength() + ICON_GAP
        dividerAt = controlsAt + controlsLength() + ICON_GAP
        servicesAt = dividerAt + DIVIDER_LENGTH + ICON_GAP
    end
    local slotsUsed = {0, 0}
    for i, button in ipairs(panel.icons) do
        button:SetShown(open and i <= #panel.kinds)
        local line = twoLines and panel.kinds[i] and panel.kinds[i].data and 2 or 1
        setBarPoint(button, servicesAt + slotsUsed[line] * slotStep, PANEL_PADDING + (line - 1) * slotStep)
        slotsUsed[line] = slotsUsed[line] + 1
        setDraggable(button)
    end
    for i, button in ipairs({panel.clear, panel.gear, panel.power}) do
        local shift = (i - 1) * (CONTROL_SIZE + ICON_GAP)
        if twoLines then
            setBarPoint(button, controlsAt, PANEL_PADDING + shift)
        else
            setBarPoint(button, controlsAt + shift, (PANEL_THICKNESS - CONTROL_SIZE) / 2)
        end
        button:SetShown(open)
        setDraggable(button)
    end
    setBarPoint(panel.divider, dividerAt, PANEL_PADDING)
    setRowSize(panel.divider, DIVIDER_LENGTH, openThickness() - 2 * PANEL_PADDING)
    panel.divider:SetShown(open and #panel.kinds > 0)
    local badgeCorner = BADGE_CORNER[handleEnd]
    panel.badge:ClearAllPoints()
    if open then
        panel.badge:SetPoint("CENTER", bar, badgeCorner, badgeCorner == "TOPLEFT" and BADGE_BAR_INSET or -BADGE_BAR_INSET,
                badgeCorner == "BOTTOMRIGHT" and BADGE_BAR_INSET or -BADGE_BAR_INSET)
    else
        panel.badge:SetPoint("CENTER", handle, "TOPRIGHT", -BADGE_CORNER_INSET, -BADGE_CORNER_INSET)
    end
    panel.lock:SetShown(locked)
    panel.edge:SetShown(editModeOpen)
end

local function showTooltip(self, title, text)
    if GameTooltip then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title)
        GameTooltip:AddLine(text, 1, 1, 1, true)
        GameTooltip:Show()
    end
end
local function hideTooltip()
    if GameTooltip then
        GameTooltip:Hide()
    end
end
local function showHandleTooltip(self)
    local openHint = optionValue("panelShut") and "Click to open." or "Click to close."
    local lockHint = optionValue("panelLocked") and "Right-click to unlock." or "Drag to move. Right-click to lock."
    local source = addon.Attend.source()
    local state = not optionValue("enabled") and "Bearings is off.\n" or source and source .. ".\n" or ""
    showTooltip(self, "Bearings Wayfinder", state .. openHint .. "\n" .. lockHint)
end

local function startDrag()
    if editModeOpen or not optionValue("panelLocked") then
        panel.moving = true
        panel.frame:StartMoving()
    end
end
local function endDrag()
    if not panel.moving then
        return
    end
    panel.moving = nil
    local frame = panel.frame
    frame:StopMovingOrSizing()

    local left, bottom, width, height = frame:GetRect()
    local handleLeft, _, handleWidth = panel.grip:GetRect()
    local scale = panelScale()
    if left and bottom and width and height and handleLeft and handleWidth then
        left, bottom, width, height = left * scale, bottom * scale, width * scale, height * scale
        handleLeft, handleWidth = handleLeft * scale, handleWidth * scale
    end
    local screenX, screenY = UIParent:GetCenter()
    if left and bottom and width and height and handleLeft and handleWidth and screenX and screenY then
        local handleEnd = HANDLE_END_OF_DIRECTION[optionValue("panelOpens")]
        if not handleEnd then
            local handleRight = left + width / 2 > screenX
            if optionValue("panelShut") then
                handleRight = handleLeft + handleWidth / 2 > screenX
                left = handleRight and handleLeft + handleWidth + PANEL_PADDING * scale - width or handleLeft - PANEL_PADDING * scale
            end
            handleEnd = handleRight and "RIGHT" or "LEFT"
        end
        local outward = OUTWARD[handleEnd]
        addon.Prefs.set("panelAt", {handleEnd, "CENTER", left + width * (1 + outward[1]) / 2 - screenX,
                bottom + height * (1 + outward[2]) / 2 - screenY})
    end
    placeFrame()
    applyLayout()
end

local function createBarButton(bar, size)
    local button = CreateFrame("Button", nil, bar)
    button:SetSize(size, size)
    button:SetScript("OnDragStart", startDrag)
    button:SetScript("OnDragStop", endDrag)
    button:SetScript("OnLeave", hideTooltip)
    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    return button
end

local function createControlButton(bar, texture)
    local button = createBarButton(bar, CONTROL_SIZE)
    button:SetHitRectInsets(-CONTROL_CLICK_MARGIN, -CONTROL_CLICK_MARGIN, -CONTROL_CLICK_MARGIN, -CONTROL_CLICK_MARGIN)
    local backdrop = button:CreateTexture(nil, "BACKGROUND")
    backdrop:SetAllPoints(button)
    backdrop:SetColorTexture(unpack(TILE_BACKDROP_COLOR))
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetPoint("TOPLEFT", button, "TOPLEFT", CONTROL_ICON_INSET, -CONTROL_ICON_INSET)
    button.icon:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -CONTROL_ICON_INSET, CONTROL_ICON_INSET)
    button.icon:SetTexture(texture)
    return button
end

local function showPowerTooltip(self)
    if optionValue("enabled") then
        showTooltip(self, "Turn off Bearings", "Hides the routes and stops the work of Bearings.")
    else
        showTooltip(self, "Turn on Bearings", "Bearings is off.")
    end
end

local function createPowerButton(bar)
    local power = createControlButton(bar, POWER_TEXTURE)
    power:SetScript("OnClick", function(self)
        addon.Prefs.set("enabled", not optionValue("enabled"))
        if GameTooltip and GameTooltip:IsOwned(self) then
            showPowerTooltip(self)
        end
    end)
    power:SetScript("OnEnter", showPowerTooltip)
    return power
end

local function createKindButton()
    local button = createBarButton(panel.bar, ICON_SIZE)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints(button)
    icon:SetTexCoord(ICON_BORDER_CROP, 1 - ICON_BORDER_CROP, ICON_BORDER_CROP, 1 - ICON_BORDER_CROP)
    button.icon = icon
    button:SetScript("OnMouseDown", function()
        icon:SetVertexColor(0.6, 0.6, 0.6)
    end)
    button:SetScript("OnMouseUp", function()
        icon:SetVertexColor(1, 1, 1)
    end)
    button:SetScript("OnClick", function(self)
        Services.go(self.kind.word)
    end)
    button:SetScript("OnEnter", function(self)
        pcall(refreshIcons)
        local kind = self.kind
        showTooltip(self, kind.title, not optionValue("enabled") and "Bearings is off."
                or self.none and "No " .. kind.name .. " on this map." or "Route to the nearest " .. kind.name .. ".")
    end)
    return button
end

local function setKinds()
    local kinds = shownKinds()
    local changed = #kinds ~= #panel.kinds
    for i, kind in ipairs(kinds) do
        local button = panel.icons[i] or createKindButton()
        panel.icons[i] = button
        changed = changed or panel.kinds[i].word ~= kind.word
        button.kind = kind
        local horde = kind.hordeTexture and UnitFactionGroup and UnitFactionGroup("player") == "Horde"
        button.icon:SetTexture(horde and kind.hordeTexture or kind.texture)
    end
    panel.kinds = kinds
    return changed
end

local function registerUnlockElement()
    addon.Shifter.unlockElement(Services, {
        key = "Bearings_Services",
        label = "Bearings Wayfinder",
        order = 900,
        option = "panelAt",
        frame = function()
            return panel and panel.frame
        end,
        size = frameSize,
        hidden = function()
            return not (panel and optionValue("panel"))
        end,
        anchor = function()
            return panel and frameAnchor(currentHandleEnd()) or keptAnchor()
        end,
        place = function()
            placeFrame()
            applyLayout()
        end,
    })
end

local function createPanel()
    local frame = CreateFrame("Frame", nil, UIParent)
    frame:Hide()
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(false)
    local editHighlight = frame:CreateTexture(nil, "BACKGROUND")
    editHighlight:SetAllPoints(frame)
    editHighlight:SetColorTexture(0.2, 0.6, 1, 0.3)
    editHighlight:Hide()

    local bar = CreateFrame("Frame", nil, frame)
    bar:EnableMouse(true)
    bar:SetScript("OnDragStart", startDrag)
    bar:SetScript("OnDragStop", endDrag)
    local background = bar:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(bar)
    background:SetColorTexture(0, 0, 0, 0.6)
    local divider = bar:CreateTexture(nil, "ARTWORK")
    divider:SetColorTexture(1, 1, 1, DIVIDER_ALPHA)

    local handle = CreateFrame("Button", nil, bar)
    handle:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    handle:SetScript("OnDragStart", startDrag)
    handle:SetScript("OnDragStop", endDrag)
    handle:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    local arrow = handle:CreateTexture(nil, "ARTWORK")
    arrow:SetSize(12, 12)
    arrow:SetTexture(ARROW_TEXTURE)

    local rim = handle:CreateTexture(nil, "BACKGROUND")
    rim:SetSize(ICON_SIZE, ICON_SIZE)
    rim:SetPoint("CENTER", handle, "CENTER", 0, 0)
    rim:SetColorTexture(0.59, 0.51, 0.31)
    local iconBackdrop = handle:CreateTexture(nil, "BORDER")
    iconBackdrop:SetSize(ICON_SIZE - 2, ICON_SIZE - 2)
    iconBackdrop:SetPoint("CENTER", handle, "CENTER", 0, 0)
    iconBackdrop:SetColorTexture(unpack(TILE_BACKDROP_COLOR))
    local addonIcon = handle:CreateTexture(nil, "ARTWORK")
    addonIcon:SetSize(ICON_SIZE - 2, ICON_SIZE - 2)
    addonIcon:SetPoint("CENTER", handle, "CENTER", 0, 0)
    addonIcon:SetTexture(ADDON_ICON_TEXTURE)
    local lockIcon = handle:CreateTexture(nil, "OVERLAY")
    lockIcon:SetSize(12, 12)
    lockIcon:SetTexture(LOCK_TEXTURE)
    local spinner = handle:CreateTexture(nil, "OVERLAY")
    spinner:SetSize(SPINNER_SIZE, SPINNER_SIZE)
    spinner:SetPoint("CENTER", handle, "CENTER", 0, 0)
    spinner:SetTexture(SPINNER_TEXTURE)
    spinner:Hide()
    handle:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            addon.Prefs.set("panelLocked", not optionValue("panelLocked"))
        else
            addon.Prefs.set("panelShut", not optionValue("panelShut"))
        end
        if GameTooltip and GameTooltip:IsOwned(self) then
            showHandleTooltip(self)
        end
    end)
    handle:SetScript("OnEnter", showHandleTooltip)
    handle:SetScript("OnLeave", hideTooltip)

    local clear = createControlButton(bar, CLEAR_TEXTURE)
    clear:SetScript("OnClick", function()
        Navigator.clear_route()
    end)
    clear:SetScript("OnEnter", function(self)
        local source = addon.Attend.source()
        showTooltip(self, "Clear route", source and source .. ".\nClick to clear the route." or "No route now.")
    end)

    local badge = CreateFrame("Frame", nil, bar)
    badge:SetSize(BADGE_SIZE, BADGE_SIZE)
    badge:SetFrameLevel(bar:GetFrameLevel() + 5)
    badge:Hide()
    local badgeHalo = badge:CreateTexture(nil, "BACKGROUND")
    badgeHalo:SetSize(BADGE_HALO_SIZE, BADGE_HALO_SIZE)
    badgeHalo:SetPoint("CENTER", badge, "CENTER", 0, 0)
    badgeHalo:SetTexture(BADGE_HALO_TEXTURE)
    badgeHalo:SetVertexColor(0, 0, 0, 0.9)
    badge.icon = badge:CreateTexture(nil, "ARTWORK")
    badge.icon:SetAllPoints(badge)

    local pointerFrame = CreateFrame("Frame", nil, bar)
    pointerFrame:SetSize(POINTER_SIZE, POINTER_SIZE)
    pointerFrame:SetPoint("CENTER", handle, "CENTER", 0, 0)
    pointerFrame:SetFrameLevel(bar:GetFrameLevel() + 6)
    pointerFrame:EnableMouse(false)
    local pointer = pointerFrame:CreateTexture(nil, "OVERLAY")
    pointer:SetAllPoints(pointerFrame)
    pointer:SetTexture(POINTER_TEXTURE)
    pointer:Hide()

    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    frame:RegisterEvent("UPDATE_FACTION")
    frame:RegisterEvent("SKILL_LINES_CHANGED")
    frame:RegisterEvent("DISPLAY_SIZE_CHANGED")
    frame:RegisterEvent("UI_SCALE_CHANGED")
    frame:SetScript("OnEvent", function(self, event)
        if not self:IsShown() then
            return
        elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
            pcall(function()
                placeFrame()
                applyLayout()
            end)
        elseif event == "PLAYER_ENTERING_WORLD" or event == "SKILL_LINES_CHANGED" then
            pcall(function()
                if setKinds() then
                    placeFrame()
                    applyLayout()
                end
                refreshIcons()
            end)
        else
            pcall(refreshIcons)
        end
    end)

    local gear = createControlButton(bar, GEAR_TEXTURE)
    gear:SetScript("OnClick", function()
        addon.Prefs.open()
    end)
    gear:SetScript("OnEnter", function(self)
        showTooltip(self, "Options", "Opens the Bearings options.")
    end)

    panel = {frame = frame, bar = bar, grip = handle, arrow = arrow, mark = addonIcon, rim = rim, under = iconBackdrop, lock = lockIcon,
        spinner = spinner, pointer = pointer,
            edge = editHighlight, icons = {}, kinds = {}, gear = gear, clear = clear, badge = badge,
            power = createPowerButton(bar), divider = divider}
    setKinds()
    placeFrame()

    editModeOpen = addon.Shifter.watchEditMode(Services, function(open)
        editModeOpen = open
        if panel and panel.frame:IsShown() then
            applyLayout()
        end
    end)
    pcall(registerUnlockElement)
end

function Services.changed()
    local show = optionValue("panel") and true or false
    if show and not panel and not faultReported then
        local ok, fault = pcall(createPanel)
        if not ok then
            if panel then
                panel.frame:Hide()
                panel = nil
            end
            faultReported = true
            print("|cff66ccffXal's Bearings|r cannot show its Wayfinder: " .. tostring(fault))
        end
    end
    if panel then
        local ok, fault = pcall(function()
            local wasShown = panel.frame:IsShown()
            panel.frame:SetShown(show)
            if show then
                local kindsChanged = setKinds()
                if not wasShown or kindsChanged or panel.handleEnd ~= currentHandleEnd() or panel.shownArrow ~= arrowOnIcon() or panel.shownScale ~= panelScale() then
                    panel.shownArrow = arrowOnIcon()
                    panel.shownScale = panelScale()
                    placeFrame()
                end
                if not wasShown or kindsChanged or panel.shownEnabled ~= optionValue("enabled") then
                    panel.shownEnabled = optionValue("enabled")
                    refreshIcons()
                end
                refreshGoalParts()
                refreshPower()
                applyLayout()
            end
        end)
        if not ok and not faultReported then
            faultReported = true
            panel.frame:Hide()
            print("|cff66ccffXal's Bearings|r cannot show its Wayfinder: " .. tostring(fault))
        end
    end
end

function Services.busy(isBusy, angle, color)
    local spinner = panel and panel.spinner
    if not spinner then
        return
    end
    isBusy = isBusy and panel.mark:IsShown()
    spinner:SetShown(isBusy)
    if isBusy then
        spinner:SetRotation(angle)
        spinner:SetVertexColor(color[1], color[2], color[3], 1)
    end
end

function Services.point(angle, color)
    local pointer = panel and panel.pointer
    if not pointer then
        return
    end
    pointer:SetShown(angle ~= nil)
    if angle and angle ~= panel.pointerAngle then
        pointer:SetRotation(angle)
    end
    panel.pointerAngle = angle
    if angle then
        pointer:SetVertexColor(color[1], color[2], color[3], 1)
    end
end

function Services.goal_changed()
    if panel and panel.frame:IsShown() then
        refreshGoalParts()
    end
end
