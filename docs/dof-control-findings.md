# How the game's DoF can be driven (findings, 7 Dec 2026)

Source: ExamineAnything's plaintext scripts and the readable strings and RED4ext log lines of its plugin. No disassembly was done and no code was copied.

## Route B (camera animation inputs) fails
- Tested in game: the calls succeed and the blur does not change.
- ExamineAnything's own script comment says it tried the same camera inputs and they "did not reach the rendered camera", then moved to a native hook.
- Likely reason (inference, not verified): the inputs feed the camera's animation graph, not the renderer's DoF pass in normal gameplay.

## What the working plugin does
- It is a RED4ext plugin that attaches two hooks into the game exe through RED4ext's hooking API (log lines, patch 2.5):
  - "native DOF separable override": the engine's DoF blur pass.
  - "native combined-DOF compositor override": the pass that composites the blur into the frame.
- Each hook target is found by an address that RED4ext resolves (the plugin imports `RED4ext_ResolveAddress`), then checked against a byte signature. If the bytes differ it disables itself with "signature mismatch", so a game patch cannot crash it, it just switches off.
- While `SetDof(...)` is active, the hooks replace the engine's DoF parameters (intensity, near and far focus and blur planes) with the values the script passed. `ResetDof()` releases them. Scripts reach it as a global native function.
- It needs no setting in the game's graphics menu to be on.

## Consequence for a dependency-free CyberGazeDoF
We need our own RED4ext plugin that hooks the same two engine passes in the 2.5 exe:
1. Find the two functions in the user's own Cyberpunk2077.exe (disassembler such as Ghidra, local only).
2. Ship only the address hash and byte signature, never game code.
3. Fail safe on signature mismatch, like the reference plugin.
4. Expect to re-find the addresses after each game patch.

Alternative with no native code: the game's own scene camera override (`scneventsCameraParamsEvent`, overrideDof). It needs a custom .scene file and a quest-voiceset swap, which is invasive and is only ExamineAnything's fallback.
