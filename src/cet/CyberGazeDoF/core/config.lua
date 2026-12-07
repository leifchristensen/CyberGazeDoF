-- All tunable settings in one table. Phase 4 will persist these and expose them in the settings menu.
return {
    enabled = false,          -- master switch for the focus pipeline
    mode = "centre",          -- "centre" (screen centre) or "gaze" (tracker)
    -- "Allow DoF while ...": false = DoF switches off in that state, true = it stays on.
    -- Paused/menus/cutscenes always switch DoF off and are not configurable.
    allow = { aiming = false, driving = false, scanner = true, combat = false, weapon = false },

    focus = 5.0,              -- manual test values (metres)
    blur = 4.0,
    intensity = 1.0,

    blurFactor = 1.6,         -- far blur distance = focus * blurFactor + blurOffset
    blurOffset = 1.0,
    maxRay = 150.0,           -- metres; also the focus used when the ray hits nothing
    smoothing = 6.0,          -- focus easing speed (higher = faster)

    dwell = 0.15,             -- seconds a gaze must stay put before focus follows it
    dwellRadius = 0.03,       -- normalized screen distance counted as "the same spot"
    holdTime = 1.5,           -- seconds to keep the last focus when gaze is lost, then fall back to centre
    hudMask = {},             -- list of { xMin, yMin, xMax, yMax } in normalized screen coordinates to ignore
    fovIsVertical = true,     -- how GetActiveCameraFOV is interpreted; verify against a known object
}
