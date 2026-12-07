-- Logging: writes CyberGazeDoF.log in the mod folder and keeps recent lines for the on-screen debug window.
-- Levels: 1 error, 2 warn, 3 info, 4 debug. Raise Log.level to 4 for detail.
local Log = { level = 3, lines = {}, file = "CyberGazeDoF_mod.log" }
local NAMES = { "ERROR", "WARN", "INFO", "DEBUG" }

function Log.write(level, msg)
    if level > Log.level then return end
    local text = os.date("%H:%M:%S ") .. NAMES[level] .. " " .. tostring(msg)
    table.insert(Log.lines, 1, text)
    if #Log.lines > 14 then table.remove(Log.lines) end
    pcall(function()
        local f = io.open(Log.file, "a")
        if f then f:write(text .. "\n"); f:close() end
    end)
end

function Log.error(m) Log.write(1, m) end
function Log.warn(m) Log.write(2, m) end
function Log.info(m) Log.write(3, m) end
function Log.debug(m) Log.write(4, m) end

-- Runs fn under pcall and logs the outcome. Returns ok, result1, result2.
function Log.try(label, fn)
    local ok, a, b = pcall(fn)
    if ok then
        Log.info(label .. ": OK " .. tostring(a) .. (b ~= nil and (" / " .. tostring(b)) or ""))
    else
        Log.error(label .. ": FAIL " .. tostring(a))
    end
    return ok, a, b
end

return Log
