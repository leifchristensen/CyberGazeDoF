-- Always-available fallback: pretends the player looks at the screen centre.
return {
    id = "screen_centre", label = "Screen centre (no tracker)",
    probe = function() return true, "always available" end,
    sample = function() return { valid = true, x = 0.5, y = 0.5 } end,
}
