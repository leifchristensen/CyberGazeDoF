-- Settings page (Native Settings UI; Unified Mod Settings lists it too).
local Config = require("core.config")
local Log = require("core.log")
local Registry = require("core.registry")
local Pipeline = require("core.pipeline")
local Probes = require("ui.probes")

local Menu = {}

local function toast(text)
    pcall(function() Game.GetPlayer():SetWarningMessage("CyberGazeDoF: " .. text) end)
end

local function indexOf(list, id)
    for i, v in ipairs(list) do if v == id then return i end end
    return 1
end

local function backendSelector(ns, path, kind, label, desc)
    local ids = Registry.ids(kind)
    local active = Registry.active(kind)
    ns.addSelectorString(path, label, desc, ids, 1, 1, function(i)
        local b = Registry.select(kind, ids[i])
        toast(kind .. " backend: " .. (b and b.id or "none usable"))
        if kind == "dof" then Pipeline.state.applied = false; Pipeline.state.smoothed = nil end
    end)
    return active
end

function Menu.build()
    local ns = GetMod("nativeSettings")
    if not ns then Log.warn("Native Settings UI not found; no settings page"); return end
    local root = "/CyberGazeDoF"
    ns.addTab(root, "CyberGazeDoF")
    ns.addSubcategory(root .. "/main", "Focus")
    ns.addSubcategory(root .. "/gating", "Switch DoF off when")
    ns.addSubcategory(root .. "/backends", "Backends (swappable parts)")
    ns.addSubcategory(root .. "/manual", "Manual test")
    ns.addSubcategory(root .. "/probe", "Probes")

    ns.addSwitch(root .. "/main", "Enabled", "Runs the focus pipeline.", Config.enabled, false,
        function(v) Pipeline.enable(v); toast(v and "on" or "off") end)
    ns.addSelectorString(root .. "/main", "Focus follows", "Screen centre, or where the tracker says you look.",
        { "Screen centre", "Gaze" }, 1, 1, function(i) Config.mode = (i == 2) and "gaze" or "centre"; Pipeline.state.smoothed = nil end)
    ns.addRangeFloat(root .. "/main", "Easing speed", "Higher = focus settles faster.", 1.0, 20.0, 0.5, "%.1f", Config.smoothing, 6.0,
        function(v) Config.smoothing = v end)
    ns.addRangeFloat(root .. "/main", "Dwell time (s)", "How long you must look at one spot before focus moves.", 0.0, 0.6, 0.01, "%.2f", Config.dwell, 0.15,
        function(v) Config.dwell = v end)
    ns.addRangeFloat(root .. "/main", "Intensity", "", 0.0, 1.0, 0.05, "%.2f", Config.intensity, 1.0,
        function(v) Config.intensity = v end)
    ns.addSwitch(root .. "/main", "FOV value is vertical", "Turn off if the gaze point lands off-target horizontally.", Config.fovIsVertical, true,
        function(v) Config.fovIsVertical = v end)

    ns.addSwitch(root .. "/gating", "Gating enabled", "Master switch for all the rules below.", Config.gating, true,
        function(v) Config.gating = v end)
    for _, c in ipairs({ { "paused", "Game paused or in menus" }, { "combat", "In combat" }, { "weapon", "A weapon is drawn" } }) do
        ns.addSwitch(root .. "/gating", c[2], "", Config.checks[c[1]], true, function(v) Config.checks[c[1]] = v end)
    end
    ns.addSubcategory(root .. "/allow", "Allow DoF while")
    for _, c in ipairs({ { "aiming", "Aiming down sights", false }, { "driving", "Driving", false }, { "scanner", "Using the scanner", true } }) do
        ns.addSwitch(root .. "/allow", c[2], "On = DoF stays active in this state. Off = DoF switches off.", Config.allow[c[1]], c[3],
            function(v) Config.allow[c[1]] = v end)
    end

    backendSelector(ns, root .. "/backends", "dof", "DoF backend", "auto picks the first one that works.")
    backendSelector(ns, root .. "/backends", "gaze", "Gaze backend", "auto picks the first one that works.")

    ns.addRangeFloat(root .. "/manual", "Focus distance (m)", "", 0.3, 100.0, 0.5, "%.1f", Config.focus, 5.0, function(v) Config.focus = v end)
    ns.addRangeFloat(root .. "/manual", "Blur distance (m)", "", 0.5, 200.0, 0.5, "%.1f", Config.blur, 4.0, function(v) Config.blur = v end)
    ns.addButton(root .. "/manual", "Apply once", "Sends the values above to the DoF backend.", "Apply", 24, function()
        local dof = Registry.active("dof")
        local ok = dof and dof.apply(Config.focus, Config.blur, Config.intensity)
        Log.info("manual apply via " .. (dof and dof.id or "none") .. ": " .. tostring(ok)); toast("apply: " .. tostring(ok))
    end)
    ns.addButton(root .. "/manual", "Reset DoF", "Hands DoF back to the game.", "Reset", 24, function()
        Pipeline.release(true); toast("reset")
    end)

    ns.addButton(root .. "/probe", "API probe", "Camera, raycast, resolution and active backends.", "Run", 24,
        function() Probes.api(); toast("probe done, see log") end)
    ns.addButton(root .. "/probe", "Gaze sample", "Logs 20 gaze readings over 4 s. Look at the screen corners.", "Run", 24,
        function() Probes.startGazeSample(); toast("sampling gaze for 4 s") end)
    ns.addButton(root .. "/probe", "Dump gating state", "Logs the raw result of every gating rule.", "Run", 24,
        function() Probes.gating(); toast("gating dumped, see log") end)
    Log.info("settings page built")
end

return Menu
