-- CyberGazeDoF entry point. Wires the modules together; all logic lives in core/, game/, backends/ and ui/.
-- Swappable parts are the backends (see core/registry.lua for the contracts).
-- Loads a module and says loudly (CET console and mod log) when it fails or returns the wrong thing.
local function load(name)
    local ok, m = pcall(require, name)
    if not ok then print("[CyberGazeDoF] FAILED to load " .. name .. ": " .. tostring(m)); return nil end
    if type(m) ~= "table" then print("[CyberGazeDoF] module " .. name .. " returned " .. type(m) .. ", expected a table"); return nil end
    return m
end

local Log = load("core/log")
local Registry = load("core/registry")
local Pipeline = load("core/pipeline")
if not (Log and Registry and Pipeline) then
    print("[CyberGazeDoF] core modules missing, mod disabled")
    return
end

-- Registration order is the "auto" preference order: own plugin first, interim third-party second, safe fallback last.
local BACKENDS = {
    { "dof", "backends/dof/own_plugin" },
    { "dof", "backends/dof/setdof_external" },
    { "dof", "backends/dof/null" },
    { "gaze", "backends/gaze/tobii_native" },
    { "gaze", "backends/gaze/eyetrackedhud" },
    { "gaze", "backends/gaze/screen_centre" },
}

registerForEvent("onInit", function()
    Log.info("CyberGazeDoF loaded")
    for _, b in ipairs(BACKENDS) do
        local ok, mod = pcall(require, b[2])
        if ok then Registry.register(b[1], mod) else Log.error("failed to load " .. b[2] .. ": " .. tostring(mod)) end
    end
    Registry.select("dof", "auto")
    Registry.select("gaze", "auto")
    local ok, err = pcall(function() require("ui/menu").build() end)
    if not ok then Log.error("settings page failed: " .. tostring(err)) end
end)

registerForEvent("onUpdate", function(dt)
    Pipeline.step(dt)
    local ok, err = pcall(function() require("ui/probes").update(dt) end)
    if not ok then Log.error("probe update failed: " .. tostring(err)) end
end)

registerForEvent("onShutdown", function()
    pcall(Pipeline.release, true)
    pcall(Registry.shutdown)
end)

-- Read-only status window in the CET overlay (the settings page is where you click).
registerForEvent("onDraw", function()
    if not ImGui.Begin("CyberGazeDoF status") then ImGui.End() return end
    local dof, gaze = Registry.active("dof"), Registry.active("gaze")
    ImGui.Text("DoF backend: " .. (dof and dof.label or "none"))
    ImGui.Text("Gaze backend: " .. (gaze and gaze.label or "none"))
    ImGui.Text("Pipeline: " .. Pipeline.state.status)
    ImGui.Separator()
    for _, l in ipairs(Log.lines) do ImGui.Text(l) end
    ImGui.End()
end)
