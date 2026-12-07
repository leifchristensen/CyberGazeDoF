-- State gating: says when DoF must be off. Modelled on CyberEye2077's checks (gameplay, vehicle, scanner).
-- Each check runs under its own pcall; a check that errors is logged once and treated as "not blocking",
-- so one wrong game call cannot lock DoF off. "Dump gating state" in the menu shows every raw value.
local Config = require("core.config")
local Log = require("core.log")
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
        return Config.vehicleMode == "off" and Game.GetMountedVehicle(player) ~= nil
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

-- Returns the name of the first check that blocks DoF, or nil when DoF may run.
function Gating.blockReason()
    local player = Game.GetPlayer()
    if player == nil then return "no player" end
    for _, c in ipairs(CHECKS) do
        local name, fn = c[1], c[2]
        if Config.checks[name] then
            local ok, blocked = pcall(fn, player)
            if not ok then warnOnce(name, blocked)
            elseif blocked then return name end
        end
    end
    return nil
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
