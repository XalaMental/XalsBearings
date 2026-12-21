local addonName, addon = ...

local defaults = {
    enabled = true,
    world = true,
    minimap = true,
    text = true,
    eta = false,
    marks = true,
    arrowPlace = "icon",
    tomtom = true,
    updates = true,
    width = 100,
    colorWalk = {0.15, 0.85, 1.0},
    colorRide = {1.0, 0.62, 0.15},
    colorLater = {0.5, 0.47, 0.72},
    guides = true,
    steps = false,
    corpse = true,
    waypointMarker = true,
    panel = true,
    panelSize = 100,
    panelOpens = "left",
    panelHidden = {},
    avoidHigh = false,
    avoidHostile = true,
    roads = false,
    teleports = false,
    keys = "auto",
    updateSpeed = 0,
    speed = "auto",
    water = "auto",
    fall = "auto",
    aquatic = "auto",
}
local COLOR_KEYS = {"colorWalk", "colorRide", "colorLater"}

local CLICK_KEY_CHOICES = {
    {"auto", "Auto"},
    {"SHIFT", "Shift", false, true, false},
    {"ALT", "Alt", false, false, true},
    {"CTRL-SHIFT", "Ctrl + Shift", true, true, false},
    {"CTRL-ALT", "Ctrl + Alt", true, false, true},
    {"CTRL-ALT-SHIFT", "Ctrl + Alt + Shift", true, true, true},
    {"off", "Off"},
}
local AUTO_CLICK_KEYS = "SHIFT"
local MARKER_ADDONS = {"OpenMap", "TomTom", "ShortestPathForever"}
local SHIFT_CLICK_ADDONS = {worldMap = {"OpenMap", "ShortestPathForever"}, minimap = {"ShortestPathForever"}}

local SPEED_CHOICES = {
    {"auto", "Auto"},
    {"foot", "On foot"},
    {"mount", "Mount"},
    {"fast", "Fast mount"},
}

local AUTO_CHOICES = {
    {"auto", "Auto"},
    {"on", "On"},
    {"off", "Off"},
}

local ARROW_CHOICES = {
    {"off", "Off"},
    {"icon", "Bearings icon"},
    {"free", "Free"},
}

local PANEL_CHOICES = {
    {"off", "Off"},
    {"auto", "Auto"},
    {"up", "Opens up"},
    {"right", "Opens right"},
    {"down", "Opens down"},
    {"left", "Opens left"},
}

local CHARACTER_OPTIONS = {water = true, fall = true, aquatic = true, panelHidden = true}
local ALL_PANEL_ICONS_MASK = 65535
local PANEL_ON_DEFAULT_FORM = 1
local AUTO_CLICK_KEYS_FORM = 1
local PANEL_ICONS_BUTTON_TEXT = "Select icons"
local MENU_TEXT_END_PADDING = 8
local AUTO_UPDATE_SPEED = 0
local chosenUpdateStep = 3
local function characterSaved()
    if type(BearingsSaved) ~= "table" then
        BearingsSaved = {}
    end
    return BearingsSaved
end

local Options = {defaults = defaults, texts = {}}
addon.Prefs = Options

local function say(text)
    print("|cff66ccffXal's Bearings|r " .. text)
end

function Options.get(key)
    local saved = BearingsOptions
    if CHARACTER_OPTIONS[key] then
        saved = characterSaved()
    end
    if type(saved) == "table" and saved[key] ~= nil then
        if (key == "water" or key == "fall") and type(saved[key]) == "boolean" then
            saved[key] = saved[key] and "on" or "auto"
        end
        return saved[key]
    end
    return defaults[key]
end

local function redrawMaps()
    if addon.Navigator then
        addon.Navigator.apply_enabled()
    end
    if addon.Strokes then
        addon.Strokes.changed()
    end
    if addon.Amenities then
        addon.Amenities.changed()
    end
    if addon.Launch then
        addon.Launch.options_changed()
    end
end

local pageSettings, shownValues, pageRefreshIsWaiting = {}, {}, false
local refreshPage
function Options.set(key, value)
    if type(BearingsOptions) ~= "table" then
        BearingsOptions = {}
    end
    local saved = CHARACTER_OPTIONS[key] and characterSaved() or BearingsOptions
    saved[key] = value
    redrawMaps()
    if not pageRefreshIsWaiting then
        pageRefreshIsWaiting = true
        C_Timer.After(0, refreshPage)
    end
end

function Options.has_auto_update_speed()
    return Options.get("updateSpeed") == AUTO_UPDATE_SPEED
end

function Options.update_step()
    if not Options.has_auto_update_speed() then
        chosenUpdateStep = Options.get("updateSpeed")
    end
    return chosenUpdateStep
end

function Options.set_update_step(value)
    chosenUpdateStep = math.floor(value + 0.5)
    if not Options.has_auto_update_speed() and chosenUpdateStep ~= Options.get("updateSpeed") then
        Options.set("updateSpeed", chosenUpdateStep)
    end
end

function Options.set_auto_update_speed(isAuto)
    local step = Options.update_step()
    Options.set("updateSpeed", isAuto and AUTO_UPDATE_SPEED or step)
end

local function anyLoaded(names)
    if not (C_AddOns and C_AddOns.IsAddOnLoaded) then
        return false
    end
    for _, name in ipairs(names) do
        if C_AddOns.IsAddOnLoaded(name) then
            return true
        end
    end
    return false
end

local function clickOfOtherAddon(onWorldMap)
    if onWorldMap then
        return anyLoaded(SHIFT_CLICK_ADDONS.worldMap) or (Options.get("guides") and anyLoaded(MARKER_ADDONS))
    end
    return anyLoaded(SHIFT_CLICK_ADDONS.minimap)
end

local function choiceOf(keys)
    for _, choice in ipairs(CLICK_KEY_CHOICES) do
        if choice[1] == keys then
            return choice
        end
    end
end

local function clickKeysChoice(onWorldMap)
    local choice = choiceOf(Options.get("keys"))
    if not choice or choice[1] == "auto" then
        if clickOfOtherAddon(onWorldMap) then
            return nil
        end
        choice = choiceOf(AUTO_CLICK_KEYS)
    end
    return choice[3] ~= nil and choice or nil
end

function Options.held(onWorldMap)
    local wanted = clickKeysChoice(onWorldMap)
    return wanted ~= nil and (IsControlKeyDown() and true or false) == wanted[3] and (IsShiftKeyDown() and true or false) == wanted[4]
        and (IsAltKeyDown() and true or false) == wanted[5]
end

local function openMapKeepsPinClick()
    local settings = type(OpenMapDB) == "table" and OpenMapDB.worldmap
    if type(settings) ~= "table" or settings.enabled == false then
        return false
    end
    if settings.gamePin == true or settings.ctrlClickPin == false then
        return InCombatLockdown()
    end
    return settings.pinsFollowNew == false
end

function Options.held_on_entrance()
    if Options.get("keys") == "off" then
        return false
    end
    local onlyControlIsDown = IsControlKeyDown() and not IsShiftKeyDown() and not IsAltKeyDown()
    return onlyControlIsDown and Options.get("guides") and not openMapKeepsPinClick() or Options.held(true)
end

function Options.click_keys_text()
    local wanted = clickKeysChoice(true)
    return wanted and wanted[2]
end

function Options.click_sets_game_pin()
    local wanted = clickKeysChoice(true)
    return wanted ~= nil and wanted[3]
end

local function panelChoice()
    return Options.get("panel") and Options.get("panelOpens") or "off"
end

local function choosePanel(choice)
    if choice ~= "off" then
        Options.set("panelOpens", choice)
    end
    Options.set("panel", choice ~= "off")
end

local function panelIconsMask()
    local hidden, mask = Options.get("panelHidden"), 0
    for index, kind in ipairs(addon.Amenities.kinds()) do
        if not addon.Amenities.hidden(kind, hidden) then
            mask = bit.bor(mask, bit.lshift(1, index - 1))
        end
    end
    return mask
end

local function defaultPanelIconsMask()
    local mask = ALL_PANEL_ICONS_MASK
    for index, kind in ipairs(addon.Amenities.kinds()) do
        if kind.hiddenAtFirst then
            mask = bit.band(mask, bit.bnot(bit.lshift(1, index - 1)))
        end
    end
    return mask
end

local function copyOfHiddenServices()
    local hidden = {}
    local kept = Options.get("panelHidden")
    if type(kept) == "table" then
        for word, isHidden in pairs(kept) do
            hidden[word] = isHidden
        end
    end
    return hidden
end

function Options.set_service_shown(word, isShown)
    local hidden = copyOfHiddenServices()
    hidden[word] = not isShown
    Options.set("panelHidden", hidden)
end

local function choosePanelIcons(mask)
    local hidden = copyOfHiddenServices()
    for index, kind in ipairs(addon.Amenities.kinds()) do
        hidden[kind.word] = bit.band(mask, bit.lshift(1, index - 1)) == 0
    end
    Options.set("panelHidden", hidden)
end

local category

function Options.has_page()
    return category ~= nil
end

local function otherChangesWait()
    return SettingsPanel and SettingsPanel:IsShown() and SettingsPanel.ApplyButton and SettingsPanel.ApplyButton:IsShown()
end

local function pageIsShown()
    local shown = SettingsPanel and SettingsPanel:IsShown() and SettingsPanel:GetCurrentCategory()
    return shown and shown:GetID() == category:GetID()
end

function Options.open()
    if InCombatLockdown and InCombatLockdown() then
        say("cannot open its options in combat.")
        return false
    elseif category and Settings and Settings.OpenToCategory then
        if pageIsShown() then
            return true
        elseif otherChangesWait() then
            say("cannot open its options while a change in the game settings waits. Click Apply or close the settings first.")
            return false
        end
        Settings.OpenToCategory(category:GetID())
        return true
    end
    say("has no options page in this client.")
    return false
end

local secureDelegates = {}
local function secureDelegate(call)
    if type(CreateSecureDelegate) ~= "function" then
        return call
    end
    secureDelegates[call] = secureDelegates[call] or CreateSecureDelegate(call)
    return secureDelegates[call]
end

function refreshPage()
    pageRefreshIsWaiting = false
    if not (category and Settings.NotifyUpdate) then
        return
    end
    for variable, setting in pairs(pageSettings) do
        local value = setting:GetValue()
        if value ~= shownValues[variable] then
            shownValues[variable] = value
            secureDelegate(Settings.NotifyUpdate)(variable)
        end
    end
end

local function apartFromCaller(call)
    if type(GenerateClosure) == "function" and type(securecallfunction) == "function" then
        return secureDelegate(GenerateClosure)(securecallfunction, call)
    end
    return call
end

local function pickColor(key)
    local current = Options.get(key)
    local r, g, b = current[1], current[2], current[3]
    ColorPickerFrame:SetupColorPickerAndShow({
        r = r, g = g, b = b,
        hasOpacity = false,
        swatchFunc = function()
            local nr, ng, nb = ColorPickerFrame:GetColorRGB()
            Options.set(key, {nr, ng, nb})
        end,
        cancelFunc = function()
            Options.set(key, {r, g, b})
        end,
    })
end

local function buildPage()
    local saved = BearingsOptions
    category = Settings.RegisterVerticalLayoutCategory("Bearings")
    local function addRow(initializer)
        Settings.RegisterInitializer(category, initializer)
    end
    local function registerProxy(variable, ...)
        local setting = Settings.RegisterProxySetting(category, variable, ...)
        pageSettings[variable] = setting
        setting:SetValueChangedCallback(function(_, value)
            shownValues[variable] = value
        end)
        return setting
    end
    local function registerSetting(key, varType, label)
        local setting = Settings.RegisterAddOnSetting(category, "Bearings_" .. key, key, CHARACTER_OPTIONS[key] and characterSaved()
                or saved, varType, label, defaults[key])
        setting:SetValueChangedCallback(function(_, value)
            shownValues["Bearings_" .. key] = value
            redrawMaps()
        end)
        pageSettings["Bearings_" .. key] = setting
        return setting
    end
    local function addHeader(label)
        if type(CreateSettingsListSectionHeaderInitializer) == "function" then
            addRow(secureDelegate(CreateSettingsListSectionHeaderInitializer)(label))
        end
    end
    local function addCheckbox(key, label, tooltip)
        Options.texts[key] = {label, tooltip}
        addRow(secureDelegate(Settings.CreateCheckboxInitializer)(registerSetting(key, Settings.VarType.Boolean, label), nil, tooltip))
    end
    local function createSliderRow(setting, tooltip, low, high, step, textOfValue)
        local sliderOptions = secureDelegate(Settings.CreateSliderOptions)(low, high, step)
        secureDelegate(sliderOptions.SetLabelFormatter)(sliderOptions, MinimalSliderWithSteppersMixin.Label.Right,
                apartFromCaller(textOfValue))
        return secureDelegate(Settings.CreateSliderInitializer)(setting, sliderOptions, tooltip)
    end
    local function addButton(label, text, onClick, tooltip)
        addRow(secureDelegate(CreateSettingsButtonInitializer)(label, text, onClick, tooltip, true))
    end

    local function addDropdownOf(setting, choices, tooltip)
        local container = secureDelegate(Settings.CreateControlTextContainer)()
        for _, choice in ipairs(choices) do
            secureDelegate(container.Add)(container, choice[1], choice[2])
        end
        addRow(secureDelegate(Settings.CreateDropdownInitializer)(setting, apartFromCaller(function()
            return container:GetData()
        end), tooltip))
    end
    local function addDropdown(key, label, choices, tooltip)
        addDropdownOf(registerSetting(key, Settings.VarType.String, label), choices, tooltip)
    end

    addCheckbox("enabled", "Enable Bearings", "Off hides the routes and stops the work of Bearings.")

    addHeader("Line")
    addCheckbox("world", "Show on world map", "Shows the route on the world map.")
    addCheckbox("minimap", "Show on minimap", "Shows the route on the minimap.")
    addRow(createSliderRow(registerSetting("width", Settings.VarType.Number, "Line width"), "Sets the width of the line.",
            50, 250, 10, function(value)
        return value .. "%"
    end))
    addButton("Walk color", "Change", function()
        pickColor("colorWalk")
    end, "Sets the color of the route on foot.")
    addButton("Ride color", "Change", function()
        pickColor("colorRide")
    end, "Sets the color of flights and rides.")
    addButton("Next step color", "Change", function()
        pickColor("colorLater")
    end, "Sets the color of the next guide steps.")
    addButton("Colors", "Reset", function()
        for _, key in ipairs(COLOR_KEYS) do
            Options.set(key, {defaults[key][1], defaults[key][2], defaults[key][3]})
        end
    end, "Sets the three colors to their defaults.")
    addCheckbox("text", "Status text", "Shows a short status and the source of the goal on the maps.")
    addCheckbox("eta", "Time to goal", "Shows estimated time to reach destination.")
    addCheckbox("marks", "Route marks", "Icons for jumps, big drops, elevators, entrances and flights. The line is darker inside.")
    addDropdown("arrowPlace", "Direction arrow", ARROW_CHOICES, "Points along the route, on the Bearings icon or as an arrow you can drag.")
    if addon.Pointer and addon.Pointer.available() then
        addCheckbox("tomtom", "TomTom arrow", "Points the TomTom arrow along the route.")
    end
    addCheckbox("updates", "Update notice", "Tells you of a newer Bearings that your guild or group has, and sends them your version.")

    addHeader("Travel")
    addDropdown("speed", "Travel speed", SPEED_CHOICES, "Sets your speed for travel times (Auto: a mount from level 40).")
    addDropdown("water", "Walk on water", AUTO_CHOICES, "Crosses water at travel speed (Auto: on if this character knows a spell for it).")
    addDropdown("fall", "Slow fall", AUTO_CHOICES,
            "Takes falls up to 100 yd, so cast your slow fall first (Auto: on if this character knows one).")
    if UnitClass and select(2, UnitClass("player")) == "DRUID" then
        addDropdown("aquatic", "Aquatic form", AUTO_CHOICES, "Swims at the speed of Aquatic Form (Auto: on if this character knows it).")
    end

    addCheckbox("teleports", "Use teleports", "Includes your Hearthstone and teleport spells.")

    if addon.Wayfind and addon.Wayfind.avoid and BearingsAreas then
        addCheckbox("avoidHigh", "Avoid dangerous routes", "Don't route through areas 5+ levels above you.")
        addCheckbox("avoidHostile", "Avoid hostile areas", "Avoids enemy towns and camps.")
    end

    if addon.Highway and addon.Highway.available() then
        addCheckbox("roads", "Prefer roads", "Routes follow roads where that adds at most 25% travel time.")
    end

    local speedTooltip = "Use more CPU to get faster, more accurate routes. Auto aims for the highest quality achievable at 60FPS."
    local autoRow = secureDelegate(Settings.CreateCheckboxInitializer)(registerProxy("Bearings_autoUpdateSpeed",
            Settings.VarType.Boolean, "Auto CPU Usage", true, Options.has_auto_update_speed, Options.set_auto_update_speed), nil,
            speedTooltip)
    local stepRow = createSliderRow(registerProxy("Bearings_updateStep", Settings.VarType.Number, "CPU Usage",
            chosenUpdateStep, Options.update_step, Options.set_update_step), speedTooltip, 1, addon.Pacing.highest_step(), 1,
            addon.Pacing.step_name)
    secureDelegate(stepRow.SetParentInitializer)(stepRow, autoRow, apartFromCaller(function()
        return not Options.has_auto_update_speed()
    end))
    addRow(autoRow)
    addRow(stepRow)

    addHeader("Goal")
    addDropdown("keys", "Click keys", CLICK_KEY_CHOICES,
            "Hold these keys and click a map to set the goal (Auto: Shift, or the click of your map addon).")
    addCheckbox("guides", "Follow guides", "Guides like Rested XP or Polestar can create routes.")
    addCheckbox("steps", "Show next guide steps", "Shows the route to the next steps of a guide.")
    addCheckbox("corpse", "Route to body when dead", "Shows the route to your body.")
    addCheckbox("waypointMarker", "Waypoint UI marker", "Shows Waypoint UI's on-screen marker at your destination, when you have Waypoint UI.")
    addDropdownOf(registerProxy("Bearings_panel", Settings.VarType.String, "Wayfinder", "left",
            panelChoice, choosePanel), PANEL_CHOICES,
            "Shows icons for the route to the nearest inn, repair, flight master, auction house, bank or mailbox, "
                    .. "in a row that opens this way (Auto: to the middle of the screen).")
    addRow(createSliderRow(registerSetting("panelSize", Settings.VarType.Number, "Panel size"),
            "Makes the Wayfinder and its arrow bigger or smaller.", 50, 300, 10, function(value)
        return value .. "%"
    end))
    local iconsSetting = registerProxy("Bearings_panelIcons", Settings.VarType.Number, "Panel icons",
            defaultPanelIconsMask(), panelIconsMask, choosePanelIcons)
    local iconsRow = secureDelegate(Settings.CreateDropdownInitializer)(iconsSetting, apartFromCaller(function()
        local container = secureDelegate(Settings.CreateControlTextContainer)()
        for index, kind in ipairs(addon.Amenities.kinds()) do
            secureDelegate(container.AddCheckbox)(container, index, kind.title)
        end
        return container:GetData()
    end), "Chooses the icons of the Wayfinder.")
    local function padEndOfText(frame)
        frame.leftTexture1:SetPoint("LEFT", frame, "LEFT", 4, 0)
        frame.fontString:SetJustifyH("LEFT")
        frame.fontString:SetWidth(frame.fontString:GetWidth() + MENU_TEXT_END_PADDING)
    end
    secureDelegate(rawset)(iconsRow, "customMenuGenerator", apartFromCaller(function(_, rootDescription)
        rootDescription:SetGridMode(MenuConstants.VerticalGridDirection)
        for index, kind in ipairs(addon.Amenities.kinds()) do
            local flag = bit.lshift(1, index - 1)
            local item = rootDescription:CreateCheckbox(kind.title, function()
                return bit.band(iconsSetting:GetValue(), flag) ~= 0
            end, function()
                iconsSetting:SetValue(bit.bxor(iconsSetting:GetValue(), flag))
            end)
            item:AddInitializer(padEndOfText)
        end
    end))
    secureDelegate(rawset)(iconsRow, "getSelectionTextFunc", apartFromCaller(function()
        return PANEL_ICONS_BUTTON_TEXT
    end))
    addRow(iconsRow)

    addButton("Guided setup", "Open", function()
        addon.Launch.open()
    end, "Opens the guided setup.")

    if addon.Menu then
        addon.Menu.register()
    else
        Settings.RegisterAddOnCategory(category)
    end
    for variable, setting in pairs(pageSettings) do
        shownValues[variable] = setting:GetValue()
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:SetScript("OnEvent", function(_, _, loadedName)
    if loadedName ~= addonName then
        return
    end

    if type(BearingsOptions) ~= "table" then
        BearingsOptions = {}
    end

    if (tonumber(BearingsOptions.panelDefaultForm) or 0) < PANEL_ON_DEFAULT_FORM then
        BearingsOptions.panel = true
        BearingsOptions.panelDefaultForm = PANEL_ON_DEFAULT_FORM
    end
    if (tonumber(BearingsOptions.autoClickKeysForm) or 0) < AUTO_CLICK_KEYS_FORM then
        if BearingsOptions.keys == "CTRL-SHIFT" then
            BearingsOptions.keys = "auto"
        end
        BearingsOptions.autoClickKeysForm = AUTO_CLICK_KEYS_FORM
    end
    Options.get("water")
    Options.get("fall")
    for key, value in pairs(defaults) do
        local saved = CHARACTER_OPTIONS[key] and characterSaved() or BearingsOptions
        if saved[key] == nil or type(saved[key]) ~= type(value) then
            saved[key] = type(value) == "table" and {value[1], value[2], value[3]} or value
        end
    end
    if addon.Pacing.step_name(BearingsOptions.updateSpeed) == "Auto" then
        BearingsOptions.updateSpeed = AUTO_UPDATE_SPEED
    end
    local ok, fault = pcall(buildPage)
    if not ok then
        category = nil
        say("cannot show its options page: " .. tostring(fault))
    end
    redrawMaps()
end)

BINDING_NAME_BEARINGS_CLEAR = "Bearings: Clear goal"
BINDING_NAME_BEARINGS_PIN = "Bearings: Set goal at map pin"
BINDING_NAME_BEARINGS_CURSOR = "Bearings: Set goal at cursor"
BINDING_NAME_BEARINGS_LINE = "Bearings: Show or hide line"
function Bearings_Binding(command)
    if command == "line" then
        local show = not (Options.get("world") or Options.get("minimap"))
        Options.set("world", show)
        Options.set("minimap", show)
    elseif command == "cursor" then
        addon.Navigator.set_at_cursor()
    elseif SlashCmdList.BEARINGSROUTE then
        SlashCmdList.BEARINGSROUTE(command)
    end
end
