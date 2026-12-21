local _, addon = ...


local Band = {}
addon.Ribbon = Band

local YD = 60
local huge = math.huge
local SHORTEST = 5
local PER_RANGE = 2
local MAX_NAMEPLATES = 40
local ITEMS = {8149, 17202, 17626, 1251, 21519, 13289, 1180, 18904}
local REACH = 3
local TRUE_LEEWAY = 1.5
local FALSE_LEEWAY = 1.5
local ON_MAP = 1
local IN_HEIGHT = 1

local function isReadable(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

local function isNumber(value)
    return isReadable(value) and type(value) == "number"
end

local function readSpells(found)
    local count = {}
    local book = C_SpellBook
    if not (book and book.GetNumSpellBookSkillLines and C_Spell and C_Spell.GetSpellInfo and Enum and Enum.SpellBookSpellBank) then
        return
    end
    for line = 1, book.GetNumSpellBookSkillLines() or 0 do
        local lineInfo = book.GetSpellBookSkillLineInfo(line)
        local first, items = lineInfo and lineInfo.itemIndexOffset, lineInfo and lineInfo.numSpellBookItems
        if isNumber(first) and isNumber(items) then
            for slot = first + 1, first + items do
                local item = book.GetSpellBookItemInfo(slot, Enum.SpellBookSpellBank.Player)
                local spell = item and not item.isPassive and item.spellID
                local info = isNumber(spell) and C_Spell.GetSpellInfo(spell)
                local low, high = info and info.minRange, info and info.maxRange
                if isNumber(low) and isNumber(high) and high > SHORTEST then
                    local pair = low .. " " .. high
                    count[pair] = (count[pair] or 0) + 1
                    if count[pair] <= PER_RANGE then
                        found[#found + 1] = {spell = spell, min = low, max = high, name = info.name}
                    end
                end
            end
        end
    end
end

local function readItems(found)
    local missing = false
    for _, item in ipairs(ITEMS) do
        if C_Item and C_Item.RequestLoadItemDataByID then
            C_Item.RequestLoadItemDataByID(item)
        end
        local spell
        if C_Item and C_Item.GetItemSpell then
            spell = select(2, C_Item.GetItemSpell(item))
        end
        local info = isNumber(spell) and C_Spell.GetSpellInfo(spell)
        local low, high = info and info.minRange, info and info.maxRange
        if isNumber(low) and isNumber(high) and high > 0 then
            found[#found + 1] = {item = item, min = low, max = high, name = "item " .. item}
        else
            missing = true
            if isNumber(spell) and C_Spell.RequestLoadSpellData then
                C_Spell.RequestLoadSpellData(spell)
            end
        end
    end
    return missing
end

local RETRY_SECONDS = 2
local checks, waiting, madeAt
function Band.checks()
    if checks and waiting and GetTime() - madeAt >= RETRY_SECONDS then
        checks = nil
    end
    if not checks then
        local found = {}
        readSpells(found)
        local missing = readItems(found)
        table.sort(found, function(a, b)
            if a.max ~= b.max then
                return a.max < b.max
            end
            if a.min ~= b.min then
                return a.min < b.min
            end
            return (a.spell or -a.item) < (b.spell or -b.item)
        end)
        checks, waiting, madeAt = found, missing, GetTime()
    end
    return checks
end

local events = CreateFrame("Frame")
events:RegisterEvent("SPELLS_CHANGED")
events:RegisterEvent("GET_ITEM_INFO_RECEIVED")
events:SetScript("OnEvent", function(_, event)
    if event == "SPELLS_CHANGED" or waiting then
        checks = nil
    end
end)

local function answer(check, unit)
    local inRange
    if check.spell then
        inRange = C_Spell.IsSpellInRange(check.spell, unit)
    elseif C_Item and C_Item.IsItemInRange and not (InCombatLockdown and InCombatLockdown()) then
        inRange = C_Item.IsItemInRange(check.item, unit)
    end
    if not isReadable(inRange) then
        return nil
    end
    return inRange and true or false
end

local tokens = {"target", "mouseover"}
for i = 1, MAX_NAMEPLATES do
    tokens[#tokens + 1] = "nameplate" .. i
end

local function creatureOf(unit)
    local guid = UnitGUID(unit)
    if not isReadable(guid) or type(guid) ~= "string" then
        return nil
    end
    return tonumber(guid:match("^Creature%-[^-]+%-[^-]+%-[^-]+%-[^-]+%-(%d+)%-")), guid
end

local function units(map, x, y)
    local found, seen = {}, {}
    local spawns = BearingsSpawns and BearingsSpawns[map]
    if not spawns then
        return found
    end
    for _, unit in ipairs(tokens) do
        if UnitExists(unit) and not UnitIsPlayer(unit) and not UnitIsDeadOrGhost(unit) and not UnitPlayerControlled(unit)
                and not UnitCanAttack("player", unit) then
            local id, guid = creatureOf(unit)
            local spawn = id and spawns[id]
            if spawn and not seen[guid] then
                seen[guid] = true
                local name = UnitName(unit)
                found[#found + 1] = {unit = unit, name = isReadable(name) and name or "?", id = id, spawn = spawn,
                        dist = math.sqrt((spawn[1] / 10 - x / YD) ^ 2 + (spawn[2] / 10 - y / YD) ^ 2),
                        combat = UnitAffectingCombat(unit) and true or false}
            end
        end
    end
    return found
end

local function limitOf(near)
    if near.combat then
        return nil
    end
    local reach, d = near.spawn[4] / 10, near.dist
    local high, low, shortestTrue, longestFalse = huge, 0, huge, -huge
    for _, check in ipairs(Band.checks()) do
        local inRange = answer(check, near.unit)
        if inRange and check.item then
            local most = check.max + reach + REACH + TRUE_LEEWAY
            if most < d - ON_MAP then
                return nil
            end
            local near2 = d > ON_MAP and (d - ON_MAP) ^ 2 or 0
            local h = math.sqrt(most * most - near2) + IN_HEIGHT
            high = h < high and h or high
            shortestTrue = check.max < shortestTrue and check.max or shortestTrue
        elseif inRange == false and check.min == 0 then
            local least = check.max - FALSE_LEEWAY
            longestFalse = check.max > longestFalse and check.max or longestFalse
            if least > d + ON_MAP then
                local h = math.sqrt(least * least - (d + ON_MAP) ^ 2) - IN_HEIGHT
                low = h > low and h or low
            end
        end
    end
    if longestFalse >= shortestTrue or low > high or (low <= 0 and high == huge) then
        return nil
    end
    return {z = near.spawn[3] / 10, low = low, high = high, name = near.name, id = near.id}
end

local kept
function Band.measure(map, x, y, now)
    if kept and kept.map == map and kept.time == now and kept.x == x and kept.y == y then
        return kept.limits
    end
    local limits
    if not (IsFalling and IsFalling()) then
        for _, near in ipairs(units(map, x, y)) do
            local limit = limitOf(near)
            if limit then
                limits = limits or {}
                limits[#limits + 1] = limit
            end
        end
    end
    kept = {map = map, x = x, y = y, time = now, limits = limits}
    return limits
end

function Band.allows(limits, low, high)
    for _, limit in ipairs(limits) do
        local a, b = low - limit.z, high - limit.z
        if not ((a <= -limit.low and b >= -limit.high) or (a <= limit.high and b >= limit.low)) then
            return false
        end
    end
    return true
end

function Band.probe(map, x, y)
    if not map then
        return {"Floor: no position"}
    end
    local names = {}
    for _, check in ipairs(Band.checks()) do
        names[#names + 1] = string.format("%s %g-%g", tostring(check.name), check.min, check.max)
    end
    local lines = {string.format("Floor: spawns %s, checks: %s", BearingsSpawns and BearingsSpawns[map] and "yes" or "no",
            #names > 0 and table.concat(names, ", ") or "none")}
    for _, near in ipairs(units(map, x, y)) do
        local answers = {}
        for _, check in ipairs(Band.checks()) do
            local inRange = answer(check, near.unit)
            answers[#answers + 1] = string.format("%g:%s", check.max, inRange == nil and "-" or inRange and "T" or "F")
        end
        local limit = limitOf(near)
        local spawn = near.spawn
        lines[#lines + 1] = string.format("  %s (%d)%s: spawn %.1f %.1f %.1f, reach %.1f, %.1f yd away on the map, %s, %s", near.name,
                near.id, near.combat and ", in combat" or "", spawn[1] / 10, spawn[2] / 10, spawn[3] / 10, spawn[4] / 10, near.dist,
                table.concat(answers, " "), limit and string.format("height %.1f to %.1f yd from it", limit.low, limit.high) or "no limit")
    end
    return lines
end
