# CyberGazeDoF architecture

The mod is a CET (Cyber Engine Tweaks) Lua mod. Two parts are swappable backends, so the interim third-party dependencies can be replaced by our own native plugin without touching the rest.

```
init.lua                      wiring and CET events only
core/config.lua               every tunable setting
core/registry.lua             backend contracts, "auto" selection, fallback
core/pipeline.lua             gating > gaze > fixation filter > ray > distance > easing > DoF
core/log.lua                  CyberGazeDoF.log, levels error/warn/info/debug
game/camera.lua               eye position, screen point to ray
game/raycast.lua              nearest hit across collision groups
game/gating.lua               when DoF must be off (CyberEye-style checks)
backends/dof/*                DoF backends (swappable)
backends/gaze/*               gaze backends (swappable)
ui/menu.lua, ui/probes.lua    settings page and diagnostics
```

## Swappable backends
The registry picks, in registration order, the first backend whose `probe()` passes. Contracts are in `core/registry.lua`.

| Kind | Backend | Status | Needs |
|---|---|---|---|
| DoF | `own_plugin` | future | our RED4ext plugin exposing `CyberGazeDoF.SetDof` and `ResetDof` |
| DoF | `setdof_external` | interim | ExamineAnything's plugin (or XUtils) |
| DoF | `null` | fallback | nothing; does nothing |
| Gaze | `tobii_native` | future | our plugin exposing `CyberGazeDoF.GetGaze` |
| Gaze | `eyetrackedhud` | interim | Eye-Tracked HUD's plugin (`GetTobiiGaze`) |
| Gaze | `screen_centre` | fallback | nothing |

To swap: ship the plugin and delete the interim backend file plus its line in `init.lua`. No other file changes.

## How Eye-Tracked HUD reaches Tobii (readable strings and script only; no code copied)
- A RED4ext plugin hooks the game state change to Running (address resolved through RED4ext). On the first Running update it creates the Tobii runtime, enumerates devices, creates the matched device, subscribes to the gaze-point stream, then binds one global native, `GetTobiiGaze`.
- It loads `tobii_stream_engine.dll` from the game's `bin\x64` folder.
- Scripts poll `GetTobiiGaze` (it returns a Vector2 in 0 to 1, y down; (-1,-1) means no tracker). It gives no timestamp and no valid flag. Its HUD script polls it from a repeating delay callback.
- Evidence from this PC: CyberEye2077 and Eye-Tracked HUD each hold their own Stream Engine connection and both work, so two connections can coexist.

Our own plugin should follow the same shape (game-state hook or RED4ext update callback, subscribe, expose one native) but add a valid flag and a timestamp, handle pause, unplug and reconnect, and never block the game thread.

## How the working DoF plugin hooks the engine
See `dof-control-findings.md`.
