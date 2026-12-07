-- FUTURE: CyberGazeDoF's own RED4ext plugin (hooks the engine's DoF passes, no third-party dependency).
-- It does not exist yet, so probe() fails and the registry falls through to the next backend.
-- When the plugin ships, it only has to register these global natives; nothing else in the mod changes.
return require("backends/dof/native_factory")(
    "own_plugin", "CyberGazeDoF plugin",
    { "CyberGazeDoF.SetDof" },
    { "CyberGazeDoF.ResetDof" })
