-- INTERIM: gaze from the Eye-Tracked HUD mod's plugin. That plugin connects to Tobii Stream Engine once the game
-- reaches its Running state and binds one global native, GetTobiiGaze(), returning a Vector2 in 0..1 (y down),
-- or (-1,-1) when the tracker is missing. It gives no timestamp and no separate valid flag.
-- Remove once tobii_native ships.
local B = { id = "eyetrackedhud", label = "Eye-Tracked HUD plugin" }

local function fn()
    local ok, f = pcall(function() return Game.GetTobiiGaze end)
    if ok and type(f) == "function" then return f end
end

function B.probe()
    if fn() then return true, "GetTobiiGaze" end
    return false, "GetTobiiGaze not found"
end

function B.sample()
    local f = fn()
    if not f then return { valid = false } end
    local ok, g = pcall(f)
    if not ok or g == nil then return { valid = false } end
    -- Vector2 fields are capitalised (X, Y) in the game's types; accept lowercase too.
    local x, y = g.X, g.Y
    if x == nil then x = g.x end
    if y == nil then y = g.y end
    if x == nil or y == nil or x ~= x or y ~= y then return { valid = false } end
    if x < 0 or y < 0 or x > 1 or y > 1 then return { valid = false, x = x, y = y } end
    return { valid = true, x = x, y = y }
end

return B
