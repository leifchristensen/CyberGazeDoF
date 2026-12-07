-- Last resort: accepts everything and changes nothing, so the rest of the mod keeps running (and logging) safely.
return {
    id = "null", label = "No DoF control",
    probe = function() return true, "does nothing" end,
    apply = function() return false end,
    release = function() return true end,
}
