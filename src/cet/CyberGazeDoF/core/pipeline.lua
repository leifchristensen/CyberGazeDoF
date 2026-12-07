-- The per-frame chain: gating -> gaze -> fixation filter -> ray -> distance -> smoothing -> DoF backend.
-- It talks only to the registry's active backends, so swapping a backend never touches this file.
local Config = require("core/config")
local Log = require("core/log")
local Registry = require("core/registry")
local Camera = require("game/camera")
local Raycast = require("game/raycast")
local Gating = require("game/gating")

local Pipeline = {}
local S = {
    acc = 0, errors = 0, applied = false, smoothed = nil,
    gx = 0.5, gy = 0.5,            -- accepted gaze point
    cx = nil, cy = nil, dwellT = 0, -- candidate point and how long it has stayed put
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
        if S.cx and (sample.x - S.cx) ^ 2 + (sample.y - S.cy) ^ 2 <= Config.dwellRadius ^ 2 then
            S.dwellT = S.dwellT + step
        else
            S.cx, S.cy, S.dwellT = sample.x, sample.y, 0
        end
        if S.dwellT >= Config.dwell then S.gx, S.gy = sample.x, sample.y end
    else
        S.invalidT = S.invalidT + step
        if S.invalidT > Config.holdTime then S.gx, S.gy, S.cx = 0.5, 0.5, nil end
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

    local reason = Config.gating and Gating.blockReason() or nil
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
    if S.smoothed == nil then S.smoothed = target end
    S.smoothed = S.smoothed + (target - S.smoothed) * math.min(1.0, step * Config.smoothing)

    local blur = S.smoothed * Config.blurFactor + Config.blurOffset
    S.applied = dof.apply(S.smoothed, blur, Config.intensity) or S.applied
    S.status = string.format("on: gaze %.2f,%.2f  hit %s  focus %.1f m", sx, sy, d and string.format("%.1f m", d) or "none", S.smoothed)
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
    S.errors, S.smoothed, S.cx = 0, nil, nil
    if not on then release(); S.status = "idle" end
end

return Pipeline
