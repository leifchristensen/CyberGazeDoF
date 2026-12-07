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

-- Ray scan: after a 6 s delay (close the menu and look at the target), fires the gaze ray 3 times, 1 s apart,
-- against many collision groups and logs what each one hits. Shows whether the arm/weapon can be hit at all.
local SCAN_GROUPS = { "Static", "Terrain", "Dynamic", "Vehicle", "Water", "Player", "PlayerHitbox", "Interaction",
    "Collider", "Destructible", "Debris", "Projectile", "Shooting", "Ragdoll", "NPCTrace", "NPCCollision", "Cloth", "Particle" }
local scan = { delay = 0, shots = 0, t = 0 }

function Probes.startRayScan()
    scan.delay, scan.shots, scan.t = 6.0, 3, 0
end

local function runScan(n)
    local Gaze = Registry.active("gaze")
    local sx, sy, src = 0.5, 0.5, "screen centre"
    local s = Gaze and Gaze.sample()
    if s and s.valid then sx, sy, src = s.x, s.y, "gaze" end
    local pos, fwd, right, up = Camera.basis()
    local dir = Camera.screenDir(sx, sy, fwd, right, up)
    Log.info(string.format("ray scan %d: %s %.3f,%.3f  weaponDrawn=%s  origin %.2f,%.2f,%.2f", n, src, sx, sy,
        tostring(Gating.weaponDrawn()), pos.x, pos.y, pos.z))
    local from = Vector4.new(pos.x, pos.y, pos.z, 1.0)
    local to = Vector4.new(pos.x + dir.x * 50, pos.y + dir.y * 50, pos.z + dir.z * 50, 1.0)
    local sq = Game.GetSpatialQueriesSystem()
    for _, g in ipairs(SCAN_GROUPS) do
        local ok, hit, res = pcall(function() return sq:SyncRaycastByCollisionGroup(from, to, g, false, false) end)
        if not ok then
            Log.info("  " .. g .. ": ERROR " .. tostring(hit))
        elseif hit and res ~= nil then
            local p = res.position
            local d = math.sqrt((p.x - pos.x) ^ 2 + (p.y - pos.y) ^ 2 + (p.z - pos.z) ^ 2)
            local extra = ""
            pcall(function() if res.material then extra = " material=" .. tostring(res.material) end end)
            Log.info(string.format("  %s: HIT %.2f m%s", g, d, extra))
        else
            Log.info("  " .. g .. ": no hit")
        end
    end
end

-- Call from onUpdate. Logs 20 gaze readings, one every 0.2 s.
function Probes.update(dt)
    if scan.shots > 0 then
        scan.delay = scan.delay - dt
        if scan.delay <= 0 then
            local n = 4 - scan.shots
            scan.shots, scan.delay = scan.shots - 1, 1.0
            local ok, err = pcall(runScan, n)
            if not ok then Log.error("ray scan failed: " .. tostring(err)); scan.shots = 0 end
            if scan.shots == 0 then Log.info("ray scan finished") end
        end
    end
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
