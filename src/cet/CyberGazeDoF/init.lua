-- CyberGazeDoF Phase 0/1 test mod: finds out which tools can drive depth of field (DoF).
-- Open the CET overlay, find the "CyberGazeDoF DoF test" window, press the buttons, then send back CyberGazeDoF.log.
-- Every game call is wrapped in pcall; on repeated errors the live mode switches itself off.

local LOG_FILE = "CyberGazeDoF.log"
local ui = {
    focus = 5.0,        -- far focus distance in metres
    blur = 4.0,         -- far blur distance in metres (must be larger than focus)
    intensity = 1.0,
    live = false,       -- centre-ray autofocus
    liveRoute = "B",
    maxRay = 150.0,
}
local state = { errors = 0, lines = {}, lastLive = 0, smoothed = nil, savedDofSetting = nil, lastHit = "-", nativeName = nil }

local function log(msg)
    local text = os.date("%H:%M:%S ") .. tostring(msg)
    table.insert(state.lines, 1, text)
    if #state.lines > 14 then table.remove(state.lines) end
    pcall(function()
        local f = io.open(LOG_FILE, "a")
        if f then f:write(text .. "\n"); f:close() end
    end)
end

local function try(label, fn)
    local ok, a, b = pcall(fn)
    if ok then
        log(label .. ": OK " .. tostring(a) .. (b ~= nil and (" / " .. tostring(b)) or ""))
    else
        log(label .. ": FAIL " .. tostring(a))
    end
    return ok, a, b
end

---------------------------------------------------------------- Route B: camera animation inputs (script only)
local function routeB(intensity, farFocus, farBlur)
    local player = Game.GetPlayer()
    local cam = player:GetFPPCameraComponent()
    if cam == nil then error("no FPP camera component") end
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofNearBlur, -1.0)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofNearFocus, -1.0)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofFarFocus, farFocus)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofFarBlur, farBlur)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofIntensity, intensity)
    return "inputs written"
end

local function routeBReset()
    local player = Game.GetPlayer()
    if player == nil then return "no player" end
    local cam = player:GetFPPCameraComponent()
    if cam == nil then return "no camera" end
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofIntensity, 0.0)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofFarFocus, -1.0)
    AnimationControllerComponent.SetInputFloat(player, cam.animParamdofFarBlur, -1.0)
    return "reset"
end

---------------------------------------------------------------- Route A: native SetDof from an installed plugin (XUtils or ExamineAnything)
local NATIVE_NAMES = {
    "MisterChedda.ExamineInteraction.Native.SetDof", "XUtils.Native.SetDof", "SetDof",
}
local RESET_NAMES = {
    "MisterChedda.ExamineInteraction.Native.ResetDof", "XUtils.Native.ResetDof", "ResetDof",
}

local function findNative(names)
    for _, n in ipairs(names) do
        local ok, fn = pcall(function() return Game[n] end)
        if ok and type(fn) == "function" then return n, fn end
    end
    return nil, nil
end

local function routeA(intensity, farFocus, farBlur)
    local name, fn = findNative(NATIVE_NAMES)
    if not fn then error("no native SetDof found under Game[...] (tried " .. table.concat(NATIVE_NAMES, ", ") .. ")") end
    state.nativeName = name
    return name, fn(intensity, -1.0, -1.0, farBlur, farFocus, false, true)
end

local function routeAReset()
    local name, fn = findNative(RESET_NAMES)
    if not fn then return "no native ResetDof" end
    return name, fn()
end

local function apply(route, focus, blurDist)
    if route == "A" then return routeA(ui.intensity, focus, blurDist) end
    return routeB(ui.intensity, focus, blurDist)
end

local function resetAll()
    try("Route B reset", routeBReset)
    try("Route A reset", routeAReset)
end

---------------------------------------------------------------- Game DoF graphics option
local function dofVar()
    return Game.GetSettingsSystem():GetVar("/graphics/basic", "DepthOfField")
end

local function forceDofSetting(on)
    local v = dofVar()
    if state.savedDofSetting == nil then state.savedDofSetting = v:GetValue() end
    v:SetValue(on)
    Game.GetSettingsSystem():ConfirmChanges()
    return "set " .. tostring(on) .. " (was " .. tostring(state.savedDofSetting) .. ")"
end

local function restoreDofSetting()
    if state.savedDofSetting == nil then return "nothing saved" end
    local v = dofVar()
    v:SetValue(state.savedDofSetting)
    Game.GetSettingsSystem():ConfirmChanges()
    local r = "restored to " .. tostring(state.savedDofSetting)
    state.savedDofSetting = nil
    return r
end

---------------------------------------------------------------- Camera, raycast
local function vecStr(v)
    if v == nil then return "nil" end
    return string.format("%.2f,%.2f,%.2f", v.x, v.y, v.z)
end

local function cameraPose()
    local cs = Game.GetCameraSystem()
    local fwd = cs:GetActiveCameraForward()
    local pos
    local ok, wt = pcall(function() return cs:GetActiveCameraWorldTransform() end)
    if ok and wt ~= nil then
        local ok2, p = pcall(function() return wt.Position:GetVector4() end)
        if ok2 and p ~= nil then pos = p end
    end
    if pos == nil then
        local p = Game.GetPlayer():GetWorldPosition()
        pos = Vector4.new(p.x, p.y, p.z + 1.6, 1.0) -- fallback: eye height guess
    end
    return pos, fwd
end

local GROUPS = { "Static", "Terrain", "Dynamic", "Vehicle", "Water" }

local function centreRay()
    local pos, fwd = cameraPose()
    local to = Vector4.new(pos.x + fwd.x * ui.maxRay, pos.y + fwd.y * ui.maxRay, pos.z + fwd.z * ui.maxRay, 1.0)
    local sq = Game.GetSpatialQueriesSystem()
    local best, bestGroup
    for _, g in ipairs(GROUPS) do
        local ok, hit, res = pcall(function() return sq:SyncRaycastByCollisionGroup(pos, to, g, false, false) end)
        if ok and hit and res ~= nil then
            local p = res.position
            local d = math.sqrt((p.x - pos.x) ^ 2 + (p.y - pos.y) ^ 2 + (p.z - pos.z) ^ 2)
            if best == nil or d < best then best, bestGroup = d, g end
        end
    end
    return best, bestGroup
end

---------------------------------------------------------------- API probe + CyberEye scan
local function apiProbe()
    try("camera system active FOV", function() return Game.GetCameraSystem():GetActiveCameraFOV() end)
    try("camera forward", function() return vecStr(Game.GetCameraSystem():GetActiveCameraForward()) end)
    try("camera world transform", function() return vecStr(Game.GetCameraSystem():GetActiveCameraWorldTransform().Position:GetVector4()) end)
    try("player world position", function() return vecStr(Game.GetPlayer():GetWorldPosition()) end)
    try("FPP camera component", function() return tostring(Game.GetPlayer():GetFPPCameraComponent()) end)
    try("anim param name (farFocus)", function() return tostring(Game.GetPlayer():GetFPPCameraComponent().animParamdofFarFocus) end)
    try("graphics DoF option", function() return tostring(dofVar():GetValue()) end)
    try("centre ray", function() local d, g = centreRay(); return d and string.format("%.2f m", d) or "no hit", g end)
    try("native SetDof present", function() local n = findNative(NATIVE_NAMES); return n or "NOT FOUND" end)
    try("mounted vehicle", function() return tostring(Game.GetMountedVehicle(Game.GetPlayer())) end)
    try("CyberEye GetFloat(0)", function() return Game.CyberEye2077GetFloat(0) end)
end

local function cyberEyeScan()
    local parts = {}
    for i = 0, 63 do
        local ok, v = pcall(function() return Game.CyberEye2077GetFloat(i) end)
        parts[#parts + 1] = i .. "=" .. (ok and string.format("%.4f", v) or "err")
    end
    log("CyberEye scan: " .. table.concat(parts, " "))
    return "written to log"
end

---------------------------------------------------------------- Live centre-ray autofocus (early Phase 1)
local function liveStep(dt)
    state.lastLive = state.lastLive + dt
    if state.lastLive < 0.05 then return end
    local step = state.lastLive
    state.lastLive = 0
    local ok, err = pcall(function()
        local d = centreRay()
        local target = d or ui.maxRay
        if state.smoothed == nil then state.smoothed = target end
        local k = math.min(1.0, step * 6.0) -- ease toward target
        state.smoothed = state.smoothed + (target - state.smoothed) * k
        state.lastHit = string.format("hit %.1f m, focus %.1f m", target, state.smoothed)
        apply(ui.liveRoute, state.smoothed, state.smoothed * 1.6 + 1.0)
    end)
    if not ok then
        state.errors = state.errors + 1
        log("live error " .. state.errors .. ": " .. tostring(err))
        if state.errors >= 5 then
            ui.live = false
            pcall(resetAll)
            log("live mode switched off after 5 errors")
        end
    end
end

---------------------------------------------------------------- CET events
-- Shows a short message on screen (top of the HUD) so results are visible without the CET overlay.
local function toast(text)
    pcall(function() Game.GetPlayer():SetWarningMessage("CyberGazeDoF: " .. text) end)
end

-- Runs one test action from a settings-menu button, logs it and shows the outcome on screen.
local function action(label, fn)
    local ok, a, b = try(label, fn)
    toast(label .. (ok and (": OK " .. tostring(a)) or ": FAILED, see log"))
end

local function buildMenu()
    local ns = GetMod("nativeSettings")
    if not ns then log("Native Settings UI not found; only the CET overlay window is available"); return end
    local root = "/CyberGazeDoF"
    ns.addTab(root, "CyberGazeDoF test")
    ns.addSubcategory(root .. "/values", "Values")
    ns.addSubcategory(root .. "/routes", "Try a DoF route")
    ns.addSubcategory(root .. "/live", "Live centre autofocus")
    ns.addSubcategory(root .. "/probe", "Probes")

    ns.addRangeFloat(root .. "/values", "Focus distance (m)", "Where it is sharp.", 0.3, 100.0, 0.5, "%.1f", ui.focus, 5.0,
        function(v) ui.focus = v end)
    ns.addRangeFloat(root .. "/values", "Blur distance (m)", "Beyond this it is fully blurred. Keep above focus.", 0.5, 200.0, 0.5, "%.1f", ui.blur, 4.0,
        function(v) ui.blur = v end)
    ns.addRangeFloat(root .. "/values", "Intensity", "", 0.0, 1.0, 0.05, "%.2f", ui.intensity, 1.0,
        function(v) ui.intensity = v end)

    ns.addButton(root .. "/routes", "Route B: script only", "Writes the first-person camera's DoF inputs.", "Apply", 24,
        function() action("Apply B", function() return apply("B", ui.focus, ui.blur) end) end)
    ns.addButton(root .. "/routes", "Route A: native SetDof", "Needs XUtils or ExamineAnything's plugin.", "Apply", 24,
        function() action("Apply A", function() return apply("A", ui.focus, ui.blur) end) end)
    ns.addButton(root .. "/routes", "Reset DoF", "Puts both routes back to normal.", "Reset", 24,
        function() resetAll(); toast("reset") end)
    ns.addButton(root .. "/routes", "Force game DoF option ON", "Turns the game's own DoF setting on.", "Turn on", 24,
        function() action("DoF option ON", function() return forceDofSetting(true) end) end)
    ns.addButton(root .. "/routes", "Restore game DoF option", "Puts the setting back as it was.", "Restore", 24,
        function() action("DoF option restore", restoreDofSetting) end)

    ns.addSwitch(root .. "/live", "Focus follows screen centre", "Casts a ray from the screen centre and eases focus to it.", false, false,
        function(v) ui.live = v; state.errors = 0; state.smoothed = nil; if not v then resetAll() end; toast(v and "live on" or "live off") end)
    ns.addSelectorString(root .. "/live", "Live route", "Which route live mode drives.", { "B (script only)", "A (native SetDof)" }, 1, 1,
        function(i) ui.liveRoute = (i == 2) and "A" or "B" end)

    ns.addButton(root .. "/probe", "API probe", "Tests the camera, raycast and settings calls. Results go to the log.", "Run", 24,
        function() apiProbe(); toast("probe done, see log") end)
    ns.addButton(root .. "/probe", "Gaze sample (Eye-Tracked HUD)", "Logs 20 gaze readings over 4 seconds. Look at the screen corners one after another.", "Run", 24,
        function() state.gazeLeft = 20; state.gazeT = 0; toast("sampling gaze for 4 s") end)
    ns.addButton(root .. "/probe", "CyberEye scan 0-63", "Writes CyberEye's 64 float values to the log. Run it looking left, then right.", "Run", 24,
        function() action("CyberEye scan", cyberEyeScan) end)
    log("settings menu built")
end

registerForEvent("onInit", function()
    log("CyberGazeDoF test mod loaded")
    local ok, err = pcall(buildMenu)
    if not ok then log("settings menu failed: " .. tostring(err)) end
end)

registerForEvent("onUpdate", function(dt)
    if ui.live then liveStep(dt) end
    if state.gazeLeft and state.gazeLeft > 0 then
        state.gazeT = state.gazeT + dt
        if state.gazeT >= 0.2 then
            state.gazeT = 0
            state.gazeLeft = state.gazeLeft - 1
            local ok, g = pcall(function() return Game.GetTobiiGaze() end)
            log("gaze: " .. (ok and (g ~= nil and string.format("%.3f, %.3f", g.x, g.y) or "nil") or ("FAIL " .. tostring(g))))
        end
    end
end)

registerForEvent("onShutdown", function()
    pcall(resetAll)
    pcall(restoreDofSetting)
end)

registerForEvent("onDraw", function()
    if not ImGui.Begin("CyberGazeDoF DoF test") then ImGui.End() return end
    ImGui.Text("Pick a route, set values, press Apply, look at the blur.")
    ui.focus = ImGui.SliderFloat("Focus distance (m)", ui.focus, 0.3, 100.0, "%.1f")
    ui.blur = ImGui.SliderFloat("Blur distance (m)", ui.blur, 0.5, 200.0, "%.1f")
    ui.intensity = ImGui.SliderFloat("Intensity", ui.intensity, 0.0, 1.0, "%.2f")

    if ImGui.Button("Apply route B (script only)") then try("Apply B", function() return apply("B", ui.focus, ui.blur) end) end
    ImGui.SameLine()
    if ImGui.Button("Apply route A (native SetDof)") then try("Apply A", function() return apply("A", ui.focus, ui.blur) end) end
    if ImGui.Button("Reset DoF") then resetAll() end
    ImGui.SameLine()
    if ImGui.Button("Force game DoF option ON") then try("DoF option ON", function() return forceDofSetting(true) end) end
    ImGui.SameLine()
    if ImGui.Button("Restore DoF option") then try("DoF option restore", restoreDofSetting) end

    ImGui.Separator()
    if ImGui.Button("Run API probe") then apiProbe() end
    ImGui.SameLine()
    if ImGui.Button("CyberEye scan (0-63)") then try("CyberEye scan", cyberEyeScan) end

    ImGui.Separator()
    local pressed
    ui.live, pressed = ImGui.Checkbox("Live: focus follows screen centre", ui.live)
    if pressed then
        state.errors = 0
        state.smoothed = nil
        if not ui.live then resetAll() end
    end
    if ImGui.RadioButton("Live uses B", ui.liveRoute == "B") then ui.liveRoute = "B" end
    ImGui.SameLine()
    if ImGui.RadioButton("Live uses A", ui.liveRoute == "A") then ui.liveRoute = "A" end
    ImGui.Text("Live: " .. state.lastHit)

    ImGui.Separator()
    for _, l in ipairs(state.lines) do ImGui.Text(l) end
    ImGui.End()
end)
