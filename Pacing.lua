local _, addon = ...
local Route = addon.Course

local SPEED_STEPS = {
    {name = "Less CPU", moving = 2, waiting = 4},
    {name = "A bit less CPU", moving = 3.5, waiting = 7},
    {name = "Balanced", moving = 5, waiting = 10},
    {name = "A bit more CPU", moving = 10, waiting = 16},
    {name = "More CPU", moving = 15, waiting = 20},
}
local BALANCED_STEP = 3
local AUTO_LIMITS_MS, FIRST_AUTO_LEVEL = {2, 3.5, 5, 7, 10}, 3
local COMBAT_MS, BACKGROUND_MS, IDLE_MS = 4, 3, 2
local FULL_SPEED_FRAME_MS, MOST_SLOW_CLIENT_FACTOR = 20, 1.6
local TARGET_FRAME_MS, JUDGED_FRAMES, JUDGED_RETRY_FRAMES, FRAMES_PER_IGNORED = 16.9, 30, 6, 6
local QUIET_WORK_MS = 3
local FIRST_RETRY_SECONDS, MOST_RETRY_SECONDS, SECONDS_PER_RETRY_MEAN = 15, 120, 5
local MOST_SLOW_GAME_MEANS = 4
local LEAST_JOB_MS = 1
local CLIENT_FRAME_RISE, CLIENT_FRAME_FALL, MOST_CLIENT_FRAME_SAMPLE_MS = 0.5, 0.05, 200
local PART_WORK = 40
local COLLECT_GROWTH_KIB, COLLECT_CYCLES, MAX_COLLECT_FRAMES = 32 * 1024, 2, 300
local LONG_WORK_MS, VERY_LONG_WORK_MS = 8, 16

local Budget = {}
addon.Pacing = Budget

local clientFrameMs, frameBegan, beforeJobMs, throughJobMs, drawMs, spentMs = 1000 / 60, 0, 0, 0, 0, 0
local counts = {frames = 0, long = 0, veryLong = 0, longestPart = 0}
local plansByReason = {}
local worked, quiet = {}, {}
local failures, zoneOfFailures, workedMeans = {}, nil, 0
local gameIsSlow, slowGameMeans, lowestLevelFailed, provenLevel, isRetry = false, 0, false, nil, false
local clockSeconds, autoWorkedToLimit = 0, false

local function isReadable(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

function Budget.speed()
    local speed = GetUnitSpeed and GetUnitSpeed("player")
    if not isReadable(speed) or type(speed) ~= "number" then
        return nil
    end
    return speed
end

function Budget.in_combat()
    return (UnitAffectingCombat and UnitAffectingCombat("player")) or (InCombatLockdown and InCombatLockdown())
end

local function autoLevel()
    local level = type(BearingsOptions) == "table" and BearingsOptions.autoUpdateLevel
    return AUTO_LIMITS_MS[level] and level or FIRST_AUTO_LEVEL
end

local function keepAutoLevel(level)
    if type(BearingsOptions) == "table" then
        BearingsOptions.autoUpdateLevel = level
    end
end

local function chosenStep()
    local step = addon.Prefs and addon.Prefs.get("updateSpeed")
    return SPEED_STEPS[step] and step or nil
end

local function clearFrames(framesMs)
    for index = #framesMs, 1, -1 do
        framesMs[index] = nil
    end
end

local function meanOfShortest(framesMs)
    local sum, count = 0, #framesMs - math.floor(#framesMs / FRAMES_PER_IGNORED)
    for index = 1, count do
        sum = sum + framesMs[index]
    end
    return sum / count
end

local function meanOfMiddle(framesMs)
    local sum, skipped = 0, math.floor(JUDGED_FRAMES / 4)
    for index = skipped + 1, JUDGED_FRAMES - skipped do
        sum = sum + framesMs[index]
    end
    return sum / (JUDGED_FRAMES - 2 * skipped)
end

local function resultWhenFull(framesMs, frameMs, judgedFrames, resultOf)
    framesMs[#framesMs + 1] = frameMs
    if #framesMs < judgedFrames then
        return nil
    end
    table.sort(framesMs)
    local resultMs = resultOf(framesMs)
    clearFrames(framesMs)
    return resultMs
end

local function forgetFailuresOfOtherZone()
    local zone = GetRealZoneText and GetRealZoneText()
    if isReadable(zone) and zone ~= zoneOfFailures then
        failures, zoneOfFailures, lowestLevelFailed = {}, zone, false
    end
end

local function noteFailure(level)
    local wait = FIRST_RETRY_SECONDS
    if failures[level] then
        wait = math.min(math.max(2 * failures[level].wait, wait), MOST_RETRY_SECONDS)
    end
    failures[level] = {
        wait = wait,
        retryAt = clockSeconds + wait,
        retryAtMean = workedMeans + wait / SECONDS_PER_RETRY_MEAN,
        lastRetryAt = clockSeconds + MOST_RETRY_SECONDS,
    }
end

local function canTry(level)
    local failure = failures[level]
    return not failure or clockSeconds >= failure.lastRetryAt
        or (clockSeconds >= failure.retryAt and workedMeans >= failure.retryAtMean)
end

local function judgeQuietFrame(frameMs)
    local usualMs = resultWhenFull(quiet, frameMs, JUDGED_FRAMES, meanOfMiddle)
    if usualMs then
        gameIsSlow, slowGameMeans = usualMs > TARGET_FRAME_MS, 0
    end
end

local function judgeWorkedFrame(frameMs)
    local meanMs = resultWhenFull(worked, frameMs, isRetry and JUDGED_RETRY_FRAMES or JUDGED_FRAMES, meanOfShortest)
    if not meanMs then
        return
    end
    local level, isFastEnough = autoLevel(), meanMs <= TARGET_FRAME_MS
    workedMeans = workedMeans + 1
    isRetry = false
    forgetFailuresOfOtherZone()
    if gameIsSlow then
        slowGameMeans = slowGameMeans + 1
        gameIsSlow = not isFastEnough and slowGameMeans < MOST_SLOW_GAME_MEANS
        if not gameIsSlow and not isFastEnough then
            keepAutoLevel(1)
        end
    elseif lowestLevelFailed then
        lowestLevelFailed = not isFastEnough and not canTry(1)
    elseif not isFastEnough and provenLevel == level then
        provenLevel = nil
    elseif not isFastEnough then
        noteFailure(level)
        lowestLevelFailed = level == 1
        keepAutoLevel(math.max(level - 1, 1))
    else
        provenLevel = level
        if failures[level] then
            failures[level].wait = failures[level].wait / 2
        end
        if AUTO_LIMITS_MS[level + 1] and canTry(level + 1) then
            keepAutoLevel(level + 1)
            isRetry = failures[level + 1] ~= nil
        end
    end
end

local function usesBalanced()
    return gameIsSlow or lowestLevelFailed
end

function Budget.step_name(step)
    if SPEED_STEPS[step] then
        return SPEED_STEPS[step].name
    end
    return "Auto"
end

function Budget.highest_step()
    return #SPEED_STEPS
end

function Budget.auto_text()
    return usesBalanced() and SPEED_STEPS[BALANCED_STEP].name or AUTO_LIMITS_MS[autoLevel()] .. " ms"
end

function Budget.begin_frame(elapsed)
    frameBegan = debugprofilestop()
    clockSeconds = clockSeconds + elapsed
    if autoWorkedToLimit then
        judgeWorkedFrame(elapsed * 1000)
    elseif spentMs < QUIET_WORK_MS then
        judgeQuietFrame(elapsed * 1000)
    end
    autoWorkedToLimit = false
    local sample = math.min(math.max(elapsed * 1000 - spentMs, 0), MOST_CLIENT_FRAME_SAMPLE_MS)
    clientFrameMs = clientFrameMs + (sample > clientFrameMs and CLIENT_FRAME_RISE or CLIENT_FRAME_FALL) * (sample - clientFrameMs)
end

function Budget.begin_job()
    beforeJobMs = debugprofilestop() - frameBegan
end

function Budget.begin_draw()
    throughJobMs = debugprofilestop() - frameBegan
end

function Budget.end_frame()
    spentMs = debugprofilestop() - frameBegan
    drawMs = spentMs - throughJobMs
    counts.frames = counts.frames + 1
    if spentMs > LONG_WORK_MS then
        counts.long = counts.long + 1
    end
    if spentMs > VERY_LONG_WORK_MS then
        counts.veryLong = counts.veryLong + 1
    end
    return spentMs
end

local function limitOfFrame(need)
    if need == "idle" then
        return IDLE_MS
    end
    local isAuto = not chosenStep()
    if not isAuto then
        clearFrames(worked)
    end
    local step = SPEED_STEPS[chosenStep() or usesBalanced() and BALANCED_STEP]
    local movingMs = step and step.moving or AUTO_LIMITS_MS[autoLevel()]
    local waitingMs = step and step.waiting or movingMs
    if need == "background" then
        return math.min(BACKGROUND_MS, movingMs)
    elseif need == "urgent" then
        return waitingMs, isAuto
    elseif Budget.in_combat() then
        return math.min(COMBAT_MS, movingMs)
    end
    local slowClientFactor = step and math.min(math.max(clientFrameMs / FULL_SPEED_FRAME_MS, 1), MOST_SLOW_CLIENT_FACTOR) or 1
    return ((Budget.speed() or 1) > 0 and movingMs or waitingMs) * slowClientFactor, isAuto
end

function Budget.run(job, need)
    local frameMs, isJudged = limitOfFrame(need)
    local limitMs = math.max(frameMs - beforeJobMs - drawMs, LEAST_JOB_MS)
    local began = debugprofilestop()
    local partEnded, ok, result = began, nil, nil
    repeat
        Route.pauses = true
        ok, result = coroutine.resume(job, PART_WORK)
        Route.pauses = false
        local partBegan = partEnded
        partEnded = debugprofilestop()
        counts.longestPart = math.max(counts.longestPart, partEnded - partBegan)
    until not ok or coroutine.status(job) == "dead" or result == true or partEnded - began >= limitMs
    autoWorkedToLimit = isJudged and partEnded - began >= limitMs
    return ok, result, coroutine.status(job) == "dead"
end

local collectEnds, collectFrames, collectBase, collectRefused = 0, 0, nil, false
function Budget.collect()
    if collectRefused then
        return
    end
    if collectEnds == 0 then
        if collectBase and collectgarbage("count") - collectBase < COLLECT_GROWTH_KIB then
            return
        end
        collectEnds, collectFrames = COLLECT_CYCLES, 0
    end
    collectFrames = collectFrames + 1
    local began = debugprofilestop()
    repeat
        local ok, cycleDone = pcall(collectgarbage, "step", 0)
        if not ok then
            collectRefused = true
            return
        end
        if cycleDone == true then
            collectEnds = collectEnds - 1
        end
        if collectFrames >= MAX_COLLECT_FRAMES and collectEnds == COLLECT_CYCLES then
            collectRefused = true
            return
        end
        if collectEnds == 0 or collectFrames >= MAX_COLLECT_FRAMES then
            collectEnds, collectBase = 0, collectgarbage("count")
            return
        end
    until debugprofilestop() - began >= IDLE_MS
end

function Budget.note_plan(reason)
    plansByReason[reason] = (plansByReason[reason] or 0) + 1
end

function Budget.report()
    local reasons = {}
    for reason, count in pairs(plansByReason) do
        reasons[#reasons + 1] = reason .. " " .. count
    end
    table.sort(reasons)
    return string.format("Frames: %d, work over %d ms in %d, over %d ms in %d, longest part %.1f ms, client %.1f ms. "
            .. "Update speed: %s (auto: %s). Plans: %s.",
            counts.frames, LONG_WORK_MS, counts.long, VERY_LONG_WORK_MS, counts.veryLong, counts.longestPart, clientFrameMs,
            Budget.step_name(chosenStep()), Budget.auto_text(),
            #reasons > 0 and table.concat(reasons, ", ") or "none")
end
