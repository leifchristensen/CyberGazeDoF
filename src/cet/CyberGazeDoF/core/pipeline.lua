-- The per-frame chain: gating -> gaze -> fixation filter -> ray -> distance -> smoothing -> DoF backend.
-- It talks only to the registry's active backends, so swapping a backend never touches this file.
local Config = require("core/config")
local Log = require("core/log")
local Registry = require("core/registry")
local Camera = require("game/camera")
local Raycast = require("game/raycast")
local Gating = require("game/gating")
local Depth = require("game/depth")

local Pipeline = {}
local S = {
    acc = 0, errors = 0, applied = false, smoothed = nil,
    gx = 0.5, gy = 0.5,            -- accepted gaze point
    invalidT = 0,
    status = "idle", lastDistance = nil, lastGroup = nil,
}
Pipeline.state = S

local function inMask(x, y)
    for _, r in ipairs(Config.hudMask) do
        if x >= r[1] and y >= r[2] and x <= r[3] and y <= r[4] then return true end
    end
    return false
end

-- Fixation filter, blink/loss hold and HUD mask. Returns the accepted gaze point.
local function filterGaze(sample, step)
    if sample and sample.valid and not inMask(sample.x, sample.y) then
        S.invalidT = 0
        S.gx, S.gy = sample.x, sample.y
    else
        S.invalidT = S.invalidT + step
        if S.invalidT > Config.holdTime then S.gx, S.gy = 0.5, 0.5 end
    end
    return S.gx, S.gy
end

local function release(force)
    local dof = Registry.active("dof")
    if dof and (S.applied or force == true) then pcall(dof.release) end
    S.applied, S.smoothed = false, nil
end
Pipeline.release = release

local function run(dt)
    S.acc = S.acc + dt
    if S.acc < 0.033 then return end
    local step = S.acc
    S.acc = 0

    local reason = Gating.blockReason()
    if reason then
        S.status = "off: " .. reason
        release()
        return
    end

    local dof = Registry.active("dof")
    if not dof then S.status = "no dof backend"; return end

    local sx, sy = 0.5, 0.5
    if Config.mode == "gaze" then
        local gaze = Registry.active("gaze")
        if gaze then sx, sy = filterGaze(gaze.sample(), step) end
    end

    local pos, fwd, right, up = Camera.basis()
    local dir = Camera.screenDir(sx, sy, fwd, right, up)
    local d, group = Raycast.distance(pos, dir, Config.maxRay)
    S.lastDistance, S.lastGroup = d, group

    local target = d or Config.maxRay
    -- Depth buffer: sees the first-person arm and weapon, which the raycast cannot hit.
    local kind
    if Config.depthMode ~= "off" and Depth.available() then
        local raw = Depth.raw(sx, sy)
        if raw ~= nil then
            Depth.learn(raw, d)
            local k, m = Depth.classify(raw)
            if k == "viewmodel" or (Config.depthMode == "all" and k ~= nil) then target, kind = m, k end
        end
    end
    S.depthKind = kind
    -- Eye model, worked in dioptres (1/metres): wait `latency` before reacting, ignore changes inside the
    -- `threshold` dead zone, then ease toward the target (faster when relaxing to far).
    local tD = 1.0 / math.max(target, 0.2)
    if S.smoothed == nil then S.curD, S.moving, S.pendT, S.pendD = tD, false, 0, tD end
    local err = tD - S.curD
    if not S.moving then
        -- The delay timer restarts whenever the target jumps, so a gaze sweeping across objects does not trigger a refocus.
        if math.abs(tD - S.pendD) > Config.threshold then S.pendD, S.pendT = tD, 0 end
        if math.abs(err) > Config.threshold then
            S.pendT = S.pendT + step
            if S.pendT >= Config.latency then S.moving = true end
        else
            S.pendT = 0
        end
    end
    if S.moving then
        local rate = Config.smoothing * (err < 0 and Config.farBoost or 1.0)
        S.curD = S.curD + err * math.min(1.0, step * rate)
        if math.abs(tD - S.curD) < math.max(Config.threshold * 0.2, 0.005) then S.moving, S.pendT = false, 0 end
    end
    S.smoothed = math.min(Config.maxRay, 1.0 / math.max(S.curD, 1e-4))

    -- Blur depends on the difference in eye vergence (dioptres, 1/m), not on a ratio of distances: focusing at 20 m barely
    -- changes the angle between the eyes versus 200 m, so little blur; focusing at 1 m makes small depth steps blur a lot.
    local fD = 1.0 / math.max(S.smoothed, 0.2)
    local blur = Config.blurMax
    if Config.blurDiopters > 0 and fD > Config.blurDiopters then blur = 1.0 / (fD - Config.blurDiopters) end
    blur = math.min(Config.blurMax, math.max(blur, S.smoothed + Config.blurOffset))
    S.applied = dof.apply(S.smoothed, blur, Config.intensity) or S.applied
    S.status = string.format("on: gaze %.2f,%.2f  hit %s  focus %.1f m%s%s", sx, sy, d and string.format("%.1f m", d) or "none",
        S.smoothed, S.moving and " moving" or "", kind and (" [depth:" .. kind .. "]") or "")
end

-- Called every frame. Any error stops DoF control after five in a row, per the fail-safe rule.
function Pipeline.step(dt)
    if not Config.enabled then return end
    local ok, err = pcall(run, dt)
    if ok then
        S.errors = 0
    else
        S.errors = S.errors + 1
        Log.error("pipeline error " .. S.errors .. ": " .. tostring(err))
        if S.errors >= 5 then
            Config.enabled = false
            pcall(release)
            S.status = "stopped after errors"
            Log.error("pipeline stopped after 5 errors")
        end
    end
end

function Pipeline.enable(on)
    Config.enabled = on
    S.errors, S.smoothed = 0, nil
    if not on then release(); S.status = "idle" end
end

return Pipeline
