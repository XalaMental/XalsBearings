local addonName, addon = ...

local PREFIX = "Bearings"
local SEND_GAP_SECONDS = 10
local LOGIN_WAIT_SECONDS = 8
local REPLY_WAIT_MIN_SECONDS, REPLY_WAIT_SPREAD_SECONDS = 1, 4
local GROUP_CHANNELS = {GUILD = true, PARTY = true, RAID = true, INSTANCE_CHAT = true}

local lastSentAt = {}
local replyWaiting = {}
local told = false
local groupSize = 0

local function isReadableText(value)
    return not (issecretvalue and issecretvalue(value)) and type(value) == "string"
end

local function guarded(call)
    return function(...)
        pcall(call, ...)
    end
end

local function own()
    local getMetadata = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    return getMetadata and getMetadata(addonName, "Version")
end

local function parse(text)
    if type(text) ~= "string" or #text > 16 then
        return nil
    end
    local major, minor, patch = text:match("^(%d+)%.(%d+)%.(%d+)$")
    if not major then
        major, minor = text:match("^(%d+)%.(%d+)$")
        patch = "0"
    end
    if not major or #major > 3 or #minor > 3 or #patch > 3 then
        return nil
    end
    return {tonumber(major), tonumber(minor), tonumber(patch)}
end

local function newer(candidate, current)
    for part = 1, 3 do
        if candidate[part] ~= current[part] then
            return candidate[part] > current[part]
        end
    end
    return false
end

local function enabled()
    return addon.Prefs and addon.Prefs.get("enabled") and addon.Prefs.get("updates")
end

local function send(channel)
    local text = own()
    if not enabled() or not parse(text) then
        return
    end
    local now = GetTime()
    if lastSentAt[channel] and now - lastSentAt[channel] < SEND_GAP_SECONDS then
        return
    end
    lastSentAt[channel] = now
    local sendMessage = C_ChatInfo and C_ChatInfo.SendAddonMessage or SendAddonMessage
    if sendMessage then
        pcall(sendMessage, PREFIX, text, channel)
    end
end

local function sendToGroup()
    if not IsInGroup then
        return
    end
    if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        send("INSTANCE_CHAT")
    end
    if IsInRaid and IsInRaid(LE_PARTY_CATEGORY_HOME) then
        send("RAID")
    elseif IsInGroup(LE_PARTY_CATEGORY_HOME) then
        send("PARTY")
    end
end

local function sendToAll()
    if IsInGuild and IsInGuild() then
        send("GUILD")
    end
    sendToGroup()
end

local function replyLater(channel)
    if replyWaiting[channel] then
        return
    end
    replyWaiting[channel] = true
    C_Timer.After(REPLY_WAIT_MIN_SECONDS + math.random() * REPLY_WAIT_SPREAD_SECONDS, guarded(function()
        if replyWaiting[channel] then
            replyWaiting[channel] = nil
            send(channel)
        end
    end))
end

local function heard(text, channel)
    local theirs, mine = parse(text), parse(own())
    if not theirs or not mine or not enabled() then
        return
    end
    if newer(mine, theirs) then
        if GROUP_CHANNELS[channel] then
            replyLater(channel)
        end
        return
    end
    replyWaiting[channel] = nil
    if newer(theirs, mine) and not told then
        told = true
        print(string.format("|cff66ccffXal's Bearings|r %s is out: a player in your guild or group has it. "
                .. "You have %s. Update it from CurseForge.", text, own()))
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:SetScript("OnEvent", guarded(function(_, event, prefix, text, channel)
    if event == "CHAT_MSG_ADDON" then
        if isReadableText(prefix) and isReadableText(text) and isReadableText(channel) and prefix == PREFIX then
            heard(text, channel)
        end
    elseif event == "PLAYER_LOGIN" then
        local register = C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix or RegisterAddonMessagePrefix
        if register then
            pcall(register, PREFIX)
        end
        groupSize = GetNumGroupMembers and GetNumGroupMembers() or 0
        C_Timer.After(LOGIN_WAIT_SECONDS, guarded(sendToAll))
    else
        local size = GetNumGroupMembers and GetNumGroupMembers() or 0
        if size > groupSize then
            sendToGroup()
        end
        groupSize = size
    end
end))
