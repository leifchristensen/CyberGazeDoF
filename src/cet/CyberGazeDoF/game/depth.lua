-- Scene depth at a screen point, read from the game's depth buffer by our RED4ext plugin (Game.CyberGazeDepthRaw).
-- The raw value is reversed-Z: 0 = infinitely far, larger = nearer, roughly raw = near / distance.
-- The camera's near-plane value is not known, so it is learned while playing by comparing the depth with the raycast
-- distance wherever both agree (see Depth.learn). First-person arms and weapon are drawn with a squeezed depth range, so
-- anything with raw depth above Config.viewModelRaw is reported as "view model" instead of a trustworthy distance.
local Config = require("core/config")
local Log = require("core/log")

local Depth = { near = Config.depthNear, samples = 0, lastLog = 0, fn = nil, missing = false, lastRaw = nil }

local function native()
    if Depth.fn then return Depth.fn end
    if Depth.missing then return nil end
    local ok, fn = pcall(function() return Game["CyberGazeDepthRaw"] end)
    if ok and type(fn) == "function" then Depth.fn = fn; return fn end
    Depth.missing = true
    return nil
end

function Depth.available() return native() ~= nil end

-- Returns raw depth at (x, y) in 0..1 screen coordinates, or nil when the plugin has no fresh value.
function Depth.raw(x, y)
    local fn = native()
    if not fn then return nil end
    local ok, v = pcall(fn, x, y)
    if not ok or type(v) ~= "number" or v < 0 then return nil end
    Depth.lastRaw = v
    return v
end

-- Returns kind, metres. kind: "far" (no geometry), "viewmodel" (arm/weapon), "world", or nil when unavailable.
function Depth.classify(raw)
    if raw == nil then return nil end
    if raw <= 1e-7 then return "far", Config.maxRay end
    if raw > Config.viewModelRaw then return "viewmodel", Config.viewModelFocus end
    local z = Depth.near / raw
    return "world", math.max(Config.minFocus, math.min(z, Config.maxRay))
end

-- Learns the near-plane constant from a raycast hit that the depth agrees with: near = raw * distance.
-- Slow average in log space; outliers (raycast hit something other than what is drawn there) are ignored.
function Depth.learn(raw, rayDist)
    if raw == nil or rayDist == nil or raw <= 1e-6 or rayDist < 1.0 or rayDist > 100.0 then return end
    local est = raw * rayDist
    local ratio = est / Depth.near
    if ratio < 0.5 or ratio > 2.0 then return end
    Depth.samples = Depth.samples + 1
    local a = (Depth.samples < 50) and 0.1 or 0.01
    Depth.near = math.exp(math.log(Depth.near) * (1 - a) + math.log(est) * a)
    local now = os.clock()
    if now - Depth.lastLog > 10 then
        Depth.lastLog = now
        Log.info(string.format("depth calibration: near=%.5f after %d samples (raw %.6f vs ray %.2f m)", Depth.near, Depth.samples, raw, rayDist))
    end
end

return Depth
