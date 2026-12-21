local _, addon = ...

local Status = {}
addon.Caption = Status

local FONT_SIZE = 12
local PADDING_ACROSS, PADDING_DOWN = 8, 5
local MINIMAP_GAP = 8
local TEXT_WIDTH_WITHOUT_MINIMAP = 200
local SMALLEST_TEXT_WIDTH = 60
local RIM_COLOR = {0.59, 0.51, 0.31}
local FILL_COLOR = {0, 0, 0, 0.75}
local EDIT_MODE_COLOR = {0.2, 0.6, 1, 0.3}
local EDIT_MODE_TEXT = "Bearings status"
local box, faultReported
local editModeOpen = false

local function optionValue(key)
    return addon.Prefs.get(key)
end

local function hasText()
    return optionValue("enabled") and (optionValue("text") or optionValue("eta"))
end

local function onScreenScale(length)
    local minimapScale, screenScale = Minimap:GetEffectiveScale(), UIParent:GetEffectiveScale()
    return length and minimapScale and screenScale and length * minimapScale / screenScale
end

local function roomUnderMinimap(frame)
    local bottom = onScreenScale(Minimap:GetBottom())
    return not bottom or bottom >= MINIMAP_GAP + frame:GetHeight()
end

local function textWidthLimit()
    local width = Minimap and onScreenScale(Minimap:GetWidth())
    if width and width > 0 then
        return math.max(SMALLEST_TEXT_WIDTH, width - 2 * PADDING_ACROSS)
    end
    return TEXT_WIDTH_WITHOUT_MINIMAP
end

local function placeAtMinimap(frame)
    if roomUnderMinimap(frame) then
        frame:SetPoint("TOP", Minimap, "BOTTOM", 0, -MINIMAP_GAP)
    else
        frame:SetPoint("BOTTOM", Minimap, "TOP", 0, MINIMAP_GAP)
    end
end

local function placeBox()
    local frame, anchor = box.frame, addon.Shifter.keptAnchor("statusAt")
    frame:ClearAllPoints()
    if not (anchor and pcall(frame.SetPoint, frame, anchor[1], UIParent, anchor[2], anchor[3], anchor[4])) then
        frame:ClearAllPoints()
        if not (Minimap and pcall(placeAtMinimap, frame)) then
            frame:ClearAllPoints()
            frame:SetPoint("TOP", UIParent, "TOP", 0, -240)
        end
    end
    addon.Shifter.keepOnScreen(frame)
end

local function movable()
    return editModeOpen or not optionValue("statusLocked")
end

local function placeUnlessMoving()
    if not box.moving and not addon.Shifter.unlockActive() then
        placeBox()
    end
end

local function fitText(text)
    local label = box.label
    label:SetWidth(0)
    label:SetText(text ~= "" and text or EDIT_MODE_TEXT)
    local fullWidth = label.GetUnboundedStringWidth and label:GetUnboundedStringWidth() or label:GetStringWidth()
    local width = math.ceil(math.min(fullWidth, textWidthLimit()))
    label:SetWidth(width)
    local height = math.ceil(label:GetStringHeight())
    label:SetText(text)
    box.frame:SetSize(width + 2 * PADDING_ACROSS, math.max(height, FONT_SIZE) + 2 * PADDING_DOWN)
end

local function applyState()
    local text = box.status
    if text == "" and editModeOpen and hasText() then
        text = EDIT_MODE_TEXT
    end
    if text == "" and box.moving then
        text = box.label:GetText() or ""
    end
    fitText(text)
    box.edge:SetShown(editModeOpen)
    if movable() then
        box.frame:RegisterForDrag("LeftButton")
    else
        box.frame:RegisterForDrag()
    end
    local wasShown = box.frame:IsShown()
    box.frame:SetShown(text ~= "")
    if text ~= "" and not wasShown then
        placeUnlessMoving()
    end
end

local function showTooltip(self)
    if GameTooltip then
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Bearings status")
        local hint = optionValue("statusLocked") and "Right-click to unlock." or "Drag to move. Right-click to lock."
        GameTooltip:AddLine(hint, 1, 1, 1, true)
        GameTooltip:Show()
    end
end

local function endDrag(frame)
    if not box.moving then
        return
    end
    box.moving = nil
    frame:StopMovingOrSizing()
    local left, bottom, width, height = frame:GetRect()
    local screenX, screenY = UIParent:GetCenter()
    if left and bottom and width and height and screenX and screenY then
        addon.Prefs.set("statusAt", {"TOP", "CENTER", left + width / 2 - screenX, bottom + height - screenY})
    end
    placeBox()
    applyState()
end

local function createBox()
    local frame = CreateFrame("Frame", nil, UIParent)
    frame:Hide()
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    local rim = frame:CreateTexture(nil, "BACKGROUND")
    rim:SetAllPoints(frame)
    rim:SetColorTexture(unpack(RIM_COLOR))
    local fill = frame:CreateTexture(nil, "BORDER")
    fill:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    fill:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
    fill:SetColorTexture(unpack(FILL_COLOR))
    local edge = frame:CreateTexture(nil, "ARTWORK")
    edge:SetAllPoints(frame)
    edge:SetColorTexture(unpack(EDIT_MODE_COLOR))
    edge:Hide()
    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetFont(STANDARD_TEXT_FONT, FONT_SIZE, "")
    label:SetShadowOffset(1, -1)
    label:SetShadowColor(0, 0, 0, 1)
    label:SetWordWrap(true)
    label:SetPoint("CENTER", frame, "CENTER", 0, 0)

    frame:SetScript("OnDragStart", function(self)
        if movable() then
            box.moving = true
            self:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", endDrag)
    frame:SetScript("OnHide", endDrag)
    frame:SetScript("OnMouseUp", function(self, mouseButton)
        if mouseButton == "RightButton" then
            addon.Prefs.set("statusLocked", not optionValue("statusLocked"))
            applyState()
            if GameTooltip and GameTooltip:IsOwned(self) then
                showTooltip(self)
            end
        end
    end)
    frame:SetScript("OnEnter", showTooltip)
    frame:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    frame:RegisterEvent("DISPLAY_SIZE_CHANGED")
    frame:RegisterEvent("UI_SCALE_CHANGED")
    frame:SetScript("OnEvent", function()
        pcall(placeBox)
    end)

    box = {frame = frame, label = label, edge = edge, status = ""}
    fitText("")
    placeBox()
    editModeOpen = addon.Shifter.watchEditMode(Status, function(open)
        editModeOpen = open
        pcall(function()
            placeUnlessMoving()
            applyState()
        end)
    end)
    pcall(addon.Shifter.unlockElement, Status, {
        key = "Bearings_Status",
        label = "Bearings status",
        order = 901,
        option = "statusAt",
        frame = function()
            return box and box.frame
        end,
        size = function()
            return box.frame:GetSize()
        end,
        hidden = function()
            return not hasText()
        end,
        anchor = function()
            return addon.Shifter.keptAnchor("statusAt")
        end,
        place = placeBox,
    })
end

function Status.update(text)
    if faultReported then
        return
    end
    if not box then
        local ok, fault = pcall(createBox)
        if not ok then
            if box then
                box.frame:Hide()
            end
            faultReported = true
            print("|cff66ccffXal's Bearings|r cannot show its status box: " .. tostring(fault))
            return
        end
    end
    if box.status ~= text or box.shownLocked ~= optionValue("statusLocked") or box.shownEditMode ~= editModeOpen then
        box.status, box.shownLocked, box.shownEditMode = text, optionValue("statusLocked"), editModeOpen
        applyState()
    end
end
