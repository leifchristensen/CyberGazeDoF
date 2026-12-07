-- All tunable settings in one table. Phase 4 will persist these and expose them in the settings menu.
return {
    enabled = false,          -- master switch for the focus pipeline
    mode = "centre",          -- "centre" (screen centre) or "gaze" (tracker)
    gating = true,            -- switch DoF off in the states below
    -- "Allow DoF while ...": when true the state no longer switches DoF off. Defaults: off for driving and aiming, on for the scanner.
    allow = { driving = false, aiming = false, scanner = true },
    -- Rules that switch DoF off. The three states above are controlled by `allow` instead.
    checks = { paused = true, combat = true, weapon = true },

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
