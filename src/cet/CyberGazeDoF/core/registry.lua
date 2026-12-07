-- Backend registry. The rest of the mod never names a concrete backend; it asks for the active "gaze" or "dof" one.
--
-- Gaze backend contract:
--   id, label
--   probe() -> ok:boolean, detail:string        cheap check that the backend can work right now
--   init()  (optional)                           called once when selected
--   sample() -> { valid=boolean, x=0..1, y=0..1 } normalized screen position, y down; must never block
--   shutdown() (optional)
-- DoF backend contract:
--   id, label
--   probe() -> ok, detail
--   init() (optional)
--   apply(focusMetres, blurMetres, intensity) -> boolean    true when the engine took the values
--   release()                                    hand control of DoF back to the game
--   shutdown() (optional)
local Log = require("core/log")

local Registry = { kinds = { gaze = { order = {}, byId = {}, active = nil }, dof = { order = {}, byId = {}, active = nil } } }

function Registry.register(kind, backend)
    local k = Registry.kinds[kind]
    k.byId[backend.id] = backend
    table.insert(k.order, backend.id)
end

function Registry.ids(kind)
    local list = { "auto" }
    for _, id in ipairs(Registry.kinds[kind].order) do list[#list + 1] = id end
    return list
end

function Registry.active(kind)
    return Registry.kinds[kind].active
end

-- id is "auto" (first backend, in registration order, whose probe passes) or a specific backend id.
function Registry.select(kind, id)
    local k = Registry.kinds[kind]
    local old = k.active
    if old then
        if kind == "dof" then pcall(old.release) end
        if old.shutdown then pcall(old.shutdown) end
        k.active = nil
    end
    local candidates = (id == "auto") and k.order or { id }
    for _, bid in ipairs(candidates) do
        local b = k.byId[bid]
        if b then
            local ok, good, detail = pcall(b.probe)
            if ok and good then
                local iok, ierr = true, nil
                if b.init then iok, ierr = pcall(b.init) end
                if iok then
                    k.active = b
                    Log.info(kind .. " backend: " .. b.id .. " (" .. tostring(detail) .. ")")
                    return b
                end
                Log.warn(kind .. " backend " .. bid .. " init failed: " .. tostring(ierr))
            else
                Log.info(kind .. " backend " .. bid .. " not usable: " .. tostring(ok and detail or good))
            end
        else
            Log.warn("unknown " .. kind .. " backend " .. tostring(bid))
        end
    end
    Log.warn("no usable " .. kind .. " backend")
    return nil
end

function Registry.shutdown()
    for kind, k in pairs(Registry.kinds) do
        if k.active then
            if kind == "dof" then pcall(k.active.release) end
            if k.active.shutdown then pcall(k.active.shutdown) end
            k.active = nil
        end
    end
end

return Registry
