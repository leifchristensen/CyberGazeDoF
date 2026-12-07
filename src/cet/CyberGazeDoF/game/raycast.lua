-- World raycast: nearest hit across several collision groups.
local Raycast = {}
local GROUPS = { "Static", "Terrain", "Dynamic", "Vehicle", "Water" }

-- pos/dir are {x,y,z}. Returns distance in metres or nil, and the group that hit.
function Raycast.distance(pos, dir, maxDist)
    local from = Vector4.new(pos.x, pos.y, pos.z, 1.0)
    local to = Vector4.new(pos.x + dir.x * maxDist, pos.y + dir.y * maxDist, pos.z + dir.z * maxDist, 1.0)
    local sq = Game.GetSpatialQueriesSystem()
    local best, bestGroup
    for _, g in ipairs(GROUPS) do
        local ok, hit, res = pcall(function() return sq:SyncRaycastByCollisionGroup(from, to, g, false, false) end)
        if ok and hit and res ~= nil then
            local p = res.position
            local d = math.sqrt((p.x - pos.x) ^ 2 + (p.y - pos.y) ^ 2 + (p.z - pos.z) ^ 2)
            if best == nil or d < best then best, bestGroup = d, g end
        end
    end
    return best, bestGroup
end

return Raycast
