local _, addon = ...

local Mover = {}
addon.Shifter = Mover

function Mover.keptAnchor(key)
    local anchor = addon.Prefs.get(key)
    if type(anchor) == "table" and type(anchor[1]) == "string" and type(anchor[2]) == "string" and type(anchor[3]) == "number"
            and type(anchor[4]) == "number" then
        return anchor
    end
end

function Mover.keepOnScreen(frame)
    local left, bottom, width, height = frame:GetRect()
    local screenWidth, screenHeight = UIParent:GetWidth(), UIParent:GetHeight()
    local scale = frame:GetScale() or 1
    if left and bottom and width and height and screenWidth and screenHeight then
        left, bottom, width, height = left * scale, bottom * scale, width * scale, height * scale
        local x = math.max(0, math.min(left, screenWidth - width))
        local y = math.max(0, math.min(bottom, screenHeight - height))
        if x ~= left or y ~= bottom then
            frame:ClearAllPoints()
            frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
        end
    end
end

function Mover.unlockActive()
    local ellesmere = EllesmereUI
    if type(ellesmere) ~= "table" then
        return false
    elseif ellesmere.IsUnlockModeActive then
        local ok, active = pcall(ellesmere.IsUnlockModeActive, ellesmere)
        return ok and active == true
    end
    return ellesmere._unlockActive == true
end

function Mover.watchEditMode(owner, onChange)
    local ok, open = pcall(function()
        EventRegistry:RegisterCallback("EditMode.Enter", function()
            onChange(true)
        end, owner)
        EventRegistry:RegisterCallback("EditMode.Exit", function()
            onChange(false)
        end, owner)
        return EditModeManagerFrame and EditModeManagerFrame:IsShown() and true or false
    end)
    return ok and open or false
end

function Mover.unlockElement(owner, element)
    local ellesmere = EllesmereUI
    if not (type(ellesmere) == "table" and ellesmere.RegisterUnlockElements and ellesmere.MakeUnlockElement) then
        return
    end
    ellesmere:RegisterUnlockElements({ellesmere.MakeUnlockElement({
        key = element.key,
        label = element.label,
        group = "Bearings",
        order = element.order,
        ownsPosition = true,
        noSpecLayout = true,
        noResize = true,
        getFrame = element.frame,
        getSize = element.size,
        isHidden = element.hidden,
        savePos = function(_, point, relativePoint, x, y)
            if element.frame() and type(point) == "string" and type(x) == "number" and type(y) == "number" then
                addon.Prefs.set(element.option, {point, type(relativePoint) == "string" and relativePoint or point, x, y})
                if not ellesmere._unlockActive then
                    element.place()
                end
            end
        end,

        loadPos = function()
            local frame, anchor = element.frame(), element.anchor()
            if not anchor and frame then
                local x, y = frame:GetCenter()
                local screenX, screenY = UIParent:GetCenter()
                if x and y and screenX and screenY then
                    anchor = {"CENTER", "CENTER", x - screenX, y - screenY}
                end
            end
            return anchor and {point = anchor[1], relPoint = anchor[2], x = anchor[3], y = anchor[4]} or nil
        end,
        clearPos = function()
            addon.Prefs.set(element.option, nil)
            if element.frame() and not ellesmere._unlockActive then
                element.place()
            end
        end,
        applyPos = function()
            if element.frame() then
                element.place()
            end
        end,
    })})

    if ellesmere.RegisterUnlockModeListener then
        local keptAtStart
        ellesmere:RegisterUnlockModeListener(owner, function(active, closeAction)
            if active then
                keptAtStart = {addon.Prefs.get(element.option)}
                return
            end
            if closeAction == "discard" and keptAtStart then
                addon.Prefs.set(element.option, keptAtStart[1])
            end
            keptAtStart = nil
            local frame = element.frame()
            if frame and frame:IsShown() then
                element.place()
            end
        end)
    end
end
