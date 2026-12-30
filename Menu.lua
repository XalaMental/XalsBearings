-- Menu.lua
-- Xal's Bearings' own settings window. One painted picture runs behind the title bar and
-- the banner, a sidebar holds the pages, and every change applies straight away.
-- Our own file: a PathLab update never touches it.
local addonName, addon = ...

local Menu = {}
addon.Menu = Menu

local Prefs = addon.Prefs
local WINDOW = "XalsBearingsMenu"
local ROOT = "Interface\\AddOns\\" .. addonName .. "\\"
local ART = ROOT .. "Textures\\Menu\\"
local BODY, BOLD, TITLE = ROOT .. "Fonts\\Inter-Regular.ttf", ROOT .. "Fonts\\Inter-SemiBold.ttf", ROOT .. "Fonts\\Cinzel-Bold.ttf"
local DISCORD = "https://discord.gg/9SwrQDJeCe"

local WIN_W, SIDE_W, TOP_H = 700, 155, 86
local PAGE_W = WIN_W - SIDE_W
local ROW_W = PAGE_W - 32
local HERO_HOME, HERO_PAGE = TOP_H + 150, TOP_H + 84
local MIN_H = 620

local COLOR = {
    bg = "121214", side = "17171a", hi = "232327", row = "1b1b1f", field = "101012", line = "2b2b30",
    silver = "8b909e", text = "e4e2de", desc = "85848a", mark = "4a86d8", on = "4fae7b",
}

local window, scroll, search
local pages, tabs, rows = {}, {}, {}
local active, found = "Home", ""

local function RGB(name, alpha)
    local hex = COLOR[name] or name
    return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, alpha or 1
end

local function Fill(parent, color, layer, alpha)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND")
    t:SetColorTexture(RGB(color, alpha))
    return t
end

local function Fade(texture, direction, color, from, to)
    texture:SetColorTexture(1, 1, 1, 1)
    local r, g, b = RGB(color)
    texture:SetGradient(direction, CreateColor(r, g, b, from), CreateColor(r, g, b, to))
end

local function Edge(frame, color, size)
    local sides = {}
    for i, spec in ipairs({{"TOPLEFT", "TOPRIGHT"}, {"BOTTOMLEFT", "BOTTOMRIGHT"}, {"TOPLEFT", "BOTTOMLEFT"}, {"TOPRIGHT", "BOTTOMRIGHT"}}) do
        local t = Fill(frame, color, "BORDER")
        t:SetPoint(spec[1])
        t:SetPoint(spec[2])
        if i > 2 then t:SetWidth(size or 1) else t:SetHeight(size or 1) end
        sides[i] = t
    end
    return function(newColor, alpha)
        for _, t in ipairs(sides) do t:SetColorTexture(RGB(newColor, alpha)) end
    end
end

local function Words(parent, text, size, color, font)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    if not fs:SetFont(font or BODY, size, "") then
        fs:SetFont(STANDARD_TEXT_FONT, size, "")
    end
    fs:SetTextColor(RGB(color))
    fs:SetShadowOffset(1, -1)
    fs:SetShadowColor(0, 0, 0, 0.9)
    fs:SetText(text)
    return fs
end

local function RefreshAll()
    local page = pages[active]
    if not page then return end
    for _, refresh in ipairs(page.refreshers) do refresh() end
end

--------------------------------------------------------------------------------
-- Widgets. Each one goes under the last and tells the page how tall it is.
--------------------------------------------------------------------------------
local function Button(parent, label, onClick, width)
    local b = CreateFrame("Button", nil, parent)
    local face = b:CreateTexture(nil, "BACKGROUND")
    face:SetAllPoints()
    local paint = Edge(b, "silver")
    local fs = Words(b, label, 12, "text", BOLD)
    fs:SetPoint("CENTER", 0, 1)
    b:SetSize(width or math.max(56, math.ceil(fs:GetStringWidth()) + 28), 30)
    local glow = b:CreateTexture(nil, "HIGHLIGHT")
    glow:SetAllPoints()
    glow:SetColorTexture(1, 1, 1, 0.08)
    function b:SetSelected(selected)
        face:SetColorTexture(1, 1, 1, 1)
        if selected then
            face:SetGradient("VERTICAL", CreateColor(RGB("1b3166")), CreateColor(RGB("3d6db4")))
            paint("9fc0f0")
        else
            face:SetGradient("VERTICAL", CreateColor(RGB("1b1c22")), CreateColor(RGB("3a3d48")))
            paint("silver")
        end
    end
    b:SetSelected(false)
    b:SetScript("OnClick", onClick)
    return b
end

local function Place(page, frame, x, gap)
    page.y = page.y + (gap or 0)
    frame:SetPoint("TOPLEFT", page.frame, "TOPLEFT", x, -page.y)
    page.y = page.y + frame:GetHeight()
end

local function Heading(page, text)
    local holder = CreateFrame("Frame", nil, page.frame)
    holder:SetSize(ROW_W, 30)
    local word = Words(holder, text, 17, "text", TITLE)
    word:SetPoint("TOPLEFT", 3, 0)
    local rule = holder:CreateTexture(nil, "ARTWORK")
    rule:SetPoint("TOPLEFT", 10, -23)
    rule:SetSize(180, 1)
    Fade(rule, "HORIZONTAL", "9aa3b8", 1, 0)
    local gem = Fill(holder, "mark", "OVERLAY")
    gem:SetSize(6, 6)
    gem:SetPoint("CENTER", holder, "TOPLEFT", 6, -23)
    gem:SetRotation(math.pi / 4)
    Place(page, holder, 16, 16)
end

local function Switch(page, label, desc, get, set)
    local row = CreateFrame("Button", nil, page.frame)
    local back = Fill(row, "row")
    back:SetAllPoints()
    back:Hide()
    local ring = CreateFrame("Frame", nil, row)
    ring:SetAllPoints()
    Edge(ring, "mark")
    ring:Hide()

    local box = CreateFrame("Frame", nil, row)
    box:SetSize(18, 18)
    box:SetPoint("TOPLEFT", 7, -6)
    local face = box:CreateTexture(nil, "BACKGROUND")
    face:SetAllPoints()
    local paint = Edge(box, "silver")
    local tick = box:CreateTexture(nil, "OVERLAY")
    tick:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    tick:SetDesaturated(true)
    tick:SetPoint("CENTER", 1, 0)
    tick:SetSize(24, 24)

    local name = Words(row, label, 14, "text")
    name:SetPoint("TOPLEFT", 36, -8)
    local state = Words(row, "", 12, "desc")
    state:SetPoint("TOPRIGHT", -8, -9)

    local height = 30
    if desc then
        local text = Words(row, "", 12, "desc")
        text:SetPoint("TOPLEFT", 36, -28)
        text:SetWidth(ROW_W - 80)
        text:SetJustifyH("LEFT")
        text:SetWordWrap(true)
        text:SetSpacing(3)
        text:SetText(desc)
        height = 36 + math.ceil(text:GetStringHeight())
    end
    row:SetSize(ROW_W, height)

    local function refresh()
        local on = get() and true or false
        face:SetColorTexture(RGB(on and "2f8a5a" or "field"))
        paint(on and "b5e8cb" or "silver")
        tick:SetShown(on)
        state:SetText(on and "On" or "Off")
        state:SetTextColor(RGB(on and "on" or "desc"))
    end
    row:SetScript("OnEnter", function() back:Show() end)
    row:SetScript("OnLeave", function() if not ring:IsShown() then back:Hide() end end)
    row:SetScript("OnClick", function()
        set(not get())
        RefreshAll()
    end)
    page.refreshers[#page.refreshers + 1] = refresh
    rows[#rows + 1] = {label = label:lower(), mark = function(on) ring:SetShown(on) back:SetShown(on) end}
    Place(page, row, 16, 4)
end

local function Label(page, label, desc)
    local holder = CreateFrame("Frame", nil, page.frame)
    local name = Words(holder, label, 14, "text")
    name:SetPoint("TOPLEFT", 36, 0)
    local height = 18
    if desc then
        local text = Words(holder, "", 12, "desc")
        text:SetPoint("TOPLEFT", 36, -20)
        text:SetWidth(ROW_W - 60)
        text:SetJustifyH("LEFT")
        text:SetWordWrap(true)
        text:SetSpacing(3)
        text:SetText(desc)
        height = 22 + math.ceil(text:GetStringHeight())
    end
    holder:SetSize(ROW_W, height)
    Place(page, holder, 16, 12)
end

local function Choices(page, label, desc, choices, get, set)
    Label(page, label, desc)
    local holder = CreateFrame("Frame", nil, page.frame)
    local x, y, buttons = 0, 0, {}
    for _, choice in ipairs(choices) do
        local value = choice[1]
        local b = Button(holder, choice[2], function()
            set(value)
            RefreshAll()
        end)
        if x > 0 and x + b:GetWidth() > ROW_W - 44 then
            x, y = 0, y + 38
        end
        b:SetPoint("TOPLEFT", x, -y)
        x = x + b:GetWidth() + 8
        buttons[value] = b
    end
    holder:SetSize(ROW_W - 36, y + 30)
    page.refreshers[#page.refreshers + 1] = function()
        local current = get()
        for value, b in pairs(buttons) do b:SetSelected(value == current) end
    end
    Place(page, holder, 52, 8)
end

local function Slide(page, label, desc, low, high, step, textOf, get, set, enabled)
    Label(page, label, desc)
    local holder = CreateFrame("Frame", nil, page.frame)
    holder:SetSize(ROW_W - 36, 20)
    local slider = CreateFrame("Slider", nil, holder)
    slider:SetOrientation("HORIZONTAL")
    slider:SetPoint("LEFT", 0, 0)
    slider:SetSize(ROW_W - 140, 18)
    local track = Fill(slider, "line")
    track:SetPoint("LEFT")
    track:SetPoint("RIGHT")
    track:SetHeight(6)
    local thumb = Fill(slider, "9fc0f0", "ARTWORK")
    thumb:SetSize(10, 18)
    slider:SetThumbTexture(thumb)
    local done = Fill(slider, "mark", "BORDER")
    done:SetPoint("LEFT", track, "LEFT")
    done:SetPoint("RIGHT", thumb, "CENTER")
    done:SetHeight(6)
    slider:SetMinMaxValues(low, high)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)
    local value = Words(holder, "", 13, "text")
    value:SetPoint("LEFT", slider, "RIGHT", 14, 0)

    local setting = false
    slider:SetScript("OnValueChanged", function(_, raw)
        local v = math.floor(raw / step + 0.5) * step
        value:SetText(textOf(v))
        if not setting and v ~= get() then set(v) end
    end)
    page.refreshers[#page.refreshers + 1] = function()
        setting = true
        slider:SetValue(get())
        value:SetText(textOf(get()))
        setting = false
        local on = not enabled or enabled()
        slider:EnableMouse(on and true or false)
        holder:SetAlpha(on and 1 or 0.4)
    end
    Place(page, holder, 52, 8)
end

local function Swatches(page)
    Label(page, "Colors")
    local holder = CreateFrame("Frame", nil, page.frame)
    holder:SetSize(ROW_W - 36, 30)
    local x = 0
    for _, spec in ipairs({{"colorWalk", "Walk"}, {"colorRide", "Ride"}, {"colorLater", "Next steps"}}) do
        local key = spec[1]
        local b = CreateFrame("Button", nil, holder)
        b:SetSize(26, 26)
        b:SetPoint("LEFT", x, 0)
        local face = b:CreateTexture(nil, "ARTWORK")
        face:SetAllPoints()
        Edge(b, "silver")
        local name = Words(holder, spec[2], 12, "desc")
        name:SetPoint("LEFT", b, "RIGHT", 7, 0)
        x = x + 26 + 7 + math.ceil(name:GetStringWidth()) + 18
        b:SetScript("OnClick", function()
            local current = Prefs.get(key)
            local r, g, bl = current[1], current[2], current[3]
            ColorPickerFrame:SetupColorPickerAndShow({
                r = r, g = g, b = bl,
                hasOpacity = false,
                swatchFunc = function()
                    local nr, ng, nb = ColorPickerFrame:GetColorRGB()
                    Prefs.set(key, {nr, ng, nb})
                    RefreshAll()
                end,
                cancelFunc = function()
                    Prefs.set(key, {r, g, bl})
                    RefreshAll()
                end,
            })
        end)
        page.refreshers[#page.refreshers + 1] = function()
            local c = Prefs.get(key)
            face:SetColorTexture(c[1], c[2], c[3], 1)
        end
    end
    local reset = Button(holder, "Reset", function()
        Prefs.set("colorWalk", {0.15, 0.85, 1.0})
        Prefs.set("colorRide", {1.0, 0.62, 0.15})
        Prefs.set("colorLater", {0.5, 0.47, 0.72})
        RefreshAll()
    end)
    reset:SetPoint("RIGHT", -8, 0)
    Place(page, holder, 52, 8)
end

--------------------------------------------------------------------------------
-- The pages
--------------------------------------------------------------------------------
-- a switch for a plain on/off setting
local function Flag(page, key, label, desc)
    local function get() return Prefs.get(key) end
    Switch(page, label, desc, get, function(on) Prefs.set(key, on) end)
    page.counted[#page.counted + 1] = get
end

local function Pick(page, key, label, choices, desc)
    Choices(page, label, desc, choices, function() return Prefs.get(key) end, function(v) Prefs.set(key, v) end)
end

local ARROWS = {{"off", "Off"}, {"icon", "Bearings icon"}, {"free", "Free"}}
local SPEEDS = {{"auto", "Auto"}, {"foot", "On foot"}, {"mount", "Mount"}, {"fast", "Fast mount"}}
local AUTO = {{"auto", "Auto"}, {"on", "On"}, {"off", "Off"}}
local KEYS = {{"auto", "Auto"}, {"SHIFT", "Shift"}, {"ALT", "Alt"}, {"CTRL-SHIFT", "Ctrl + Shift"}, {"CTRL-ALT", "Ctrl + Alt"},
    {"CTRL-ALT-SHIFT", "Ctrl + Alt + Shift"}, {"off", "Off"}}
local OPENS = {{"off", "Off"}, {"auto", "Auto"}, {"up", "Up"}, {"right", "Right"}, {"down", "Down"}, {"left", "Left"}}

local function percent(v) return v .. "%" end

local SECTIONS = {
    {name = "Home", icon = "IconHome"},
    {name = "Maps", icon = "IconMaps", sub = "How the route looks on your maps.", card = "Line\nColors\nMarks\nArrow",
        words = "line width color colour world map minimap status text time marks arrow tomtom",
        build = function(page)
            Heading(page, "Line")
            Flag(page, "world", "Show on world map")
            Flag(page, "minimap", "Show on minimap")
            Slide(page, "Line width", nil, 50, 250, 10, percent,
                function() return Prefs.get("width") end, function(v) Prefs.set("width", v) end)
            Swatches(page)
            Heading(page, "Extras")
            Flag(page, "text", "Status text", "A short status and where the goal came from, on the maps.")
            Flag(page, "eta", "Time to goal", "Shows the estimated time to reach the goal.")
            Flag(page, "marks", "Route marks", "Icons for jumps, big drops, elevators, entrances and flights.")
            Pick(page, "arrowPlace", "Direction arrow", ARROWS, "Points along the route, on the Bearings icon or as an arrow you can drag.")
            if addon.Pointer and addon.Pointer.available() then
                Flag(page, "tomtom", "TomTom arrow", "Points the TomTom arrow along the route.")
            end
        end},
    {name = "Travel", icon = "IconTravel", sub = "How your character gets there.", card = "Speed\nTeleports\nRoads\nSafety",
        words = "speed foot mount water slow fall aquatic teleports roads dangerous hostile cpu",
        build = function(page)
            Heading(page, "Speed")
            Pick(page, "speed", "Travel speed", SPEEDS, "Auto counts a mount from level 40.")
            Pick(page, "water", "Walk on water", AUTO)
            Pick(page, "fall", "Slow fall", AUTO, "Takes falls up to 100 yd, so cast your slow fall first.")
            if UnitClass and select(2, UnitClass("player")) == "DRUID" then
                Pick(page, "aquatic", "Aquatic form", AUTO)
            end
            Heading(page, "Routes")
            Flag(page, "teleports", "Use teleports", "Includes your Hearthstone and teleport spells.")
            if addon.Highway and addon.Highway.available() then
                Flag(page, "roads", "Prefer roads", "Routes follow roads where that adds at most 25% travel time.")
            end
            if addon.Wayfind and addon.Wayfind.avoid and BearingsAreas then
                Flag(page, "avoidHigh", "Avoid dangerous routes", "Don't route through areas 5+ levels above you.")
                Flag(page, "avoidHostile", "Avoid hostile areas", "Avoids enemy towns and camps.")
            end
            Heading(page, "Work")
            Switch(page, "Auto CPU usage", "Aims for the best routes you can get at 60 FPS.",
                Prefs.has_auto_update_speed, Prefs.set_auto_update_speed)
            Slide(page, "CPU usage", "Use more CPU to get faster, more accurate routes.", 1, addon.Pacing.highest_step(), 1,
                addon.Pacing.step_name, Prefs.update_step, Prefs.set_update_step,
                function() return not Prefs.has_auto_update_speed() end)
        end},
    {name = "Goals", icon = "IconGoals", sub = "What starts a route, and what shows it.", card = "Click keys\nGuides\nMarker\nUpdates",
        words = "click keys guides polestar rested steps corpse body waypoint ui marker update notice",
        build = function(page)
            Heading(page, "Setting a goal")
            Pick(page, "keys", "Click keys", KEYS, "Hold these and click a map to set the goal.")
            Flag(page, "guides", "Follow guides", "Guides like Rested XP or Polestar can create routes.")
            Flag(page, "steps", "Show next guide steps", "Shows the route to the next steps of a guide.")
            Flag(page, "corpse", "Route to body when dead")
            Heading(page, "On screen")
            Flag(page, "waypointMarker", "Waypoint UI marker", "Shows Waypoint UI's marker at your destination, when you have Waypoint UI.")
            Flag(page, "updates", "Update notice", "Tells you of a newer Bearings that your guild or group has, and sends them your version.")
        end},
    {name = "Wayfinder", icon = "IconPanel", sub = "The box of icons: inn, repair, flights and more.", card = "Inn\nRepair\nFlights\nSize",
        words = "wayfinder services panel inn repair flight auction bank mailbox trainer size icons",
        build = function(page)
            Heading(page, "Wayfinder")
            Choices(page, "Opens", "Which way the row of icons opens. Auto opens to the middle of the screen.", OPENS,
                function() return Prefs.get("panel") and Prefs.get("panelOpens") or "off" end,
                function(v)
                    if v ~= "off" then Prefs.set("panelOpens", v) end
                    Prefs.set("panel", v ~= "off")
                end)
            Slide(page, "Panel size", "Makes the Wayfinder and its arrow bigger or smaller.", 50, 300, 10, percent,
                function() return Prefs.get("panelSize") end, function(v) Prefs.set("panelSize", v) end)
            local kinds = addon.Amenities.kinds()
            if #kinds > 0 then Heading(page, "Icons") end
            for _, kind in ipairs(kinds) do
                local function get() return not addon.Amenities.hidden(kind, Prefs.get("panelHidden")) end
                Switch(page, kind.title, nil, get, function(on) Prefs.set_service_shown(kind.word, on) end)
                page.counted[#page.counted + 1] = get
            end
        end},
    {name = "Flights", icon = "IconFlights", unit = "learned", sub = "The flight masters you have learned, and the ones still to find.",
        card = "Learned\nNot yet\nRoute\nReminder",
        words = "flights flight masters collection learned unlearned route reminder zone taxi",
        build = function(page)
            local Flights = addon.Flights
            Heading(page, "Collection")
            Switch(page, "Reminder", "Once a day in each zone, asks if you want a route to the flight masters you have not learned there.",
                function() return Flights.enabled() end, function(on) Flights.set_enabled(on) end)
            local summary = CreateFrame("Frame", nil, page.frame)
            summary:SetSize(ROW_W, 22)
            local total = Words(summary, "", 13, "text", BOLD)
            total:SetPoint("TOPLEFT", 36, -2)
            page.refreshers[#page.refreshers + 1] = function()
                local learned, all = Flights.zone_counts()
                total:SetText(learned .. " of " .. all .. " flight masters learned")
            end
            Place(page, summary, 16, 10)
            Heading(page, "Your flight masters")
            local zones, order = {}, {}
            for _, entry in ipairs(Flights.list()) do
                if not zones[entry.zone] then
                    zones[entry.zone] = {}
                    order[#order + 1] = entry.zone
                end
                table.insert(zones[entry.zone], entry)
            end
            table.sort(order)
            if #order == 0 then
                Label(page, "No flight master data yet", "Bearings has no flight masters to list for your character.")
            end
            for _, zone in ipairs(order) do
                local head = CreateFrame("Button", nil, page.frame)
                head:SetSize(ROW_W, 22)
                local name = Words(head, zone, 13, "text", BOLD)
                name:SetPoint("LEFT", 10, 0)
                local go = Words(head, "Route to the ones I need", 11, "mark")
                go:SetPoint("RIGHT", -8, 0)
                head:SetScript("OnEnter", function() go:SetTextColor(RGB("text")) end)
                head:SetScript("OnLeave", function() go:SetTextColor(RGB("mark")) end)
                head:SetScript("OnClick", function() Flights.collect(zone) end)
                Place(page, head, 16, 10)
                for _, entry in ipairs(zones[zone]) do
                    local row = CreateFrame("Button", nil, page.frame)
                    row:SetSize(ROW_W, 24)
                    local back = Fill(row, "row")
                    back:SetAllPoints()
                    back:Hide()
                    local box = CreateFrame("Frame", nil, row)
                    box:SetSize(14, 14)
                    box:SetPoint("LEFT", 14, 0)
                    local face = box:CreateTexture(nil, "BACKGROUND")
                    face:SetAllPoints()
                    local paint = Edge(box, "silver")
                    local tick = box:CreateTexture(nil, "OVERLAY")
                    tick:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
                    tick:SetDesaturated(true)
                    tick:SetPoint("CENTER", 1, 0)
                    tick:SetSize(19, 19)
                    local label = Words(row, entry.name, 13, "text")
                    label:SetPoint("LEFT", 38, 0)
                    local state = Words(row, "", 11, "desc")
                    state:SetPoint("RIGHT", -8, 0)
                    local function learned()
                        for _, now in ipairs(Flights.list()) do
                            if now.node == entry.node then return now.learned end
                        end
                    end
                    page.counted[#page.counted + 1] = learned
                    page.refreshers[#page.refreshers + 1] = function()
                        local on = learned() and true or false
                        face:SetColorTexture(RGB(on and "2f8a5a" or "field"))
                        paint(on and "b5e8cb" or "silver")
                        tick:SetShown(on)
                        state:SetText(on and "Learned" or "Click to go there")
                        state:SetTextColor(RGB(on and "on" or "desc"))
                    end
                    row:SetScript("OnEnter", function() back:Show() end)
                    row:SetScript("OnLeave", function() back:Hide() end)
                    row:SetScript("OnClick", function()
                        if not learned() then Flights.go(entry) end
                    end)
                    rows[#rows + 1] = {label = (entry.name .. " " .. zone):lower(), mark = function(on) back:SetShown(on) end}
                    Place(page, row, 16, 2)
                end
            end
        end},
    {name = "Spots", icon = "IconSpots", status = function() return #addon.Spots.list() .. " saved" end, sub = "Places you saved, and the last places you went.",
        card = "Save a spot\nGo back\nDelete\nRecent",
        words = "spots saved places save spot recent history bookmark favorite go back name",
        build = function(page)
            local Spots = addon.Spots
            Heading(page, "Save a spot")
            Label(page, "Save a place on the map", "Right-click a place on the world map and choose Save this spot. Or stand somewhere and use the buttons below.")
            local entry = CreateFrame("Frame", nil, page.frame)
            entry:SetSize(ROW_W - 36, 30)
            local box = CreateFrame("EditBox", nil, entry)
            box:SetSize(ROW_W - 320, 28)
            box:SetPoint("LEFT", 0, 0)
            box:SetAutoFocus(false)
            box:SetMaxLetters(40)
            box:SetFont(BODY, 13, "")
            box:SetTextColor(RGB("text"))
            box:SetTextInsets(8, 8, 0, 0)
            local field = Fill(box, "field", "BACKGROUND", 0.92)
            field:SetAllPoints()
            local ring = Edge(box, "silver", 1)
            local hint = Words(box, "Name of this spot", 13, "desc")
            hint:SetPoint("LEFT", 8, 0)
            box:SetScript("OnTextChanged", function(self) hint:SetShown(self:GetText() == "") end)
            box:SetScript("OnEditFocusGained", function() ring("mark") end)
            box:SetScript("OnEditFocusLost", function() ring("silver") end)
            box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
            local layout
            local function save()
                if Spots.save(box:GetText()) then
                    box:SetText("")
                    box:ClearFocus()
                    layout()
                end
            end
            box:SetScript("OnEnterPressed", save)
            local saveButton = Button(entry, "Save this spot", save)
            saveButton:SetPoint("LEFT", box, "RIGHT", 10, 0)
            local goalButton = Button(entry, "Save my goal", function()
                if Spots.save_goal(box:GetText()) then
                    box:SetText("")
                    box:ClearFocus()
                    layout()
                end
            end)
            goalButton:SetPoint("LEFT", saveButton, "RIGHT", 8, 0)
            Place(page, entry, 52, 10)

            -- the two lists are a fixed set of rows; layout() shows the ones in use
            local holder = CreateFrame("Frame", nil, page.frame)
            holder:SetSize(ROW_W, 640)
            Place(page, holder, 16, 6)
            local function Row(isRecent)
                local row = CreateFrame("Button", nil, holder)
                row:SetSize(ROW_W, 28)
                local back = Fill(row, "row")
                back:SetAllPoints()
                back:Hide()
                local name = Words(row, "", 13, "text")
                name:SetPoint("LEFT", 12, 0)
                name:SetWidth(ROW_W - 150)
                name:SetJustifyH("LEFT")
                local go = Words(row, "Go there", 11, "mark")
                go:SetPoint("RIGHT", isRecent and -10 or -38, 0)
                row:SetScript("OnEnter", function() back:Show() go:SetTextColor(RGB("text")) end)
                row:SetScript("OnLeave", function() back:Hide() go:SetTextColor(RGB("mark")) end)
                row:SetScript("OnClick", function() if row.spot then Spots.go(row.spot) end end)
                if not isRecent then
                    local x = CreateFrame("Button", nil, row)
                    x:SetSize(24, 24)
                    x:SetPoint("RIGHT", -6, 0)
                    local mark = Words(x, "x", 15, "desc", BOLD)
                    mark:SetPoint("CENTER", 0, 1)
                    x:SetScript("OnEnter", function() mark:SetTextColor(RGB("text")) end)
                    x:SetScript("OnLeave", function() mark:SetTextColor(RGB("desc")) end)
                    x:SetScript("OnClick", function()
                        if row.spot and Spots.delete(row.spot) then layout() end
                    end)
                end
                row.name = name
                return row
            end
            local spotRows, recentRows = {}, {}
            for i = 1, 8 do spotRows[i] = Row(false) end
            for i = 1, 5 do recentRows[i] = Row(true) end
            local savedHead = Words(holder, "Your spots", 15, "text", TITLE)
            local savedNone = Words(holder, "Nothing saved yet.", 12, "desc")
            local recentHead = Words(holder, "Recent places", 15, "text", TITLE)
            local recentNone = Words(holder, "Places you send yourself to will show up here.", 12, "desc")
            local function fill(rows, list, y)
                for i, row in ipairs(rows) do
                    local spot = list[i]
                    row.spot = spot
                    row:SetShown(spot ~= nil)
                    if spot then
                        row.name:SetText(spot.name)
                        row:ClearAllPoints()
                        row:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, -y)
                        y = y + 30
                    end
                end
                return y
            end
            function layout()
                local y = 0
                savedHead:ClearAllPoints()
                savedHead:SetPoint("TOPLEFT", holder, "TOPLEFT", 3, -y)
                y = y + 28
                local saved = Spots.list()
                savedNone:SetShown(#saved == 0)
                savedNone:ClearAllPoints()
                savedNone:SetPoint("TOPLEFT", holder, "TOPLEFT", 12, -y)
                if #saved == 0 then y = y + 22 end
                y = fill(spotRows, saved, y) + 14
                recentHead:ClearAllPoints()
                recentHead:SetPoint("TOPLEFT", holder, "TOPLEFT", 3, -y)
                y = y + 28
                local recent = Spots.recent()
                recentNone:SetShown(#recent == 0)
                recentNone:ClearAllPoints()
                recentNone:SetPoint("TOPLEFT", holder, "TOPLEFT", 12, -y)
                if #recent == 0 then y = y + 22 end
                fill(recentRows, recent, y)
            end
            page.refreshers[#page.refreshers + 1] = layout
            page.y = page.y - 640 + 8 * 30 + 5 * 30 + 150
            holder:SetHeight(8 * 30 + 5 * 30 + 150)
        end},
}

local Show -- defined below

local function BuildPage(section)
    local page = {frame = CreateFrame("Frame", nil, scroll), refreshers = {}, counted = {}, y = 0}
    page.frame:SetSize(PAGE_W, 10)
    pages[section.name] = page
    if section.build then section.build(page) end
    return page
end

local function BuildHome()
    local page = {frame = CreateFrame("Frame", nil, scroll), refreshers = {}, counted = {}, y = 4}
    page.frame:SetSize(PAGE_W, 10)
    pages.Home = page
    Switch(page, "Enable Bearings", "Off hides the routes and stops the work of Bearings.",
        function() return Prefs.get("enabled") end, function(on) Prefs.set("enabled", on) end)

    local holder = CreateFrame("Frame", nil, page.frame)
    local cards = 0
    for _, section in ipairs(SECTIONS) do
        if section.build then cards = cards + 1 end
    end
    local cols = cards > 4 and 3 or cards
    local rowsOfCards = math.ceil(cards / cols)
    holder:SetSize(PAGE_W, rowsOfCards * 200 + (rowsOfCards - 1) * 10)
    local cardW, i = (PAGE_W - 28 - 10 * (cols - 1)) / cols, 0
    for _, section in ipairs(SECTIONS) do
        if section.build then
            local other = pages[section.name] or BuildPage(section)
            other.frame:Hide()
            local card = CreateFrame("Button", nil, holder)
            card:SetSize(cardW, 200)
            card:SetPoint("TOPLEFT", 14 + (i % cols) * (cardW + 10), -math.floor(i / cols) * 210)
            i = i + 1
            local back = card:CreateTexture(nil, "BACKGROUND")
            back:SetAllPoints()
            back:SetColorTexture(1, 1, 1, 1)
            back:SetGradient("VERTICAL", CreateColor(RGB("16161a")), CreateColor(RGB("202127")))
            local paint = Edge(card, "silver")
            local icon = card:CreateTexture(nil, "ARTWORK")
            icon:SetTexture(ART .. section.icon)
            icon:SetSize(54, 54)
            icon:SetPoint("TOP", 0, -14)
            local word = Words(card, section.name, 16, "text", TITLE)
            word:SetPoint("TOP", 0, -76)
            local list = Words(card, section.card, 11, "desc")
            list:SetPoint("TOP", 0, -104)
            list:SetSpacing(5)
            local count = Words(card, "", 11, "on", BOLD)
            count:SetPoint("BOTTOM", 0, 12)
            page.refreshers[#page.refreshers + 1] = function()
                if section.status then
                    count:SetText(section.status())
                    return
                end
                local on = 0
                for _, get in ipairs(other.counted) do
                    if get() then on = on + 1 end
                end
                count:SetText(on .. " of " .. #other.counted .. " " .. (section.unit or "on"))
            end
            card:SetScript("OnEnter", function() paint("mark") end)
            card:SetScript("OnLeave", function() paint("silver") end)
            card:SetScript("OnClick", function() Show(section.name) end)
        end
    end
    Place(page, holder, 0, 14)

    local howto = CreateFrame("Frame", nil, page.frame)
    howto:SetSize(PAGE_W - 48, 20)
    local text = Words(howto, "Click a card to open its settings. Everything here changes Bearings straight away.", 12, "text")
    text:SetPoint("TOPLEFT")
    text:SetWidth(PAGE_W - 48)
    text:SetJustifyH("LEFT")
    Place(page, howto, 24, 14)
    return page
end

--------------------------------------------------------------------------------
-- The window
--------------------------------------------------------------------------------
-- the picture is 4 by 1; cut the middle out of it so it is never stretched
local function CoverPicture(texture, width, height)
    local wide = width / height
    if wide < 4 then
        local part = wide / 4
        texture:SetTexCoord(0.5 - part / 2, 0.5 + part / 2, 0, 1)
    else
        local part = 4 / wide
        texture:SetTexCoord(0, 1, 0.5 - part / 2, 0.5 + part / 2)
    end
end

function Show(name)
    active = name
    local section
    for _, candidate in ipairs(SECTIONS) do
        if candidate.name == name then section = candidate end
    end
    for key, tab in pairs(tabs) do tab:SetSelected(key == name) end
    for _, page in pairs(pages) do page.frame:Hide() end
    local page = pages[name] or (name == "Home" and BuildHome() or BuildPage(section))

    local home = name == "Home"
    local hero = home and HERO_HOME or HERO_PAGE
    window.picture:SetHeight(hero)
    CoverPicture(window.picture, WIN_W, hero)
    window.tagline:SetShown(home)
    window.pageIcon:SetShown(not home)
    window.pageName:SetShown(not home)
    window.pageSub:SetShown(not home)
    if not home then
        window.pageIcon:SetTexture(ART .. section.icon)
        window.pageName:SetText(section.name)
        window.pageSub:SetText(section.sub)
    end

    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", window, "TOPLEFT", SIDE_W, -hero)
    scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -2, 2)
    local total = page.y + 16
    local tallest = UIParent:GetHeight() - 40
    window:SetHeight(math.min(tallest, math.max(MIN_H, hero + total)))
    local view = window:GetHeight() - hero - 2
    page.frame:SetHeight(math.max(total, view))
    page.frame:Show()
    scroll:SetScrollChild(page.frame)
    scroll:SetVerticalScroll(0)
    scroll.range = math.max(0, total - view)
    RefreshAll()
end

local function Search(text)
    found = (text or ""):lower():match("^%s*(.-)%s*$")
    for _, row in ipairs(rows) do row.mark(false) end
    if found == "" then return end
    for _, section in ipairs(SECTIONS) do
        if section.words and section.words:find(found, 1, true) then
            Show(section.name)
            break
        end
    end
    for _, row in ipairs(rows) do
        if row.label:find(found, 1, true) then row.mark(true) end
    end
end

local function Tab(parent, index, section)
    local tab = CreateFrame("Button", nil, parent)
    tab:SetSize(SIDE_W - 3, 46)
    local back = Fill(tab, "hi", "BORDER")
    back:SetAllPoints()
    local mark = Fill(tab, "mark", "ARTWORK")
    mark:SetPoint("TOPLEFT")
    mark:SetPoint("BOTTOMLEFT")
    mark:SetWidth(3)
    local icon = tab:CreateTexture(nil, "OVERLAY")
    icon:SetTexture(ART .. section.icon)
    icon:SetSize(28, 28)
    icon:SetPoint("LEFT", 14, 0)
    local label = Words(tab, section.name, 14, "desc")
    label:SetPoint("LEFT", 52, 0)
    function tab:SetSelected(selected)
        self.selected = selected
        back:SetShown(selected)
        mark:SetShown(selected)
        label:SetTextColor(RGB(selected and "text" or "desc"))
    end
    tab:SetScript("OnEnter", function() label:SetTextColor(RGB("text")) end)
    tab:SetScript("OnLeave", function(self) if not self.selected then label:SetTextColor(RGB("desc")) end end)
    tab:SetScript("OnClick", function() Show(section.name) end)
    tab.index = index
    return tab
end

StaticPopupDialogs["XALSBEARINGS_COPY_URL"] = {
    text = "Press Ctrl+C to copy the Discord link.",
    button1 = "Close",
    hasEditBox = true,
    editBoxWidth = 260,
    OnShow = function(self)
        local box = self.editBox or self.EditBox
        box:SetText(DISCORD)
        box:HighlightText()
        box:SetFocus()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

local function Build()
    local f = CreateFrame("Frame", WINDOW, UIParent)
    f:Hide()
    f:SetSize(WIN_W, MIN_H)
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        -- kept by the top left corner, so a taller page grows downward
        local x, y = self:GetLeft(), self:GetTop()
        self:ClearAllPoints()
        self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
        BearingsOptions.menuAt = {x, y}
    end)
    local at = BearingsOptions and BearingsOptions.menuAt
    if type(at) == "table" then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", at[1], at[2])
    else
        f:SetPoint("TOP", UIParent, "TOP", 40, -60)
    end

    local back = Fill(f, "bg")
    back:SetAllPoints()
    local side = Fill(f, "side", "BORDER")
    side:SetPoint("TOPLEFT")
    side:SetPoint("BOTTOMLEFT")
    side:SetWidth(SIDE_W)

    -- the one picture, behind the title bar and the banner together
    f.picture = f:CreateTexture(nil, "ARTWORK", nil, 0)
    f.picture:SetTexture(ART .. "Banner")
    f.picture:SetPoint("TOPLEFT")
    f.picture:SetPoint("TOPRIGHT")
    local shade = f:CreateTexture(nil, "ARTWORK", nil, 1)
    shade:SetPoint("TOPLEFT")
    shade:SetSize(WIN_W * 0.6, TOP_H)
    Fade(shade, "HORIZONTAL", "bg", 0.85, 0)
    local foot = f:CreateTexture(nil, "ARTWORK", nil, 2)
    foot:SetPoint("BOTTOMLEFT", f.picture, "BOTTOMLEFT")
    foot:SetPoint("BOTTOMRIGHT", f.picture, "BOTTOMRIGHT")
    foot:SetHeight(48)
    Fade(foot, "VERTICAL", "bg", 1, 0)

    local crest = f:CreateTexture(nil, "OVERLAY")
    crest:SetTexture(ART .. "Crest256")
    crest:SetSize(64, 64)
    crest:SetPoint("TOPLEFT", 10, -10)
    local title = Words(f, "Xal's Bearings", 25, "text", TITLE)
    title:SetPoint("TOPLEFT", 86, -22)
    local rule = f:CreateTexture(nil, "OVERLAY")
    rule:SetPoint("TOPLEFT", 88, -58)
    rule:SetSize(290, 2)
    Fade(rule, "HORIZONTAL", "mark", 1, 0)

    f.tagline = Words(f, "Find the way, one step at a time.", 14, "text", BOLD)
    f.tagline:SetPoint("BOTTOM", f.picture, "BOTTOM", 0, 14)
    f.pageIcon = f:CreateTexture(nil, "OVERLAY")
    f.pageIcon:SetSize(52, 52)
    f.pageIcon:SetPoint("BOTTOMLEFT", f.picture, "BOTTOMLEFT", SIDE_W + 18, 16)
    f.pageName = Words(f, "", 20, "text", TITLE)
    f.pageName:SetPoint("BOTTOMLEFT", f.pageIcon, "RIGHT", 14, 0)
    f.pageSub = Words(f, "", 12, "text")
    f.pageSub:SetPoint("TOPLEFT", f.pageIcon, "RIGHT", 14, -5)

    local box = CreateFrame("EditBox", nil, f)
    box:SetSize(206, 24)
    box:SetPoint("TOPRIGHT", -46, -25)
    box:SetAutoFocus(false)
    box:SetFont(BODY, 12, "")
    box:SetTextColor(RGB("text"))
    box:SetTextInsets(8, 8, 0, 0)
    local field = Fill(box, "field", "BACKGROUND", 0.92)
    field:SetAllPoints()
    local paint = Edge(box, "silver", 1)
    local hint = Words(box, "Search settings", 12, "desc")
    hint:SetPoint("LEFT", 8, 0)
    box:SetScript("OnTextChanged", function(self, byUser)
        hint:SetShown(self:GetText() == "")
        if byUser then Search(self:GetText()) end
    end)
    box:SetScript("OnEditFocusGained", function() paint("mark") end)
    box:SetScript("OnEditFocusLost", function() paint("silver") end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    search = box

    local close = CreateFrame("Button", nil, f)
    close:SetSize(28, 28)
    close:SetPoint("TOPRIGHT", -9, -23)
    close:SetNormalTexture(ART .. "Close")
    close:SetHighlightTexture(ART .. "Close", "ADD")
    close:GetHighlightTexture():SetAlpha(0.35)
    close:SetScript("OnClick", function() f:Hide() end)

    for index, section in ipairs(SECTIONS) do
        local tab = Tab(f, index, section)
        tab:SetPoint("TOPLEFT", 2, -(HERO_HOME + 16) - (index - 1) * 46)
        tabs[section.name] = tab
    end

    local discord = CreateFrame("Button", nil, f)
    discord:SetSize(100, 15)
    discord:SetPoint("BOTTOM", f, "BOTTOMLEFT", SIDE_W / 2, 16)
    local logo = discord:CreateTexture(nil, "ARTWORK")
    logo:SetAllPoints()
    logo:SetTexture(ROOT .. "Textures\\DiscordLogo.png")
    logo:SetAlpha(0.85)
    discord:SetScript("OnEnter", function() logo:SetAlpha(1) end)
    discord:SetScript("OnLeave", function() logo:SetAlpha(0.85) end)
    discord:SetScript("OnClick", function() StaticPopup_Show("XALSBEARINGS_COPY_URL") end)

    local rim = CreateFrame("Frame", nil, f)
    rim:SetAllPoints()
    rim:SetFrameLevel(f:GetFrameLevel() + 30)
    Edge(rim, "silver", 2)

    scroll = CreateFrame("ScrollFrame", nil, f)
    scroll.range = 0
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        self:SetVerticalScroll(math.max(0, math.min(self.range, self:GetVerticalScroll() - delta * 40)))
    end)

    -- the tabs sit where the banner ends, so they move up on the smaller pages
    f.PlaceTabs = function(hero)
        for _, tab in pairs(tabs) do
            tab:ClearAllPoints()
            tab:SetPoint("TOPLEFT", f, "TOPLEFT", 2, -(hero + 16) - (tab.index - 1) * 46)
        end
    end
    hooksecurefunc(f.picture, "SetHeight", function(_, hero) f.PlaceTabs(hero) end)
    if UISpecialFrames then table.insert(UISpecialFrames, WINDOW) end
    return f
end

function Menu.open()
    window = window or Build()
    window:Show()
    found = ""
    search:SetText("")
    Show(active)
end

-- opens the window on one page, like "Spots"
function Menu.open_page(name)
    for _, section in ipairs(SECTIONS) do
        if section.name == name then
            active = name
        end
    end
    Menu.open()
end

function Menu.toggle()
    if window and window:IsShown() then
        window:Hide()
    else
        Menu.open()
    end
end

-- the game's AddOns list gets a button that opens our window
function Menu.register()
    if not (Settings and Settings.RegisterCanvasLayoutCategory) then return end
    local panel = CreateFrame("Frame")
    panel:Hide()
    local title = Words(panel, "Xal's Bearings", 22, "text", TITLE)
    title:SetPoint("TOPLEFT", 16, -16)
    local blurb = Words(panel, "Shows the way to your goal as a line on the map and the minimap.", 13, "text")
    blurb:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    local open = Button(panel, "Open Xal's Bearings settings", function()
        if SettingsPanel and SettingsPanel:IsShown() and not InCombatLockdown() then
            HideUIPanel(SettingsPanel)
        end
        Menu.open()
    end, 260)
    open:SetPoint("TOPLEFT", blurb, "BOTTOMLEFT", 0, -20)
    local category = Settings.RegisterCanvasLayoutCategory(panel, "Bearings")
    Settings.RegisterAddOnCategory(category)
end

-- everything that used to open the old list of options opens this window
Prefs.open = function()
    Menu.open()
    return true
end
Prefs.has_page = function()
    return true
end
