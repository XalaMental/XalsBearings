local maps = {{0, 513, 513, 48652541, 2, 3703437994, 206}, {1, 714, 713, 58891465, 2, 3615413806, 272}, {2991, 25, 25, 2146642, 2, 1717061340, 0}}
local byte = string.byte
local frame, busy

local function say(line)
    print("|cff66ccffXal's Bearings|r probe: " .. line)
end

local function sum_of(text, plain)
    local size = plain and #text or #text - 4
    local a, b, at = 1, 0, 1
    for i = 1, size - 7, 8 do
        local b1, b2, b3, b4, b5, b6, b7, b8 = byte(text, i, i + 7)
        b = (b + 8 * (a + b1) + 7 * b2 + 6 * b3 + 5 * b4 + 4 * b5 + 3 * b6 + 2 * b7 + b8) % 65521
        a = (a + b1 + b2 + b3 + b4 + b5 + b6 + b7 + b8) % 65521
        at = i + 8
    end
    for i = at, size do
        a = (a + byte(text, i)) % 65521
        b = (b + a) % 65521
    end
    if plain then
        return b * 65536 + a, true
    end
    local s1, s2, s3, s4 = byte(text, size + 1, size + 4)
    return b * 65536 + a, s1 * 16777216 + s2 * 65536 + s3 * 256 + s4 == b * 65536 + a
end

SLASH_BEARINGSPROBE1 = "/bearingsprobe"
local function isOff()
    return type(BearingsOptions) == "table" and BearingsOptions.enabled == false
end
SlashCmdList.BEARINGSPROBE = function()
    if isOff() then
        say("Bearings is off.")
        return
    end
    if busy then
        say("the check is in work.")
        return
    end
    local texts, sums, wrong, faults, bytes = {}, {}, {}, 0, 0
    local function fault(line)
        faults = faults + 1
        if faults <= 5 then
            wrong[faults] = line
        end
    end
    for _, row in ipairs(maps) do
        local map, keys, size = row[1], {}, 0
        local tiles = type(BearingsData) == "table" and type(BearingsData[map]) == "table" and BearingsData[map] or {}
        for key in pairs(tiles) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            for part = 1, 3 do
                local text = type(tiles[key]) == "table" and tiles[key][part]
                if type(text) == "string" and #text >= 4 then
                    size = size + #text
                    texts[#texts + 1] = {map, key, part, text}
                else
                    fault(string.format("map %d, tile %d: text %d is no text of a tile.", map, key, part))
                end
            end
        end
        local far, graphs = type(BearingsFar) == "table" and type(BearingsFar[map]) == "table" and BearingsFar[map] or {}, {}
        for key in pairs(far) do
            if type(key) == "number" then
                graphs[#graphs + 1] = key
            end
        end
        table.sort(graphs)
        for _, key in ipairs(graphs) do
            local text = far[key]
            if type(text) == "string" and #text >= 4 then
                size = size + #text
                texts[#texts + 1] = {map, key, 4, text}
            else
                fault(string.format("map %d, tile %d: the gate graph is no text.", map, key))
            end
        end
        local heights, stacked = type(BearingsHeights) == "table" and type(BearingsHeights[map]) == "table" and BearingsHeights[map] or {}, {}
        for key in pairs(heights) do
            stacked[#stacked + 1] = key
        end
        table.sort(stacked)
        for _, key in ipairs(stacked) do
            local text = heights[key]
            if type(text) == "string" then
                size = size + #text
                texts[#texts + 1] = {map, key, 5, text}
            else
                fault(string.format("map %d, tile %d: the heights are no text.", map, key))
            end
        end
        if type(BearingsMapCode) == "string" and #BearingsMapCode >= 4 then
            size = size + #BearingsMapCode
            texts[#texts + 1] = {map, 0, 6, BearingsMapCode}
        else
            fault(string.format("map %d: the tables of the code of the packed maps are no text.", map))
        end
        sums[map] = 0
        bytes = bytes + size
        say(string.format("map %d has %d of %d tiles, %d of %d gate graphs, %d of %d tiles with heights and %d of %d bytes.", map,
                #keys, row[2], #graphs, row[3], #stacked, row[7], size, row[4]))
        if #keys ~= row[2] or #graphs ~= row[3] or #stacked ~= row[7] or size ~= row[4] then
            fault(string.format("map %d: the client did not read each data file completely.", map))
        end
        if far.form ~= row[5] then
            fault(string.format("map %d: the form of the gate graph is %s in place of %d.", map, tostring(far.form), row[5]))
        end
    end
    local at = 0
    local function step()
        local began = debugprofilestop()
        repeat
            at = at + 1
            local row = texts[at]
            if not row then
                return true
            end
            local text = row[4]
            local name = row[3] == 6 and "the tables of the code" or row[3] == 5 and "the heights" or row[3] == 4 and "the gate graph"
                    or "text " .. row[3]
            if row[3] == 2 or row[3] == 4 or row[3] == 5 then
                local ok, unzippedText = pcall(function()
                    return C_EncodingUtil.DecompressString(text, Enum.CompressionMethod.Zlib)
                end)
                text = ok and type(unzippedText) == "string" and #unzippedText >= 4 and unzippedText
            end
            local sum, whole = 0, false
            if text then
                sum, whole = sum_of(text, row[3] == 5)
            end
            local weight = row[3] == 6 and 32769 or row[3] == 5 and 24577 + row[2] or row[3] == 4 and 8193 + row[2]
                    or row[3] == 3 and 16385 + row[2] or 2 * row[2] + row[3]
            sums[row[1]] = (sums[row[1]] + weight * sum) % 4294967296
            if not text then
                fault(string.format("map %d, tile %d: %s does not unpack with the zlib of the client.", row[1], row[2], name))
            elseif not whole then
                fault(row[3] == 6 and string.format("map %d: the tables of the code do not agree with their check sum.", row[1])
                        or string.format("map %d, tile %d: %s does not agree with its check sum.", row[1], row[2], name))
            end
        until debugprofilestop() - began >= 5
    end
    busy = true
    frame = frame or CreateFrame("Frame")
    frame:SetScript("OnUpdate", function()
        if isOff() then
            frame:SetScript("OnUpdate", nil)
            busy = false
            return
        end
        local ok, done = pcall(step)
        if ok and not done then
            return
        end
        frame:SetScript("OnUpdate", nil)
        busy = false
        if not ok then
            say("the check stopped with an error: " .. tostring(done))
            return
        end
        for _, row in ipairs(maps) do
            if sums[row[1]] ~= row[6] then
                fault(string.format("map %d: the sum of the check sums is %.0f in place of %.0f.", row[1], sums[row[1]], row[6]))
            end
        end
        if faults == 0 then
            say(string.format("ok: the client read %d bytes of %d texts correctly.", bytes, #texts))
        else
            say(string.format("the data is not the data of the build (faults: %d).", faults))
            for _, line in ipairs(wrong) do
                say(line)
            end
        end
    end)
end
