-- All tunable settings in one table. Phase 4 will persist these and expose them in the settings menu.
return {
    enabled = true,           -- master switch for the focus pipeline
    mode = "gaze",            -- "centre" (screen centre) or "gaze" (tracker)
    -- "Allow DoF while ...": false = DoF switches off in that state, true = it stays on.
    -- Paused/menus/cutscenes always switch DoF off and are not configurable.
    allow = { aiming = true, driving = true, scanner = true, combat = true, weapon = true },

    -- Depth-buffer focus (needs the CyberGazeDoF depth plugin): "off", "viewmodel" (only arm/weapon use depth) or "all".
    depthMode = "viewmodel",
    depthNear = 0.0146,       -- reversed-Z constant: raw depth = near / distance; refined at run time against the raycast
    viewModelMax = 0.30,      -- depth nearer than this (m) is the first-person arm/weapon
    viewModelFocus = 0.60,    -- focus distance (m) used while looking at the arm/weapon

    focus = 5.0,              -- manual test values (metres)
    blur = 4.0,
    intensity = 0.70,

    blurDiopters = 0.40,      -- full blur once an object is this many dioptres (1/m) farther than the focus; 0 = never blur far
    blurOffset = 1.0,         -- far blur distance is never closer than focus + this (m)
    blurMax = 300.0,
    maxRay = 150.0,           -- metres; also the focus used when the ray hits nothing
    smoothing = 3.0,          -- focus easing speed (higher = faster); applied in diopters (1/metres)

    -- Eye-focus model (defaults are tunable design values, not hard physiology):
    latency = 0.00,           -- s the target must stay different before the eye starts to refocus (~0.3 s accommodation latency)
    threshold = 0.20,         -- dioptres of change ignored (the eye's depth-of-focus dead zone)
    farBoost = 1.4,           -- speed multiplier when focus moves farther (relaxing is usually faster than focusing near)

    holdTime = 1.5,           -- seconds to keep the last focus when gaze is lost, then fall back to centre
    hudMask = {},             -- list of { xMin, yMin, xMax, yMax } in normalized screen coordinates to ignore
    fovIsVertical = true,     -- how GetActiveCameraFOV is interpreted; verify against a known object
}
