-- State gating: says when DoF must be off. Modelled on CyberEye2077's checks (gameplay, vehicle, scanner).
-- Each check runs under its own pcall; a check that errors is logged once and treated as "not blocking",
-- so one wrong game call cannot lock DoF off. "Dump gating state" in the menu shows every raw value.
local Config = require("core/config")
local Log = require("core/log")
local Gating = {}
local warned = {}

local function warnOnce(name, err)
    if not warned[name] then
        warned[name] = true
        Log.warn("gating check '" .. name .. "' errored, treated as not blocking: " .. tostring(err))
    end
end

local function blackboard(player)
    local defs = GetAllBlackboardDefs()
    local bb = Game.GetBlackboardSystem():GetLocalInstanced(player:GetEntityID(), defs.PlayerStateMachine)
    return bb, defs.PlayerStateMachine
end

local function enumIs(bb, field, enumName, value)
    return bb:GetInt(field) == EnumInt(Enum.new(enumName, value))
end

-- name -> function(player) returning true when DoF must be off. Ordered so the reported reason is stable.
local CHECKS = {
    { "paused", function(player)
        local req = Game.GetSystemRequestsHandler()
        return not player:IsAttached() or req == nil or req:IsPreGame() or req:IsGamePaused()
    end },
    { "vehicle", function(player)
        return Game.GetMountedVehicle(player) ~= nil
    end },
    { "scanner", function(player)
        local bb, f = blackboard(player)
        return bb ~= nil and bb:GetInt(f.Vision) == 1
    end },
    { "aiming", function(player)
        local bb, f = blackboard(player)
        return bb ~= nil and enumIs(bb, f.UpperBody, "gamePSMUpperBodyStates", "Aim")
    end },
    { "combat", function(player)
        local bb, f = blackboard(player)
        return bb ~= nil and enumIs(bb, f.Combat, "gamePSMCombat", "InCombat")
    end },
    { "weapon", function(player)
        local item = Game.GetTransactionSystem():GetItemInSlot(player, TweakDBID.new("AttachmentSlots.WeaponRight"))
        return item ~= nil
    end },
}

-- Which "allow DoF while ..." setting controls each state check (nil = a plain on/off rule in Config.checks).
local ALLOW_KEY = { vehicle = "driving", aiming = "aiming", scanner = "scanner" }

-- Returns the name of the first check that blocks DoF, or nil when DoF may run.
-- A state the player allowed (e.g. aiming) never blocks, and while one is active the "weapon drawn" rule
-- is skipped too, because aiming, scanning or driving would otherwise trip it every time.
function Gating.blockReason()
    local player = Game.GetPlayer()
    if player == nil then return "no player" end
    local allowedStateActive = false
    local blockedBy
    for _, c in ipairs(CHECKS) do
        local name, fn = c[1], c[2]
        local allowKey = ALLOW_KEY[name]
        local enabled
        if allowKey then enabled = true else enabled = Config.checks[name] end
        if enabled and not (name == "weapon" and allowedStateActive) then
            local ok, hit = pcall(fn, player)
            if not ok then warnOnce(name, hit)
            elseif hit then
                if allowKey and Config.allow[allowKey] then
                    allowedStateActive = true
                elseif not blockedBy then
                    blockedBy = name
                end
            end
        end
    end
    return blockedBy
end

-- Raw result of every check, ignoring the enable switches. For verifying the checks in game.
function Gating.dump()
    local player = Game.GetPlayer()
    local out = {}
    for _, c in ipairs(CHECKS) do
        local ok, v = pcall(c[2], player)
        out[#out + 1] = c[1] .. "=" .. (ok and tostring(v) or ("ERR " .. tostring(v)))
    end
    return table.concat(out, "  ")
end

return Gating
