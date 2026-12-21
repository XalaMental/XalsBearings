local _, addon = ...

local Setup = {}
addon.Launch = Setup

local WIDTH, HEIGHT, MARGIN = 460, 400, 22
local TEXT_LEFT = MARGIN + 26
local TITLE_LEFT, TITLE_TOP, HEADER_TOP = 70, -34, -74
local ROW_HEIGHT, LABEL_ROW_HEIGHT, CHECKBOX_SIZE = 49, 34, 26
local SERVICE_ROW_HEIGHT, SERVICE_COLUMNS = 26, 2
local BUTTON_WIDTH, BUTTON_HEIGHT, BUTTON_BOTTOM = 90, 22, 4
local AUTO_WIDTH, SLIDER_LEFT, SLIDER_WIDTH, SLIDER_HEIGHT = 64, 180, 188, 20
local DROPDOWN_WIDTH = 120
local OPEN_DELAY_SECONDS = 3
local SETUP_FORM = 1

local function goalText()
    local keys = addon.Prefs.click_keys_text()
    if keys then
        return keys .. " + click a map to set a goal"
    elseif addon.Prefs.get("guides") then
        return "Place a map pin to set a goal"
    end
    return "Type /bearings 45 60 to set a goal at those coordinates"
end

local TEXTS = {
    guides = {"Follow guides", "Guides like Rested XP or Polestar can create routes"},
    corpse = {"Route to body when dead"},
    updateSpeed = {"CPU Usage",
            "Use more CPU to get faster, more accurate routes. Auto aims for the highest quality achievable at 60FPS"},
    world = {"Show on world map"},
    minimap = {"Show on minimap"},
    arrowPlace = {"Direction arrow"},
    marks = {"Warn about jumps, falls, elevators, entrances, flights"},
    eta = {"Show estimated time to reach destination"},
    teleports = {"Use hearthstone, teleports, etc."},
    roads = {"Prefer roads"},
    avoidHigh = {"Avoid dangerous routes", "Don't route through areas 5+ levels above you"},
    avoidHostile = {"Avoid hostile areas"},
    panel = {"Wayfinder", "Buttons that route to the nearest of each service"},
}
local PAGES = {
    {title = "Routing", text = goalText, options = {"guides", "corpse", "updateSpeed"}},
    {title = "Maps", options = {"world", "minimap", "arrowPlace", "marks", "eta"}},
    {title = "Travel", options = {"teleports", "roads", "avoidHigh", "avoidHostile"}},
    {title = "Wayfinder", options = {"panel", "panelOpens", "services"}},
}
local DIRECTIONS = {{"auto", "Auto"}, {"up", "Up"}, {"right", "Right"}, {"down", "Down"}, {"left", "Left"}}
local ARROW_PLACES = {{"off", "Off"}, {"icon", "Bearings icon"}, {"free", "Free"}}

local window
local openAfterCombat = false

local function isDue()
    return (tonumber(BearingsOptions.setupForm) or 0) < SETUP_FORM
end

local function say(text)
    print("|cff66ccffXal's Bearings|r " .. text)
end

local function addText(parent, font, text, x, y, width)
    local label = parent:CreateFontString(nil, "OVERLAY", font)
    label:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    label:SetWidth(width)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(true)
    label:SetText(text)
    return label
end

local function createCheckbox(page, label, x, y, width)
    local box = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
    box:SetSize(CHECKBOX_SIZE, CHECKBOX_SIZE)
    box:SetPoint("TOPLEFT", page, "TOPLEFT", x - 4, y + 6)
    box.label = addText(page, "GameFontNormal", label, x + CHECKBOX_SIZE, y, width - CHECKBOX_SIZE)
    box:SetHitRectInsets(0, CHECKBOX_SIZE - width, 0, 0)
    return box
end

local function addCheckbox(page, key, y)
    local label, description = TEXTS[key][1], TEXTS[key][2]
    local width = WIDTH - 2 * MARGIN
    local box = createCheckbox(page, label, MARGIN, y, width)
    if description then
        addText(page, "GameFontHighlightSmall", description, TEXT_LEFT, y - 17, width - CHECKBOX_SIZE)
    end
    box:SetScript("OnClick", function(self)
        addon.Prefs.set(key, self:GetChecked() and true or false)
    end)
    return function()
        box:SetChecked(addon.Prefs.get(key))
    end, description and ROW_HEIGHT or LABEL_ROW_HEIGHT
end

local function addSpeed(page, key, y)
    local width, controlTop = WIDTH - MARGIN - TEXT_LEFT, y - 52
    addText(page, "GameFontNormal", TEXTS[key][1], TEXT_LEFT, y, width)
    addText(page, "GameFontHighlightSmall", TEXTS[key][2], TEXT_LEFT, y - 17, width)
    local auto = createCheckbox(page, "Auto", TEXT_LEFT, controlTop, AUTO_WIDTH)
    local slider = CreateFrame("Frame", nil, page, "MinimalSliderWithSteppersTemplate")
    slider:SetSize(SLIDER_WIDTH, SLIDER_HEIGHT)
    slider:SetPoint("TOPLEFT", page, "TOPLEFT", SLIDER_LEFT, controlTop + 4)
    slider.GetNarrationValueText = function()
        return addon.Pacing.step_name(addon.Prefs.update_step())
    end
    local highest = addon.Pacing.highest_step()
    slider:Init(addon.Prefs.update_step(), 1, highest, highest - 1, {
        [MinimalSliderWithSteppersMixin.Label.Left] = function()
            return addon.Pacing.step_name(1)
        end,
        [MinimalSliderWithSteppersMixin.Label.Right] = function()
            return addon.Pacing.step_name(highest)
        end,
    })
    slider:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, value)
        addon.Prefs.set_update_step(value)
    end, slider)
    local function refresh()
        local isAuto = addon.Prefs.has_auto_update_speed()
        auto:SetChecked(isAuto)
        slider:SetValue(addon.Prefs.update_step())
        slider:SetEnabled(not isAuto)
    end
    auto:SetScript("OnClick", function(self)
        addon.Prefs.set_auto_update_speed(self:GetChecked() and true or false)
    end)
    return refresh, 52 + SLIDER_HEIGHT
end

local function addServices(page, _, y)
    local boxes, columnWidth = {}, (WIDTH - 2 * MARGIN) / SERVICE_COLUMNS
    return function()
        local kinds = addon.Amenities.kinds()
        local hidden = addon.Prefs.get("panelHidden")
        for index = 1, math.max(#kinds, #boxes) do
            local kind, box = kinds[index], boxes[index]
            if not box then
                local column, row = (index - 1) % SERVICE_COLUMNS, math.floor((index - 1) / SERVICE_COLUMNS)
                box = createCheckbox(page, "", MARGIN + column * columnWidth, y - row * SERVICE_ROW_HEIGHT, columnWidth)
                box:SetScript("OnClick", function(self)
                    addon.Prefs.set_service_shown(self.word, self:GetChecked() and true or false)
                end)
                boxes[index] = box
            end
            box:SetShown(kind ~= nil)
            box.label:SetText(kind and kind.title or "")
            if kind then
                box.word = kind.word
                box:SetChecked(not addon.Amenities.hidden(kind, hidden))
            end
        end
    end, 0
end

local function addChoices(page, key, y, label, choices, left)
    addText(page, "GameFontNormal", label, left, y, WIDTH - 2 * MARGIN - left - DROPDOWN_WIDTH)
    local dropdown = CreateFrame("DropdownButton", nil, page, "WowStyle1DropdownTemplate")
    dropdown:SetWidth(DROPDOWN_WIDTH)
    dropdown:SetPoint("TOPRIGHT", page, "TOPRIGHT", -MARGIN, y + 6)
    dropdown:SetupMenu(function(_, rootDescription)
        for _, choice in ipairs(choices) do
            rootDescription:CreateRadio(choice[2], function()
                return addon.Prefs.get(key) == choice[1]
            end, function()
                addon.Prefs.set(key, choice[1])
            end)
        end
    end)
    return function()
        dropdown:GenerateMenu()
    end, LABEL_ROW_HEIGHT
end

local function addDirection(page, key, y)
    return addChoices(page, key, y, "Opening direction", DIRECTIONS, TEXT_LEFT)
end

local function addArrowPlace(page, key, y)
    return addChoices(page, key, y, TEXTS[key][1], ARROW_PLACES, TEXT_LEFT)
end

local CONTROLS = {updateSpeed = addSpeed, services = addServices, panelOpens = addDirection, arrowPlace = addArrowPlace}

local function isAvailable(key)
    return key == "panel" or CONTROLS[key] or addon.Prefs.texts[key]
end

local function createPage(frame, definition)
    local page = CreateFrame("Frame", nil, frame)
    page:SetAllPoints(frame)
    page:Hide()
    addText(page, "GameFontNormalLarge", definition.title, TITLE_LEFT, TITLE_TOP, WIDTH - TITLE_LEFT - 2 * MARGIN)
    local refreshers, y = {}, HEADER_TOP
    if definition.text then
        local intro = addText(page, "GameFontHighlight", "", MARGIN, y, WIDTH - 2 * MARGIN)
        refreshers[1] = function()
            intro:SetText(definition.text())
        end
        y = y - LABEL_ROW_HEIGHT
    end
    for _, key in ipairs(definition.options) do
        if isAvailable(key) then
            local refresh, height = (CONTROLS[key] or addCheckbox)(page, key, y)
            refreshers[#refreshers + 1] = refresh
            y = y - height
        end
    end
    return {frame = page, refresh = function()
        for _, refresh in ipairs(refreshers) do
            refresh()
        end
    end}
end

local function showPage(index)
    window.index = index
    for pageIndex, page in ipairs(window.pages) do
        page.frame:SetShown(pageIndex == index)
    end
    window.pages[index].refresh()
    window.progress:SetText(index .. " of " .. #PAGES)
    window.back:SetShown(index > 1)
    window.next:SetText(index < #PAGES and "Next" or "Done")
    window.skip:SetShown(index < #PAGES)
    window.allOptions:SetShown(index == #PAGES)
end

local refreshIsWaiting = false
function Setup.options_changed()
    if refreshIsWaiting or not (window and window.frame:IsShown()) then
        return
    end
    refreshIsWaiting = true
    C_Timer.After(0, function()
        refreshIsWaiting = false
        window.pages[window.index].refresh()
    end)
end

local function addButton(frame, text, point, x, onClick)
    local button = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    button:SetSize(BUTTON_WIDTH, BUTTON_HEIGHT)
    button:SetPoint(point, frame, point, x, BUTTON_BOTTOM)
    button:SetText(text)
    button:SetScript("OnClick", onClick)
    return button
end

local function createWindow()
    local frame = CreateFrame("Frame", nil, UIParent, "ButtonFrameTemplate")
    frame:Hide()
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
    frame:SetFrameStrata("DIALOG")
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetTitle("Bearings Setup")
    frame:SetPortraitToAsset("Interface\\AddOns\\XalsBearings\\Crest")
    frame.CloseButton:SetScript("OnClick", function()
        frame:Hide()
    end)
    local progress = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    progress:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -MARGIN, TITLE_TOP - 3)

    local created = {frame = frame, progress = progress, pages = {}}
    for index, definition in ipairs(PAGES) do
        created.pages[index] = createPage(frame, definition)
    end
    created.back = addButton(frame, "Back", "BOTTOMLEFT", 6, function()
        showPage(window.index - 1)
    end)
    created.skip = addButton(frame, "Skip", "BOTTOMRIGHT", -6 - BUTTON_WIDTH, function()
        frame:Hide()
    end)
    created.allOptions = addButton(frame, "All options", "BOTTOMRIGHT", -6 - BUTTON_WIDTH, function()
        if addon.Prefs.open() then
            frame:Hide()
        end
    end)
    created.next = addButton(frame, "Next", "BOTTOMRIGHT", -6, function()
        if window.index < #PAGES then
            showPage(window.index + 1)
        else
            frame:Hide()
        end
    end)
    frame:SetScript("OnHide", function(self)
        self:StopMovingOrSizing()
        if not self:IsShown() and isDue() then
            BearingsOptions.setupForm = SETUP_FORM
            say("Type /bearings for the options, or /bearings setup to open the setup again.")
        end
    end)
    window = created
end

function Setup.open()
    local ok, fault = pcall(function()
        if not window then
            createWindow()
        end
        showPage(1)
        window.frame:Show()
    end)
    if not ok then
        say("cannot open the setup. Type /bearings for the options. " .. tostring(fault))
    end
end

local function openWhenDue()
    if not isDue() or window or not addon.Prefs.has_page() or not addon.Prefs.get("enabled") then
        return
    end
    openAfterCombat = InCombatLockdown()
    if not openAfterCombat then
        Setup.open()
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        C_Timer.After(OPEN_DELAY_SECONDS, openWhenDue)
    elseif openAfterCombat then
        openWhenDue()
    end
end)
