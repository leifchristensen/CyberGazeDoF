-- FUTURE: gaze straight from Tobii Stream Engine through CyberGazeDoF's own RED4ext plugin.
-- The plugin will register one global native returning { x, y, valid, timestamp }. Until then probe() fails
-- and the registry falls through to eyetrackedhud.
local B = { id = "tobii_native", label = "CyberGazeDoF Tobii plugin" }
local NAME = "CyberGazeDoF.GetGaze"

local function fn()
    local ok, f = pcall(function() return Game[NAME] end)
    if ok and type(f) == "function" then return f end
end

function B.probe()
    if fn() then return true, NAME end
    return false, NAME .. " not found"
end

function B.sample()
    local f = fn()
    if not f then return { valid = false } end
    local ok, g = pcall(f)
    if not ok or g == nil then return { valid = false } end
    return { valid = g.valid == true, x = g.x, y = g.y }
end

return B
