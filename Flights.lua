-- Flights.lua
-- Xal's own file (not from PathLab): the flight master collection. Lists the flight masters of
-- your side that you have and have not learned, asks once a day in a zone if you want a route to
-- the ones you are missing there, and walks you from one to the next.
local addonName, addon = ...
local Navigator = addon.Navigator

local Flights = {}
addon.Flights = Flights

local YD = 60
local CHECK_SECONDS = 4
local LOGIN_SECONDS = 8
local ADVANCE_SECONDS = 0.7

local active

local function say(text)
    print("|cff66ccffXal's Bearings|r " .. text)
end

local function saved()
    BearingsOptions = BearingsOptions or {}
    return BearingsOptions
end

function Flights.enabled()
    return saved().flightAsk ~= false
end

function Flights.set_enabled(on)
    saved().flightAsk = on and true or false
end

-- every flight master of your side, learned or not
function Flights.list()
    local ok, list = pcall(addon.Transit and addon.Transit.collection or function() return {} end)
    return ok and type(list) == "table" and list or {}
end

local function same(a, b)
    return type(a) == "string" and type(b) == "string" and a:lower() == b:lower()
end

local function missing(zone)
    local found = {}
    for _, entry in ipairs(Flights.list()) do
        if not entry.learned and (same(entry.zone, zone) or same(entry.name, zone)) then
            found[#found + 1] = entry
        end
    end
    return found
end

local function nearest(list)
    local ok, x, y, map = pcall(Navigator.position)
    local best, bestAt
    for _, entry in ipairs(list) do
        if ok and x and map == entry.map then
            local dx, dy = entry.x - x, entry.y - y
            local d = dx * dx + dy * dy
            if not bestAt or d < bestAt then
                best, bestAt = entry, d
            end
        end
    end
    return best or list[1]
end

function Flights.go(entry)
    if not (BearingsAPI and BearingsAPI.SetWorldGoal and entry) then
        return false
    end
    local ok, set, id = pcall(BearingsAPI.SetWorldGoal, entry.map, entry.x / YD, entry.y / YD, "Flight master: " .. entry.name)
    if ok and set then
        active = active or {}
        active.id, active.node = id, entry.node
        say("leads you to the flight master at " .. entry.name .. ".")
        return true
    end
    say("could not find a way to the flight master at " .. entry.name .. ".")
    return false
end

local function next_stop()
    local list = active and missing(active.zone) or {}
    if #list == 0 then
        if active then
            say("You have learned every flight master in " .. active.zone .. ".")
        end
        active = nil
        return
    end
    if not Flights.go(nearest(list)) then
        active = nil
    end
end

-- a route through every flight master you are missing in this zone, nearest first
function Flights.collect(zone)
    if #missing(zone) == 0 then
        say("has no flight masters left for you to learn in " .. zone .. ".")
        return
    end
    active = {zone = zone}
    next_stop()
end

function Flights.zone_counts()
    local learned, total = 0, 0
    for _, entry in ipairs(Flights.list()) do
        total = total + 1
        if entry.learned then learned = learned + 1 end
    end
    return learned, total
end

-- the pop-up: Bearings' own small dark window (see the mockup), not the plain game box
local ROOT = "Interface\\AddOns\\" .. addonName .. "\\"
local popup

local function paint(frame, r, g, b)
    local sides = {}
    for i, spec in ipairs({{"TOPLEFT", "TOPRIGHT"}, {"BOTTOMLEFT", "BOTTOMRIGHT"}, {"TOPLEFT", "BOTTOMLEFT"}, {"TOPRIGHT", "BOTTOMRIGHT"}}) do
        local t = frame:CreateTexture(nil, "BORDER")
        t:SetColorTexture(r, g, b, 1)
        t:SetPoint(spec[1])
        t:SetPoint(spec[2])
        if i > 2 then t:SetWidth(1) else t:SetHeight(1) end
        sides[i] = t
    end
    return sides
end

local function words(parent, size, font, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    if not fs:SetFont(ROOT .. "Fonts\\" .. font, size, "") then
        fs:SetFont(STANDARD_TEXT_FONT, size, "")
    end
    fs:SetTextColor(r, g, b)
    fs:SetShadowOffset(1, -1)
    fs:SetShadowColor(0, 0, 0, 0.9)
    return fs
end

local function button(parent, label, blue)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(110, 32)
    local face = b:CreateTexture(nil, "BACKGROUND")
    face:SetAllPoints()
    face:SetColorTexture(1, 1, 1, 1)
    if blue then
        face:SetGradient("VERTICAL", CreateColor(0.106, 0.192, 0.4), CreateColor(0.239, 0.427, 0.706))
        paint(b, 0.624, 0.753, 0.941)
    else
        face:SetGradient("VERTICAL", CreateColor(0.106, 0.11, 0.133), CreateColor(0.227, 0.239, 0.282))
        paint(b, 0.545, 0.565, 0.62)
    end
    local fs = words(b, 13, "Inter-SemiBold.ttf", 0.894, 0.886, 0.871)
    fs:SetPoint("CENTER", 0, 1)
    fs:SetText(label)
    local glow = b:CreateTexture(nil, "HIGHLIGHT")
    glow:SetAllPoints()
    glow:SetColorTexture(1, 1, 1, 0.1)
    return b
end

local function buildPopup()
    local f = CreateFrame("Frame", "XalsBearingsFlightAsk", UIParent)
    f:SetSize(400, 150)
    f:SetPoint("TOP", UIParent, "TOP", 0, -170)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:Hide()
    local back = f:CreateTexture(nil, "BACKGROUND")
    back:SetAllPoints()
    back:SetColorTexture(0.071, 0.071, 0.078, 0.97)
    paint(f, 0.545, 0.565, 0.62)

    local crest = f:CreateTexture(nil, "ARTWORK")
    crest:SetTexture(ROOT .. "Textures\\Menu\\Crest256")
    crest:SetSize(40, 40)
    crest:SetPoint("TOPLEFT", 14, -10)
    local title = words(f, 18, "Cinzel-Bold.ttf", 0.894, 0.886, 0.871)
    title:SetPoint("TOPLEFT", 64, -13)
    title:SetText("Xal's Bearings")
    local sub = words(f, 12, "Inter-Regular.ttf", 0.522, 0.518, 0.541)
    sub:SetPoint("TOPLEFT", 64, -34)
    sub:SetText("Flight masters")
    local rule = f:CreateTexture(nil, "ARTWORK")
    rule:SetPoint("TOPLEFT", 0, -60)
    rule:SetPoint("TOPRIGHT", 0, -60)
    rule:SetHeight(2)
    rule:SetColorTexture(1, 1, 1, 1)
    rule:SetGradient("HORIZONTAL", CreateColor(0.29, 0.525, 0.847, 1), CreateColor(0.29, 0.525, 0.847, 0))

    local text = words(f, 14, "Inter-Regular.ttf", 0.894, 0.886, 0.871)
    text:SetPoint("TOP", 0, -76)
    text:SetWidth(350)
    text:SetJustifyH("CENTER")
    text:SetSpacing(4)
    f.text = text

    local yes = button(f, "Yes", true)
    yes:SetPoint("BOTTOMRIGHT", f, "BOTTOM", -5, 16)
    yes:SetScript("OnClick", function()
        f:Hide()
        if f.zone then Flights.collect(f.zone) end
    end)
    local no = button(f, "No", false)
    no:SetPoint("BOTTOMLEFT", f, "BOTTOM", 5, 16)
    no:SetScript("OnClick", function() f:Hide() end)

    f:SetScript("OnShow", function(self)
        self.shownAt = GetTime()
    end)
    f:SetScript("OnUpdate", function(self)
        if self.shownAt and GetTime() - self.shownAt > 60 then self:Hide() end
    end)
    tinsert(UISpecialFrames, "XalsBearingsFlightAsk")
    return f
end

local function ask(zone, count)
    popup = popup or buildPopup()
    popup.zone = zone
    popup.text:SetText("You have |cff9fc0f0" .. (count == 1 and "1 flight master" or (count .. " flight masters"))
            .. "|r in |cff9fc0f0" .. zone .. "|r uncollected. Do you want to create a route to them?")
    popup:SetHeight(76 + math.ceil(popup.text:GetStringHeight()) + 66)
    popup:Show()
end

local function today()
    return date("%Y-%m-%d")
end

local waitingForFight = false

local function check()
    if not Flights.enabled() then
        return
    end
    if InCombatLockdown() then
        waitingForFight = true
        return
    end
    if UnitOnTaxi("player") or UnitIsDeadOrGhost("player") or IsInInstance() or Navigator.goal then
        return
    end
    local zone = GetRealZoneText()
    if type(zone) ~= "string" or zone == "" then
        return
    end
    local asked = saved().flightAsked
    if type(asked) ~= "table" then
        asked = {}
        saved().flightAsked = asked
    end
    if asked[zone] == today() then
        return
    end
    local list = missing(zone)
    if #list == 0 then
        return
    end
    asked[zone] = today()
    ask(zone, #list)
end

local checkToken = 0
local function checkSoon(seconds)
    checkToken = checkToken + 1
    local mine = checkToken
    C_Timer.After(seconds, function()
        if mine == checkToken then
            pcall(check)
        end
    end)
end

local function advance()
    if not active then
        return
    end
    local goal = Navigator.goal
    if goal and goal.id ~= active.id then
        active = nil -- you chose somewhere else; leave it be
        return
    end
    for _, entry in ipairs(Flights.list()) do
        if entry.node == active.node and entry.learned then
            next_stop()
            return
        end
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("PLAYER_CONTROL_GAINED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("TAXIMAP_OPENED")
frame:SetScript("OnEvent", function(_, event, isLogin, isReload)
    if event == "PLAYER_ENTERING_WORLD" then
        checkSoon((isLogin or isReload) and LOGIN_SECONDS or CHECK_SECONDS)
    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_CONTROL_GAINED" then
        checkSoon(CHECK_SECONDS)
    elseif event == "PLAYER_REGEN_ENABLED" then
        if waitingForFight then
            waitingForFight = false
            checkSoon(CHECK_SECONDS)
        end
    elseif event == "TAXIMAP_OPENED" then
        -- Bearings learns the node when the map opens; look just after that
        C_Timer.After(ADVANCE_SECONDS, function()
            pcall(advance)
        end)
    end
end)
