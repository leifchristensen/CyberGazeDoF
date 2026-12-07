# Option B research: reading the depth buffer ourselves

Why: the ray scan (2026-12-07) showed none of 18 collision groups contains the first-person arm or weapon, so the
physics ray passes through them. The game's depth buffer does contain them (ReShade DisplayDepth screenshot).

## Findings (from web searches; not yet verified against source or in game)
- ReShade's Generic Depth add-on picks the depth buffer with heuristics (draw calls, aspect ratio, buffer type) and
  stores it in per-swapchain private data. Its D3D12 detection is game-dependent; one forum report says depth saving
  failed on Cyberpunk DX12. Source to read: crosire/reshade, addons/generic_depth/generic_depth.cpp.
- Present hooks: kiero (MinHook/SafetyHook back ends) hooks IDXGISwapChain::Present for D3D12; GetDevice tells D3D11/D3D12.
- RED4ext SDK: plugin entry is Main(PluginHandle, EMainReason, Sdk*); native functions register in PostRegisterTypes;
  hooks use Sdk->hooking Attach/Detach (since 1.30.0). SDK licence not confirmed here: check its LICENSE file.
- D3D12 readback: destination must be a READBACK-heap buffer; a fence tells when the copy finished. A depth-stencil
  source must be copied as a whole subresource (no source box), then the texel is indexed on the CPU.
  That is a full-plane copy each frame; copy at most every few frames or only on demand.
- Cyberpunk-specific unknowns: DLSS/frame generation (depth may be at render resolution, not output), reversed depth
  (ReShade showed REVERSED=1), and a RedEngine tool notes DLSS interferes with buffer sampling.

## Proposed spike (read-only, changes no DoF)
RED4ext plugin hooks Present and command-list calls, picks a depth candidate (depth format, render resolution, most draws),
copies it to a readback buffer every N frames, logs the value at a gaze point, exposes GetDepthAt(x, y) to Lua later.
Needs: VS "Desktop development with C++", RED4ext.SDK, MinHook (BSD). No Ghidra needed for this part.
Open questions: which command queue to copy on, depth buffer state at Present time, linearising reversed depth to metres.
