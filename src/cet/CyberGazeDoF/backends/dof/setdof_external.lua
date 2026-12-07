-- INTERIM: SetDof/ResetDof from a plugin another mod installs (ExamineAnything's ExamineInteractionNative,
-- or XUtils). Called only; none of that code is copied. Remove once own_plugin ships.
return require("backends/dof/native_factory")(
    "setdof_external", "External SetDof plugin",
    { "MisterChedda.ExamineInteraction.Native.SetDof", "XUtils.Native.SetDof" },
    { "MisterChedda.ExamineInteraction.Native.ResetDof", "XUtils.Native.ResetDof" })
