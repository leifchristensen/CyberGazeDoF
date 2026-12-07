-- Builds a DoF backend around a native SetDof/ResetDof pair exposed by a RED4ext plugin.
-- Our own plugin and the third-party plugin expose the same call shape, so both are the same code with different names.
return function(id, label, setNames, resetNames)
    local B = { id = id, label = label }
    local setFn, resetFn, setName

    local function find(names)
        for _, n in ipairs(names) do
            local ok, fn = pcall(function() return Game[n] end)
            if ok and type(fn) == "function" then return n, fn end
        end
        return nil, nil
    end

    function B.probe()
        local n, fn = find(setNames)
        if not fn then return false, "native SetDof not found" end
        return true, n
    end

    function B.init()
        setName, setFn = find(setNames)
        local _, r = find(resetNames)
        resetFn = r
        if not setFn then error("SetDof vanished") end
    end

    -- far plane only: near blur/focus -1 means "off", matching how the reference plugin is called.
    function B.apply(focus, blur, intensity)
        if not setFn then return false end
        return setFn(intensity, -1.0, -1.0, blur, focus, false, true) == true
    end

    function B.release()
        if resetFn then return resetFn() end
        return false
    end

    return B
end
