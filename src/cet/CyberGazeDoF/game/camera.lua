-- Camera pose and screen-point-to-ray maths. Plain Lua tables {x,y,z} are used for maths; Vector4 only at the game boundary.
local Config = require("core/config")
local Camera = { posSource = "?" }

local function cross(a, b)
    return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end

local function norm(v)
    local l = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    if l < 1e-6 then return { x = 0, y = 1, z = 0 } end
    return { x = v.x / l, y = v.y / l, z = v.z / l }
end

local function eyePos()
    local ok, p = pcall(function()
        return Game.GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    end)
    if ok and p ~= nil then
        Camera.posSource = "camera component"
        return { x = p.x, y = p.y, z = p.z }
    end
    local pp = Game.GetPlayer():GetWorldPosition()
    Camera.posSource = "player + 1.6 m (fallback)"
    return { x = pp.x, y = pp.y, z = pp.z + 1.6 }
end

-- Returns eye position, forward, right, up (all {x,y,z}). Read as late in the frame as possible,
-- after CyberEye2077 has rotated the camera.
function Camera.basis()
    local cs = Game.GetCameraSystem()
    local f = cs:GetActiveCameraForward()
    local fwd = norm({ x = f.x, y = f.y, z = f.z })
    local right = norm({ x = fwd.y, y = -fwd.x, z = 0 })   -- cross(forward, world up)
    local up = cross(right, fwd)
    return eyePos(), fwd, right, up
end

function Camera.fovDegrees()
    return Game.GetCameraSystem():GetActiveCameraFOV()
end

local function aspect()
    local ok, w, h = pcall(function() return GetDisplayResolution() end)
    if ok and type(w) == "number" and type(h) == "number" and h > 0 then return w / h end
    return 3440 / 1440
end

-- sx, sy normalized screen position (0..1, y down) -> world-space unit direction.
function Camera.screenDir(sx, sy, fwd, right, up)
    local a = aspect()
    local half = math.tan(math.rad(Camera.fovDegrees()) * 0.5)
    local tx, ty
    if Config.fovIsVertical then ty = half; tx = half * a else tx = half; ty = half / a end
    local nx = (sx - 0.5) * 2.0
    local ny = (0.5 - sy) * 2.0
    return norm({
        x = fwd.x + right.x * nx * tx + up.x * ny * ty,
        y = fwd.y + right.y * nx * tx + up.y * ny * ty,
        z = fwd.z + right.z * nx * tx + up.z * ny * ty,
    })
end

return Camera
