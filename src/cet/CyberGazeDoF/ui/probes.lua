-- Diagnostic probes run from the settings menu. Results go to the log.
local Log = require("core/log")
local Registry = require("core/registry")
local Camera = require("game/camera")
local Raycast = require("game/raycast")
local Gating = require("game/gating")

local Probes = { gazeLeft = 0, gazeT = 0 }

function Probes.api()
    Log.try("camera FOV (deg)", function() return Camera.fovDegrees() end)
    Log.try("camera basis", function()
        local p, f = Camera.basis()
        return string.format("pos %.1f,%.1f,%.1f via %s", p.x, p.y, p.z, Camera.posSource),
               string.format("fwd %.2f,%.2f,%.2f", f.x, f.y, f.z)
    end)
    Log.try("display resolution", function() local w, h = GetDisplayResolution(); return w, h end)
    Log.try("centre ray", function()
        local p, f = Camera.basis()
        local d, g = Raycast.distance(p, f, 150)
        return d and string.format("%.2f m", d) or "no hit", g
    end)
    Log.try("depth buffer (centre)", function()
        local Depth = require("game/depth")
        if not Depth.available() then return "plugin native not found" end
        local p, f = Camera.basis()
        local d = Raycast.distance(p, f, 150)
        Depth.raw(0.5, 0.5) -- wakes the readback; the value arrives a few frames later
        return string.format("raw %s, ray %s, learned near %.5f (%d samples)", tostring(Depth.lastRaw), d and string.format("%.2f m", d) or "none", Depth.near, Depth.samples)
    end)
    Log.try("graphics DoF option", function()
        return Game.GetSettingsSystem():GetVar("/graphics/basic", "DepthOfField"):GetValue()
    end)
    local dof, gaze = Registry.active("dof"), Registry.active("gaze")
    Log.info("active DoF backend: " .. (dof and dof.id or "none") .. ", gaze backend: " .. (gaze and gaze.id or "none"))
end

function Probes.gating()
    Log.try("gating state", function() return Gating.dump() end)
end

function Probes.startGazeSample()
    Probes.gazeLeft, Probes.gazeT = 20, 0
end

-- Call from onUpdate. Logs 20 gaze readings, one every 0.2 s.
function Probes.update(dt)
    if Probes.gazeLeft <= 0 then return end
    Probes.gazeT = Probes.gazeT + dt
    if Probes.gazeT < 0.2 then return end
    Probes.gazeT = 0
    Probes.gazeLeft = Probes.gazeLeft - 1
    local gaze = Registry.active("gaze")
    if not gaze then Log.info("gaze sample: no gaze backend"); Probes.gazeLeft = 0; return end
    local ok, s = pcall(gaze.sample)
    if ok and s then
        Log.info(string.format("gaze sample (%s): valid=%s x=%s y=%s", gaze.id, tostring(s.valid),
            s.x and string.format("%.3f", s.x) or "-", s.y and string.format("%.3f", s.y) or "-"))
    else
        Log.error("gaze sample failed: " .. tostring(s))
    end
end

return Probes
