local _, addon = ...

local YD = 60
local RUN = 7
local WATER = 4.722222
local AQUATIC = 1.5

local PACES = {foot = 1, mount = 1.6, fast = 2}
local WALK_TABLE_PACES = {PACES.foot, PACES.mount, PACES.fast}
local WALK_TABLE_SWIM_MODES = 3
local WALK_TABLE_RATES_WITHOUT_SLOW_FALL = WALK_TABLE_SWIM_MODES * #WALK_TABLE_PACES
local END_DIGIT_FIRST_BYTE, END_DIGIT_BASE = 93, 163

local MOUNT_LEVEL = 40
local MAX_MOUNT_YARDS_PER_SECOND = 20
local DEFAULT_FLIGHT_YARDS_PER_SECOND = 30
local MIN_FLIGHT_YARDS_PER_SECOND, MAX_FLIGHT_YARDS_PER_SECOND = 15, 70
local WALK_DETOUR_FACTOR = 1.3
local FLIGHT_BOARD_SECONDS = 10
local AT_NODE_DISTANCE = 60 * YD
local LANDED_NODE_DISTANCE = 20 * YD
local TAKEN_NODE_SECONDS = 10
local OPEN_MAP_FLIGHTS_FORM = 2
local JOURNAL_FLIGHTS_FORM = 2
local HEARTHSTONE = 6948
local ASTRAL_RECALL = 556
local BIND_SPELLS = {[8690] = true, [ASTRAL_RECALL] = true}
local TELEPORT_SECONDS = 15
local TELEPORT_LANDING_SECONDS = 15
local TELEPORT_NOTICE_SECONDS = 10
local BIND_LANDING_SECONDS = 60
local LEFT_BIND_CAST_DISTANCE = 40 * YD
local PLACE_AT_BIND_DISTANCE = 3 * YD
local GLOBAL_COOLDOWN_SECONDS = 1.5
local READY_CHECK_SECONDS = 1
local NUMBERS_PER_INN = 7
local START_PLACE_RACES = {[1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [7] = true, [8] = true}

local huge = math.huge

local Rides = {RUN = RUN, WATER = WATER, AQUATIC = AQUATIC, TELEPORT_LANDING_SECONDS = TELEPORT_LANDING_SECONDS,
        TELEPORT_NOTICE_SECONDS = TELEPORT_NOTICE_SECONDS}
addon.Transit = Rides

local function savedData()
    BearingsSaved = BearingsSaved or {}
    if BearingsSaved.known ~= 3 then
        BearingsSaved.nodes, BearingsSaved.known = nil, 3
    end
    BearingsSaved.nodes = BearingsSaved.nodes or {}
    return BearingsSaved
end

local function distance(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

function Rides.speed()
    local saved = savedData()
    if saved.yards and saved.seconds and saved.seconds > 0 then
        return saved.yards / saved.seconds
    end
    return DEFAULT_FLIGHT_YARDS_PER_SECOND
end

local function playerSideBit()
    local side = UnitFactionGroup and UnitFactionGroup("player")
    return side == "Alliance" and 1 or side == "Horde" and 2 or 0
end

local importedNodes = {}

local function knownFlightNodes(map)
    local data = BearingsRides and BearingsRides[map]
    local learned = savedData().nodes[map]
    local imported = importedNodes[map]
    local nodes = {}
    if not data or not (learned or imported) then
        return nodes
    end
    local sideBit = playerSideBit()
    for node, row in pairs(data.nodes) do
        if (learned and learned[node] or imported and imported[node]) and (row[4] == 3 or row[4] == sideBit) then
            nodes[node] = row
        end
    end
    return nodes
end

function Rides.none(map)
    local data = BearingsRides and BearingsRides[map]
    local learned, imported = savedData().nodes[map], importedNodes[map]
    return data and next(data.nodes) and not (learned and next(learned) or imported and next(imported)) and true or false
end

local function nodeIdsBySlot()
    if not (C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then
        return nil
    end
    local uiMap = GetTaxiMapID()
    local taxiNodes = uiMap and C_TaxiMap.GetAllTaxiNodes(uiMap)
    if type(taxiNodes) ~= "table" or not taxiNodes[1] then
        return nil
    end
    local nodeBySlot = {}
    for _, taxiNode in ipairs(taxiNodes) do
        if type(taxiNode.nodeID) ~= "number" or type(taxiNode.slotIndex) ~= "number" then
            return nil
        end
        nodeBySlot[taxiNode.slotIndex] = taxiNode.nodeID
    end
    return nodeBySlot
end

-- Xal's: every flight master of your side, learned or not (used by Flights.lua)
function Rides.collection()
    local list, sideBit = {}, playerSideBit()
    for map, data in pairs(BearingsRides or {}) do
        local known = knownFlightNodes(map)
        for node, row in pairs(type(data.nodes) == "table" and data.nodes or {}) do
            if (row[4] == 3 or row[4] == sideBit) and type(row[1]) == "string" then
                local place, zone = row[1]:match("^(.*), ([^,]+)$")
                list[#list + 1] = {map = map, node = node, name = place or row[1], zone = zone or row[1], x = row[2], y = row[3],
                        learned = known[node] ~= nil}
            end
        end
    end
    return list
end

function Rides.slots(map)
    local slots = {}
    local data = map and BearingsRides and BearingsRides[map]
    if not data or type(NumTaxiNodes) ~= "function" or type(TaxiNodeName) ~= "function" then
        return slots
    end
    local ok, nodeBySlot = pcall(nodeIdsBySlot)
    if not (ok and nodeBySlot) then
        local sideBit = playerSideBit()
        local nodeByName = {}
        for node, row in pairs(data.nodes) do
            if row[4] == 3 or row[4] == sideBit then
                nodeByName[row[1]] = node
            end
        end
        nodeBySlot = {}
        for i = 1, NumTaxiNodes() do
            nodeBySlot[i] = nodeByName[TaxiNodeName(i)]
        end
    end
    for i = 1, NumTaxiNodes() do
        slots[i] = {node = nodeBySlot[i], slot = i, kind = type(TaxiNodeGetType) ~= "function" or TaxiNodeGetType(i)}
    end
    return slots
end

function Rides.learn()
    local _, _, _, map = UnitPosition("player")
    local data = map and BearingsRides and BearingsRides[map]
    local slots = data and Rides.slots(map)
    if not slots or not slots[1] then
        return
    end
    local sideBit = playerSideBit()
    local learned = savedData().nodes[map] or {}
    savedData().nodes[map] = learned
    local learnedAny = false
    for _, entry in ipairs(slots) do
        local row = entry.node and data.nodes[entry.node]
        if row and (row[4] == 3 or row[4] == sideBit) and (entry.kind == true or entry.kind == "CURRENT" or entry.kind == "REACHABLE")
                and not learned[entry.node] then
            learned[entry.node], learnedAny = true, true
        end
    end
    return learnedAny
end

local function tableAt(root, ...)
    local value = root
    for i = 1, select("#", ...) do
        if type(value) ~= "table" then
            return nil
        end
        value = value[select(i, ...)]
    end
    return type(value) == "table" and value or nil
end

local function addNodeIds(nodeIds, source)
    for node, known in pairs(source or {}) do
        if type(node) == "number" and known then
            nodeIds[node] = true
        end
    end
end

local function addNodeNames(nodeNames, source)
    for name, known in pairs(source or {}) do
        if type(name) == "string" and known == true then
            nodeNames[string.lower(name)] = true
        end
    end
end

local function otherAddonNodes()
    local nodeIds, nodeNames = {}, {}
    addNodeIds(nodeIds, tableAt(ShortestPathForeverCharDB, "taxi"))
    addNodeIds(nodeIds, tableAt(RXPCData, "flightPaths"))
    local openMap = tableAt(OpenMapCharDB, "worldmap")
    if openMap and openMap.flightsKnownV == OPEN_MAP_FLIGHTS_FORM then
        addNodeNames(nodeNames, tableAt(openMap, "flightsKnown"))
    end
    local journal = tableAt(ForeverDungeonJournalCharacterDB)
    if journal and journal.flightPointsVersion == JOURNAL_FLIGHTS_FORM then
        addNodeNames(nodeNames, tableAt(journal, "flightPoints"))
    end
    return nodeIds, nodeNames
end

function Rides.import()
    if not BearingsRides then
        return false
    end
    local nodeIds, nodeNames = otherAddonNodes()
    local sideBit = playerSideBit()
    local learnedAny = false
    local importedBefore = importedNodes
    importedNodes = {}
    for map, data in pairs(BearingsRides) do
        local learned, before, imported = savedData().nodes[map] or {}, importedBefore[map] or {}, {}
        for node, row in pairs(type(data.nodes) == "table" and data.nodes or {}) do
            if (row[4] == 3 or row[4] == sideBit) and not learned[node]
                    and (nodeIds[node] or type(row[1]) == "string" and nodeNames[string.lower(row[1])]) then
                imported[node] = true
                learnedAny = learnedAny or not before[node]
            end
        end
        if next(imported) then
            importedNodes[map] = imported
        end
    end
    return learnedAny
end

local travelSpeed = RUN
function Rides.pace(speed)
    travelSpeed = speed or travelSpeed
    return travelSpeed
end

function Rides.wanted()
    if UnitIsGhost and UnitIsGhost("player") then
        return RUN
    end
    local factor = PACES[addon.Prefs and addon.Prefs.get("speed")] or savedData().mount
    if not factor then
        local level = UnitLevel and UnitLevel("player")
        factor = type(level) == "number" and level >= MOUNT_LEVEL and PACES.mount or 1
    end
    return factor * RUN
end

local WATER_WALK_SPELLS = {546, 1706, 10665, 11319, 24927, 27986, 440804, 460591, 461120, 461329,
    1221095, 1256158, 1262528, 1265304, 1270422, 1299351, 1310296}
local WATER_WALK_CLASS_LEVELS = {SHAMAN = 28, PRIEST = 34}

local SLOW_FALL_SPELLS = {130, 1706, 10729, 10857, 12438, 16593, 16717, 17168, 23010, 24742, 24927, 25851, 27986,
    435112, 435256, 461329, 466270, 1251394, 1259416, 1270957, 1271020, 1292399, 1297762, 1307411, 1308663}
local SLOW_FALL_CLASS_LEVELS = {MAGE = 12, PRIEST = 34}
local SLOW_FALL_RACES = {Skyborne = true}

local AQUATIC_FORM_SPELLS = {1066}
local AQUATIC_FORM_CLASS_LEVELS = {DRUID = 16}

local function knowsSpellOf(spells)
    local answered
    for attempt = 1, 3 do
        local query = IsPlayerSpell
        if attempt == 2 then
            query = IsSpellKnown
        elseif attempt == 3 then
            query = C_SpellBook and C_SpellBook.IsSpellKnown
        end
        if query then
            for _, spell in ipairs(spells) do
                local ok, isKnown = pcall(query, spell)
                if ok and isKnown then
                    return true
                end
                answered = answered or ok
            end
        end
    end
    if answered then
        return false
    end
end

local function resolveAutoOption(key, spells, classLevels, races)
    local choice = addon.Prefs and addon.Prefs.get(key)
    if choice ~= "auto" then
        return choice == "on"
    end
    if UnitIsGhost and UnitIsGhost("player") then
        return true
    end
    if races and UnitRace then
        local _, race = UnitRace("player")
        if races[race] then
            return true
        end
    end
    local isKnown = knowsSpellOf(spells)
    if isKnown ~= nil then
        return isKnown
    end
    local class
    if UnitClass then
        local _
        _, class = UnitClass("player")
    end
    local level = UnitLevel and UnitLevel("player")
    return classLevels[class] ~= nil and type(level) == "number" and level >= classLevels[class]
end

function Rides.afloat()
    return resolveAutoOption("water", WATER_WALK_SPELLS, WATER_WALK_CLASS_LEVELS)
end

function Rides.gentle()
    return resolveAutoOption("fall", SLOW_FALL_SPELLS, SLOW_FALL_CLASS_LEVELS, SLOW_FALL_RACES)
end

function Rides.diver()
    if UnitIsGhost and UnitIsGhost("player") then
        return false
    end
    return resolveAutoOption("aquatic", AQUATIC_FORM_SPELLS, AQUATIC_FORM_CLASS_LEVELS)
end

function Rides.ridden()
    if not (IsMounted and IsMounted() and GetUnitSpeed) or (UnitOnTaxi and UnitOnTaxi("player")) then
        return false
    end
    local _, runSpeed = GetUnitSpeed("player")
    if (issecretvalue and issecretvalue(runSpeed)) or type(runSpeed) ~= "number" or runSpeed > MAX_MOUNT_YARDS_PER_SECOND then
        return false
    end
    local saved = savedData()
    local mountFactor = saved.mount or 1
    for _, factor in pairs(PACES) do
        if factor > mountFactor and runSpeed >= factor * RUN - 0.05 then
            mountFactor = factor
        end
    end
    if mountFactor == (saved.mount or 1) then
        return false
    end
    saved.mount = mountFactor
    return true
end

local function travelNodes(map)
    local nodes = knownFlightNodes(map)
    local data = BearingsRides and BearingsRides[map]
    local sideBit = playerSideBit()
    for stop, row in pairs(data and data.stops or {}) do
        if row[4] == 3 or row[4] == sideBit then
            nodes[stop] = row
        end
    end
    return nodes
end

local function readable(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

local function cooldownOver(start, duration)
    if not (readable(start) and readable(duration)) or type(start) ~= "number" or type(duration) ~= "number" then
        return false
    end
    return start == 0 or duration <= GLOBAL_COOLDOWN_SECONDS or start + duration <= GetTime()
end

local function callFirst(calls, ...)
    for _, call in ipairs(calls) do
        if call then
            local results = {pcall(call, ...)}
            if results[1] then
                return unpack(results, 2)
            end
        end
    end
end

local function itemReady(item)
    local count = callFirst({C_Item and C_Item.GetItemCount or false, GetItemCount or false}, item)
    if not (readable(count) and type(count) == "number" and count > 0) then
        return false
    end
    return cooldownOver(callFirst({C_Container and C_Container.GetItemCooldown or false,
            C_Item and C_Item.GetItemCooldown or false, GetItemCooldown or false}, item))
end

local function spellReady(spell)
    if not knowsSpellOf({spell}) then
        return false
    end
    if C_Spell and C_Spell.IsSpellUsable then
        local ok, usable, lacksPower = pcall(C_Spell.IsSpellUsable, spell)
        if not (ok and readable(usable) and (usable or lacksPower)) then
            return false
        end
    end
    if C_Spell and C_Spell.GetSpellCooldown then
        local ok, cooldown = pcall(C_Spell.GetSpellCooldown, spell)
        return ok and type(cooldown) == "table" and cooldownOver(cooldown.startTime, cooldown.duration)
    end
    return cooldownOver(callFirst({GetSpellCooldown or false}, spell))
end

local function textOrNil(value)
    return readable(value) and type(value) == "string" and value ~= "" and value or nil
end

local function spellName(spell)
    return textOrNil(callFirst({C_Spell and C_Spell.GetSpellName or false, GetSpellInfo or false}, spell)) or "your teleport"
end

local function bindName()
    return textOrNil(callFirst({GetBindLocation or false}))
end

local function tileStamp(map, key)
    local tiles = BearingsData and BearingsData[map]
    local tile = tiles and key and tiles[key]
    local text = type(tile) == "table" and tile[1]
    if type(text) ~= "string" then
        return nil
    end
    local tail = {}
    for i = math.max(1, #text - 7), #text do
        tail[#tail + 1] = string.format("%02x", text:byte(i))
    end
    return #text .. ":" .. table.concat(tail)
end

function Rides.bind(map, x, y, place)
    local name = bindName()
    if not (name and map and x and y) then
        return
    end
    local kept = savedData().bind
    if not place and type(kept) == "table" and kept.triangle and kept.name == name and kept.map == map
            and type(kept.x) == "number" and type(kept.y) == "number" and distance(x, y, kept.x, kept.y) <= LEFT_BIND_CAST_DISTANCE then
        return
    end
    local stamp = place and tileStamp(map, place.key)
    savedData().bind = {map = map, x = x, y = y, name = name, key = stamp and place.key, triangle = stamp and place.triangle, stamp = stamp}
end

local bindCast, teleportsOn

function Rides.teleports_changed()
    local wanted = addon.Prefs and addon.Prefs.get("teleports") and true or false
    local changed = teleportsOn ~= nil and wanted ~= teleportsOn
    teleportsOn = wanted
    return changed
end

local function areaName(area)
    if area == 0 or not (C_Map and C_Map.GetAreaInfo) then
        return nil
    end
    local ok, name = pcall(C_Map.GetAreaInfo, area)
    return ok and textOrNil(name) or nil
end

local innBind = {}

local function innOfBindName(name)
    if innBind.name == name then
        return innBind.place
    end
    local race = UnitRace and select(4, pcall(UnitRace, "player"))
    if not (readable(race) and START_PLACE_RACES[race]) then
        return nil
    end
    local found, count = nil, 0
    for map, data in pairs(BearingsServices or {}) do
        local rows = type(data) == "table" and BearingsRides and BearingsRides[map] and data.inn or {}
        for i = 1, #rows - NUMBERS_PER_INN + 1, NUMBERS_PER_INN do
            if areaName(rows[i + 6]) == name then
                count = count + 1
                found = {map = map, x = rows[i], y = rows[i + 1], name = name,
                        place = {x = rows[i], y = rows[i + 1], key = rows[i + 3], triangle = rows[i + 4]}}
            end
        end
    end
    if count == 1 then
        innBind = {name = name, place = found}
        return found
    end
end

local function bindPlace()
    local name = bindName()
    local bind = savedData().bind
    if type(bind) == "table" and bind.name == name then
        if type(bind.x) == "number" and type(bind.y) == "number" and BearingsRides and BearingsRides[bind.map] then
            return bind
        end
        return nil
    end
    return name and innOfBindName(name)
end

function Rides.cast(event, unit, spell, map, x, y, place, standPlace)
    if event == "HEARTHSTONE_BOUND" then
        local function near(candidate)
            return candidate and x and distance(x, y, candidate.x, candidate.y) <= PLACE_AT_BIND_DISTANCE and candidate or nil
        end
        Rides.bind(map, x, y, near(place) or near(standPlace))
        return false
    end
    if unit ~= "player" or not readable(spell) then
        return false
    end
    if BIND_SPELLS[spell] then
        local bind = bindPlace()
        local atBind = bind and bind.map == map and x and distance(x, y, bind.x, bind.y) <= LEFT_BIND_CAST_DISTANCE
        bindCast = map and not atBind and {map = map, x = x, y = y, at = GetTime()} or nil
        return true
    end
    for _, data in pairs(BearingsRides or {}) do
        if data.teleports and data.teleports[spell] then
            return true
        end
    end
    return false
end

function Rides.landed_at(place)
    local copy = {}
    for key, value in pairs(place) do
        copy[key] = value
    end
    copy.landed = true
    return copy
end

function Rides.recall(map, x, y)
    if not bindCast or not x then
        return
    end
    if GetTime() - bindCast.at > BIND_LANDING_SECONDS then
        bindCast = nil
    elseif map ~= bindCast.map or distance(x, y, bindCast.x, bindCast.y) > LEFT_BIND_CAST_DISTANCE then
        bindCast = nil
        Rides.bind(map, x, y)
    else
        bindCast.x, bindCast.y = x, y
    end
end

function Rides.teleports()
    if not (addon.Prefs and addon.Prefs.get("teleports")) or (UnitIsGhost and UnitIsGhost("player")) then
        return {}
    end
    local ready, bind = {}, bindPlace()
    if bind then
        local itemNameCalls = {C_Item and C_Item.GetItemNameByID or false, GetItemInfo or false}
        local name = itemReady(HEARTHSTONE) and (textOrNil(callFirst(itemNameCalls, HEARTHSTONE)) or "your Hearthstone")
                or spellReady(ASTRAL_RECALL) and spellName(ASTRAL_RECALL)
        if name then
            local floorKnown = bind.triangle and bind.stamp ~= nil and bind.stamp == tileStamp(bind.map, bind.key)
            ready[#ready + 1] = {name = name, id = itemReady(HEARTHSTONE) and -HEARTHSTONE or ASTRAL_RECALL, map = bind.map, x = bind.x,
                    y = bind.y, seconds = TELEPORT_SECONDS,
                    place = bind.place or floorKnown and {x = bind.x, y = bind.y, key = bind.key, triangle = bind.triangle} or nil}
        end
    end
    for map, data in pairs(BearingsRides or {}) do
        for spell, row in pairs(data.teleports or {}) do
            if spellReady(spell) then
                ready[#ready + 1] = {name = spellName(spell), id = spell, map = map, x = row[1], y = row[2], seconds = TELEPORT_SECONDS,
                        place = {x = row[1], y = row[2], key = row[3], triangle = row[4]}}
            end
        end
    end
    return ready
end

function Rides.ready_teleports()
    local keys = {}
    for _, teleport in ipairs(Rides.teleports()) do
        keys[teleport.map .. " " .. teleport.x .. " " .. teleport.y] = true
    end
    return keys
end

local readyCheckAt

function Rides.teleport_readied(seen)
    local now = GetTime()
    if readyCheckAt and now - readyCheckAt < READY_CHECK_SECONDS then
        return nil
    end
    readyCheckAt = now
    local keys = Rides.ready_teleports()
    for key in pairs(keys) do
        if not seen[key] then
            return keys
        end
    end
end

local walkTableSlowFall, walkTableAvoiding, walkTableSwimMode = false, false, 0
function Rides.ground(slowFall, avoiding, afloat, diver)
    walkTableSlowFall, walkTableAvoiding = slowFall and true or false, avoiding and true or false
    walkTableSwimMode = afloat and 1 or diver and 2 or 0
end

local function walkTableRate()
    local factor = Rides.pace() / RUN
    for paceIndex, pace in ipairs(WALK_TABLE_PACES) do
        if math.abs(factor - pace) < 0.001 then
            return WALK_TABLE_SWIM_MODES * (paceIndex - 1) + walkTableSwimMode + 1
                    + (walkTableSlowFall and WALK_TABLE_RATES_WITHOUT_SLOW_FALL or 0)
        end
    end
end

local function walkTableRow(map, from, to, rate)
    local walks = BearingsWalks and BearingsWalks[map]
    local rowsFrom = walks and walks.ways[from]
    local row = rowsFrom and rowsFrom[to]
    if row and walkTableAvoiding then
        local number = rate and row[3 * rate - 2]
        local line = number and number ~= 0 and walks.lines[number]
        if not (number == 0 or line and Rides.plain and Rides.plain(map, line.x, line.y)) then
            return nil, walks
        end
    end
    return row, walks
end

local function flightLengths(map, nodes, start)
    local flights, flightsFrom = BearingsRides[map].flights, {}
    for k = 1, #flights, 3 do
        local rows = flightsFrom[flights[k]] or {}
        flightsFrom[flights[k]] = rows
        rows[#rows + 1] = k
    end
    local bestLength, done, previous = {[start] = 0}, {}, {}
    while true do
        local current, currentLength
        for node, length in pairs(bestLength) do
            if not done[node] and (not currentLength or length < currentLength) then
                current, currentLength = node, length
            end
        end
        if not current then
            return bestLength, previous
        end
        done[current] = true
        for _, k in ipairs(flightsFrom[current] or {}) do
            local to, length = flights[k + 1], currentLength + flights[k + 2]
            if nodes[to] and length < (bestLength[to] or huge) then
                bestLength[to], previous[to] = length, current
            end
        end
    end
end

local function placeOfRow(row)
    return row[6] and {key = row[5], triangle = row[6], x = row[2], y = row[3]} or nil
end

local function isPlaceOfRow(place, row)
    return place.key == row[5] and place.triangle == row[6] and place.x == row[2] and place.y == row[3]
end

function Rides.walk(map, from, to, fromPlace, toPlace)
    local rate = walkTableRate()
    local row, walks = walkTableRow(map, from, to, rate)
    if not (rate and row) then
        return nil
    end
    local data = BearingsRides and BearingsRides[map]
    local fromRow = data and (data.nodes[from] or data.stops and data.stops[from])
    local toRow = data and (data.nodes[to] or data.stops and data.stops[to])
    if (fromPlace and not (fromRow and isPlaceOfRow(fromPlace, fromRow))) or (toPlace and not (toRow and isPlaceOfRow(toPlace, toRow))) then
        return nil
    end
    local number = row[3 * rate - 2]
    if number == 0 then
        return false
    end
    local line = walks.lines[number]
    return {found = true, n = #line.x, x = line.x, y = line.y, length = row[3 * rate - 1], cost = row[3 * rate],
            jumps = #line.jumpX, jumpX = line.jumpX, jumpY = line.jumpY, talls = #line.tallX, tallX = line.tallX, tallY = line.tallY,
            lifts = #line.liftX, liftX = line.liftX, liftY = line.liftY}
end

function Rides.ends(map, place, backward)
    local rate = walkTableRate()
    local data = BearingsRides and BearingsRides[map]
    local ends = BearingsWalks and BearingsWalks[map] and BearingsWalks[map].ends
    local paceIndex = rate and ((rate - 1) % WALK_TABLE_RATES_WITHOUT_SLOW_FALL - (rate - 1) % WALK_TABLE_SWIM_MODES)
            / WALK_TABLE_SWIM_MODES + 1
    if not (rate and data and ends and Rides.pace() == WALK_TABLE_PACES[paceIndex] * RUN)
            or walkTableAvoiding and not (Rides.plain and Rides.plain(map, nil, nil, place.key)) then
        return nil
    end
    local node
    for _, kind in ipairs({"nodes", "stops"}) do
        for id, row in pairs(data[kind] or {}) do
            if not node and isPlaceOfRow(place, row) then
                node = id
            end
        end
    end
    local numbers = node and ends.nodes[node]
    local bytes = numbers and ends.vectors[numbers[(backward and 2 * WALK_TABLE_RATES_WITHOUT_SLOW_FALL or 0) + rate]]
    if not bytes then
        return nil
    end
    local lengths, values = {}, ends.values
    for row = 1, #bytes / 2 do
        local high, low = bytes:byte(2 * row - 1, 2 * row)
        local index = (high - END_DIGIT_FIRST_BYTE) * END_DIGIT_BASE + low - END_DIGIT_FIRST_BYTE
        if high < END_DIGIT_FIRST_BYTE or low < END_DIGIT_FIRST_BYTE or index > #values then
            return nil
        end
        lengths[row] = index > 0 and values[index]
    end
    return lengths
end

local stopsByTile = {}
function Rides.stops(map, key)
    local byTile = stopsByTile[map]
    if not byTile then
        byTile = {}
        local data = BearingsRides and BearingsRides[map]
        for _, kind in ipairs(data and {"nodes", "stops"} or {}) do
            for id, row in pairs(data[kind] or {}) do
                if row[6] then
                    byTile[row[5]] = byTile[row[5]] or {}
                    byTile[row[5]][id] = placeOfRow(row)
                end
            end
        end
        stopsByTile[map] = byTile
    end
    return byTile[key]
end

local function walkBetween(from, to)
    local row = walkTableRow(from.map, from.id, to.id, walkTableRate())
    local walk = row and Rides.walk(from.map, from.id, to.id)
    if walk or walk == false then
        return walk and walk.cost
    end
    return WALK_DETOUR_FACTOR * distance(from.x, from.y, to.x, to.y)
end

local function addRides(network, nodeAt, travelSpeed)
    local isGhost = UnitIsGhost and UnitIsGhost("player")
    for _, node in ipairs(network.nodes) do
        local data = BearingsRides[node.map]
        if data.nodes[node.id] and not isGhost then
            local lengths, previous = flightLengths(node.map, nodeAt[node.map], node.id)
            for to, length in pairs(lengths) do
                if to ~= node.id then
                    node.rides[#node.rides + 1] = {from = node, to = nodeAt[node.map][to], previous = previous,
                            cost = (FLIGHT_BOARD_SECONDS + length / (Rides.speed() * YD)) * travelSpeed}
                end
            end
        end
        local boats = data.boats or {}
        for k = 1, #boats, 5 do
            local to = boats[k] == node.id and nodeAt[boats[k + 2]] and nodeAt[boats[k + 2]][boats[k + 1]]
            if to then
                node.rides[#node.rides + 1] = {from = node, to = to, cost = (boats[k + 3] + boats[k + 4]) * travelSpeed,
                                               wait = boats[k + 4]}
            end
        end
    end
end

function Rides.aim(network, gx, gy)
    local nodes, done = network.nodes, {}
    local goalTarget = network.targets[network.goalSide]
    goalTarget.x, goalTarget.y = gx, gy
    for _, target in pairs(network.targets) do
        target.hubs = {}
    end
    for _, node in ipairs(nodes) do
        node.rest, node.isHub = node.target == goalTarget and distance(node.x, node.y, gx, gy) or huge, nil
    end
    for _ = 1, #nodes do
        local current
        for _, node in ipairs(nodes) do
            if not done[node] and (not current or node.rest < current.rest) then
                current = node
            end
        end
        done[current] = true
        for _, node in ipairs(nodes) do
            local rest = node.target == current.target and current.rest + distance(node.x, node.y, current.x, current.y) or huge
            if not done[node] and rest < node.rest then
                node.rest, node.isHub = rest, nil
            end
        end
        for _, ride in ipairs(current.ridesTo) do
            if ride.cost + current.rest < ride.from.rest then
                ride.from.rest, ride.from.isHub = ride.cost + current.rest, true
            end
        end
    end
    for _, node in ipairs(nodes) do
        if node.isHub then
            table.insert(node.target.hubs, node)
        end
    end
end

function Rides.least(network, x, y)
    local least = huge
    for _, node in ipairs(network.nodes) do
        for _, ride in ipairs(node.target == network.targets[0] and node.rides or {}) do
            least = math.min(least, distance(x, y, node.x, node.y) + ride.cost + ride.to.rest)
        end
    end
    return least / (Rides.pace() * YD)
end

function Rides.network(map, goalMap, gx, gy, routesOf, onlyThisMap)
    local network, nodeAt = {targets = {}, nodes = {}, walk = walkBetween}, {}
    local side = 0
    local function addMap(nodeMap)
        local routes = BearingsRides and BearingsRides[nodeMap] and not nodeAt[nodeMap] and routesOf(nodeMap)
        if not routes then
            return
        end
        local target = {routes = routes, map = nodeMap, side = side, nodes = {}}
        network.targets[side], nodeAt[nodeMap], side = target, {}, side + 1
        for id, row in pairs(travelNodes(nodeMap)) do
            local place = placeOfRow(row)
            if place then
                local node = place
                node.id, node.map, node.name, node.boat, node.target = id, nodeMap, row[1], row[7], target
                node.number, node.rides, node.ridesTo = #network.nodes + 1, {}, {}
                network.nodes[node.number], nodeAt[nodeMap][id] = node, node
                target.nodes[node.key] = target.nodes[node.key] or {}
                table.insert(target.nodes[node.key], node)
            end
        end
    end
    addMap(map)
    for otherMap in pairs(BearingsRides or {}) do
        if not onlyThisMap then
            addMap(otherMap)
        end
    end
    local goalTarget
    for _, target in pairs(network.targets) do
        goalTarget = target.map == goalMap and target or goalTarget
    end
    if not (network.targets[0] and network.targets[0].map == map and goalTarget) then
        return nil
    end
    network.goalSide = goalTarget.side
    addRides(network, nodeAt, Rides.pace() * YD)
    for _, node in ipairs(network.nodes) do
        for _, ride in ipairs(node.rides) do
            table.insert(ride.to.ridesTo, ride)
        end
    end
    Rides.aim(network, gx, gy)
    return network
end

local TRANSPORT_STOP = 0
function Rides.dock(map, x, y, range)
    local data = BearingsRides and BearingsRides[map]
    local nearest, leastDistance = nil, range
    for stop, row in pairs(data and data.stops or {}) do
        local stopDistance = distance(x, y, row[2], row[3])
        if row[7] == TRANSPORT_STOP and row[6] and (stopDistance < leastDistance
                or stopDistance == leastDistance and (not nearest or stop < nearest)) then
            nearest, leastDistance = stop, stopDistance
        end
    end
    return nearest and Rides.entry(map, nearest)
end

function Rides.entry(map, node)
    local data = BearingsRides and BearingsRides[map]
    local row = data and (data.nodes[node] or data.stops and data.stops[node])
    return row and {node = node, map = map, name = row[1], x = row[2], y = row[3], boat = row[7], place = placeOfRow(row)}
end

function Rides.end_cost(travel)
    local extra = travel.extra
    return travel.cost + (extra and extra > 0 and extra < math.huge and extra or 0)
end

local RIDE_KINDS = {[0] = "transport", [1] = "portal", [2] = "tram"}

function Rides.steps(travel)
    local pace = Rides.pace() * YD
    local steps, walkedTo = {}, 0
    local function addWalk(cost)
        if cost >= pace then
            steps[#steps + 1] = {kind = "walk", seconds = cost / pace}
        end
    end
    for _, step in ipairs(travel.steps) do
        local ride = step.ride
        if ride then
            addWalk(step.cost - ride.cost - walkedTo)
            steps[#steps + 1] = {kind = ride.previous and "flight" or RIDE_KINDS[ride.from.boat] or "transport", seconds = ride.cost / pace,
                                 waitSeconds = ride.wait, from = ride.from.name, to = ride.to.name}
            walkedTo = step.cost
        end
    end
    addWalk(Rides.end_cost(travel) - walkedTo)
    return steps
end

function Rides.journey(map, travel)
    local pace = Rides.pace() * YD
    local journey = {seconds = travel.cost / pace, steps = Rides.steps(travel)}
    local endCost = Rides.end_cost(travel)
    local here, crossing
    for _, step in ipairs(travel.steps) do
        local ride = step.ride
        if ride and not journey.afterSeconds then
            journey.afterSeconds = (endCost - step.cost + ride.cost) / pace
        end
        if ride and ride.from.map ~= ride.to.map then
            local crossed = {from = Rides.entry(ride.from.map, ride.from.id), to = Rides.entry(ride.to.map, ride.to.id)}
            if crossing then
                crossing.nextRide = crossed
            else
                journey.crossing = crossed
                journey.beyondSeconds = (endCost - step.cost + ride.cost) / pace
            end
            crossing = crossed
        elseif ride and not crossing then
            local from = Rides.entry(map, ride.from.id)
            if not here then
                here = {from = from, path = {}}
            elseif here.to.node ~= from.node then
                from.how, from.route = "walk", Rides.walk(map, here.to.node, from.node) or nil
                here.path[#here.path + 1] = from
            end
            local node, at = ride.to.id, #here.path + 1
            here.to = Rides.entry(map, node)
            while node and node ~= ride.from.id do
                local entry = Rides.entry(map, node)
                entry.how = ride.previous and "fly" or "ride"
                table.insert(here.path, at, entry)
                node = ride.previous and ride.previous[node]
            end
        end
    end
    local nextNode, flightsOnly = nil, true
    for _, entry in ipairs(here and here.path or {}) do
        flightsOnly = flightsOnly and entry.how == "fly"
        nextNode = flightsOnly and entry or nextNode or entry
    end
    if here then
        here.next, journey.ride = nextNode, here
    end
    return journey
end

local linePiecesByMap = {}
function Rides.lines(map, from, to)
    local data = BearingsRides and BearingsRides[map]
    if not data then
        return nil
    end
    local index = linePiecesByMap[map]
    if not index then
        index = {}
        for _, rows in ipairs({data.flightlines or {}, data.boatlines or {}}) do
            for _, row in ipairs(rows) do
                local key = row[1] .. " " .. row[2]
                index[key] = index[key] or {}
                table.insert(index[key], row)
            end
        end
        linePiecesByMap[map] = index
    end
    return index[from .. " " .. to]
end

local takenNode
local function noteTakenNode(slot)
    local _, _, _, map = UnitPosition("player")
    takenNode, savedData().flight = nil, nil
    for _, entry in ipairs(Rides.slots(map)) do
        if entry.slot == slot and entry.node then
            takenNode = {map = map, node = entry.node, at = GetTime()}
        end
    end
end
if hooksecurefunc and TakeTaxiNode then
    hooksecurefunc("TakeTaxiNode", function(slot)
        pcall(noteTakenNode, slot)
    end)
end

local currentFlight
function Rides.flying(map, x, y, onFlight, clock)
    local data = BearingsRides and BearingsRides[map]
    if not data then
        currentFlight = nil
        return
    end
    local function nodeAtPlayer()
        local nearest, leastDistance
        for node, row in pairs(data.nodes) do
            local nodeDistance = distance(x, y, row[2], row[3])
            if nodeDistance <= AT_NODE_DISTANCE and (not leastDistance or nodeDistance < leastDistance
                    or (nodeDistance == leastDistance and node < nearest)) then
                nearest, leastDistance = node, nodeDistance
            end
        end
        return nearest, leastDistance
    end
    local saved = savedData()
    if onFlight and not currentFlight then
        local taken, kept = takenNode, saved.flight
        takenNode = nil
        local from = nodeAtPlayer()
        local to = taken and taken.map == map and GetTime() - taken.at <= TAKEN_NODE_SECONDS and data.nodes[taken.node]
                and taken.node or nil
        local resumed = not to and type(kept) == "table" and kept.map == map and data.nodes[kept.to] ~= nil
        if resumed then
            from, to = data.nodes[kept.from] and kept.from or nil, kept.to
        end
        currentFlight = {map = map, from = from, began = clock, to = to, resumed = resumed or nil}
        saved.flight = to and {map = map, from = from, to = to} or nil
    elseif not onFlight and not currentFlight then
        saved.flight = nil
    elseif not onFlight then
        local flight = currentFlight
        local to, toDistance = nodeAtPlayer()
        local from = flight.map == map and not flight.resumed and flight.from
        local seconds = clock - flight.began
        currentFlight, saved.flight = nil, nil
        if from and to and from ~= to and seconds > 5 then
            local length = flightLengths(map, knownFlightNodes(map), from)[to]
            if length and length / YD >= MIN_FLIGHT_YARDS_PER_SECOND * seconds and length / YD <= MAX_FLIGHT_YARDS_PER_SECOND * seconds then
                local saved = savedData()
                saved.yards, saved.seconds = (saved.yards or 0) + length / YD, (saved.seconds or 0) + seconds
            end
        end
        local takenRow = flight.map == map and flight.to and data.nodes[flight.to]
        if takenRow and distance(x, y, takenRow[2], takenRow[3]) <= LANDED_NODE_DISTANCE then
            return placeOfRow(takenRow)
        end
        return to and toDistance <= LANDED_NODE_DISTANCE and placeOfRow(data.nodes[to]) or nil
    end
end

function Rides.forget_travel()
    currentFlight, bindCast = nil, nil
end

function Rides.landing(map)
    local flight = currentFlight
    local nodes = flight and flight.map == map and flight.to and BearingsRides[map].nodes
    if not nodes then
        return nil
    end
    local function nodeEntry(node)
        local row = nodes[node]
        return {node = node, name = row[1], x = row[2], y = row[3], place = placeOfRow(row)}
    end
    local nodesAfterStart = {}
    if flight.from and flight.from ~= flight.to then
        local _, previous = flightLengths(map, knownFlightNodes(map), flight.from)
        local node = flight.to
        while node and node ~= flight.from do
            table.insert(nodesAfterStart, 1, nodeEntry(node))
            node = previous[node]
        end
        nodesAfterStart = node and nodesAfterStart or {}
    end
    return nodeEntry(flight.to), flight.from and nodeEntry(flight.from), nodesAfterStart
end

return Rides
