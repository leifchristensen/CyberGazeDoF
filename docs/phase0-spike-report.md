# GazeDoF Phase 0 spike report (draft, 7 Dec 2026)

## Verdict
**Go, with a changed route.** Depth of field (DoF) can be driven from a script. A working path is already installed on this PC, so the "several extra days" risk case looks unlikely. Two items still need you: Dynamic DoF's permissions (Nexus blocked my fetch) and the in-game CyberEye index scan.

## 1. DoF call path (what I verified from files on disk)
The installed **ExamineAnything** mod (r6\scripts\examine_interaction\Core\DepthOfField.reds) drives the game's DoF three ways. All are in the game's own camera system, not ReShade.

| Route | Calls | Status |
|---|---|---|
| A. Native (preferred) | `SetDof(intensity, nearBlur, nearFocus, farBlur, farFocus, useNearPlane, useFarPlane) -> Bool` and `ResetDof() -> Bool`, from its RED4ext plugin ExamineInteractionNative.dll | Used first by that mod; returns false if unavailable |
| B. Camera animation inputs | `AnimationControllerComponent.SetInputFloat(player, camera.animParamdofFarFocus / FarBlur / NearFocus / NearBlur / Intensity, value)` on `player.GetFPPCameraComponent()` | Plain script. Its author calls it a "probe" and says an earlier attempt did not reach the rendered camera. **Must test first.** |
| C. Scene swap | Quest voiceset hack plus a custom .scene file | Too invasive. Rejected. |

Also: the game's graphics option is `/graphics/basic/DepthOfField` (ConfigVarBool, via `GameInstance.GetSettingsSystem().GetVar(...)`). ExamineAnything turns it on and restores it afterwards.

Dynamic DoF (Nexus mod 34946), from search results only: it depends on a native plugin called **XUtils** "that provides the native depth-of-field renderer", scripts live in r6\scripts\DynamicDOF\, and it turns off for weapon drawn, combat and vehicles. So it uses the same kind of route as A, not a script-only trick. I could not find XUtils with search.

## 2. Permissions
**Not verified.** Nexus returned 403 to my fetch. Please paste the Permissions and Credits box from https://www.nexusmods.com/cyberpunk2077/mods/34946 (and XUtils's page). Until then: do not copy code from Dynamic DoF or ExamineAnything. ExamineAnything's plugin credits RedLib (MIT) only; its own licence is unchecked.

## 3. API names confirmed (found in installed mods, patch 2.5 scripts)
- Raycast: `GameInstance.GetSpatialQueriesSystem(game).SyncRaycastByCollisionGroup(start, end, n"Static", trace, true, false)` (ExamineAnything Service.reds). In CET: `Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(from, to, 'Static', false, false)` (Authentic Shift Test Platform). Also `SyncRaycastByCollisionPreset` exists.
- Camera FOV: `Game.GetCameraSystem():GetActiveCameraFOV()` (betterScopes), and `camera.GetFOV()`.
- Camera/player transform: `GetWorldTransform()` on the player; the active camera's own world transform call is **not yet confirmed** (needs an in-game CET test).
- Gating (from CyberEye's init.lua): `Game.GetSystemRequestsHandler()`, `Game.GetMountedVehicle(player)`, PlayerStateMachine blackboard `Vision` and `ZoomLevel`, `Game.GetTargetingSystem()`.

## 4. CyberEye GetFloat scan (needs you)
Not run: it needs the game. In the CET console, run:
`for i=0,63 do print(i, Game.CyberEye2077GetFloat(i)) end`, move your eyes, run again, and send both outputs. Expect settings only, since the function reads CyberEye's settings.

## 5. Other findings
- **Eye-Tracked HUD** is installed (red4ext EyeTrackedHUD, mod 30603). It likely reads Tobii gaze too. That is a third Tobii consumer, so test the two-connection risk early, and check whether it exposes gaze to scripts.
- Installed RED4ext is 1.31.1, not 1.31.0 as in the work order.
- ctd_helper plugin is present, useful for crash triage.

## 6. Recommendation
Build DoF control as **route A or B, written fresh**, not copied:
1. Test route B (script only) in CET with a fixed focus value. If it visibly changes DoF, GazeDoF needs no native DoF plugin.
2. If B fails, test route A by calling ExamineAnything's `SetDof` (hands-off: call only, no edits). If that works, depend on it, or write our own small RED4ext plugin using the same hook once permissions are known.
3. Dynamic DoF reuse is a fallback only after permissions are confirmed.

**Estimate:** Phase 1 stays at about 1 day if B or A works; add 2 to 4 days only if neither does. Rest of the plan unchanged (prototype about 3 to 4 days).

## 7. Asks for you
1. Paste Dynamic DoF and XUtils permissions.
2. Run the CyberEye index scan above.
3. Approve Phase 1 and say whether to create D:\Repos\gazedof now (not created yet; nothing in the game folder was touched).
