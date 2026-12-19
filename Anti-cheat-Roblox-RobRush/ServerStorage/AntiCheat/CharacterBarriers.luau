local Workspace = game:GetService("Workspace")
local PhysicsService = game:GetService("PhysicsService")

local CharacterBarriers = {}
CharacterBarriers.__index = CharacterBarriers

local function validVector(value)
    return typeof(value) == "Vector3"
        and math.abs(value.X) < math.huge and math.abs(value.Y) < math.huge
        and math.abs(value.Z) < math.huge
end

local function eligible(part)
    return typeof(part) == "Instance" and part:IsA("Part") and part.Shape == Enum.PartType.Block
        and part.Anchored and part.CanCollide and part:IsDescendantOf(Workspace)
end

function CharacterBarriers.new()
    return setmetatable({ parts = {}, geometry = {}, terrainRegions = {} }, CharacterBarriers)
end



function CharacterBarriers:register(part)
    assert(eligible(part), "Expected a solid, anchored, block-shaped server barrier")
    if not self.geometry[part] then
        table.insert(self.parts, part)
    end
    self.geometry[part] = { frame = part.CFrame, size = part.Size }
end

function CharacterBarriers:unregister(part)
    self.geometry[part] = nil
    local index = table.find(self.parts, part)
    if index then table.remove(self.parts, index) end
end



function CharacterBarriers:registerTerrainRegion(region)
    assert(typeof(region) == "Region3" and validVector(region.CFrame.Position) and validVector(region.Size)
        and region.Size.X > 0 and region.Size.Y > 0 and region.Size.Z > 0, "Expected a finite Terrain region")
    if not table.find(self.terrainRegions,region) then
        table.insert(self.terrainRegions,region)
    end
end

function CharacterBarriers:unregisterTerrainRegion(region)
    local index = table.find(self.terrainRegions,region)
    if index then table.remove(self.terrainRegions,index) end
end

function CharacterBarriers:_current(part)
    local original = self.geometry[part]
    return original and eligible(part) and part.CFrame == original.frame and part.Size == original.size
end

local function inside(part, position)
    local point = part.CFrame:PointToObjectSpace(position)
    local half = part.Size * 0.5
    local margin = 0.15
    return math.abs(point.X) < half.X - margin and math.abs(point.Y) < half.Y - margin
        and math.abs(point.Z) < half.Z - margin
end

function CharacterBarriers:_inspectParts(previous, current, collisionGroup)
    if #self.parts == 0 or not validVector(current) then return {} end
    local overlap = OverlapParams.new()
    overlap.FilterType = Enum.RaycastFilterType.Include
    overlap.FilterDescendantsInstances = self.parts
    overlap.RespectCanCollide = true
    overlap.CollisionGroup = collisionGroup

    local result = {}
    for _, part in Workspace:GetPartBoundsInBox(CFrame.new(current), Vector3.one * 0.1, overlap) do
        if self:_current(part) and inside(part, current) then
            result.inside = part
            break
        end
    end

    if not validVector(previous) then return result end
    local delta = current - previous
    if delta.Magnitude < 0.05 or delta.Magnitude > 15000 then return result end
    local ray = RaycastParams.new()
    ray.FilterType = Enum.RaycastFilterType.Include
    ray.FilterDescendantsInstances = self.parts
    ray.RespectCanCollide = true
    ray.CollisionGroup = collisionGroup
    local first = Workspace:Raycast(previous, delta, ray)
    if not first or not self:_current(first.Instance) then return result end
    local reverse = Workspace:Raycast(current, -delta, ray)
    if reverse and reverse.Instance == first.Instance and not inside(first.Instance, previous)
        and not inside(first.Instance, current) then

        local thickness = (reverse.Position - first.Position).Magnitude
        if thickness > 0.3 and inside(first.Instance, (first.Position + reverse.Position) * 0.5) then
            result.crossed = first.Instance
        end
    end
    return result
end

local function pointInRegion(region, position)
    local delta = position - region.CFrame.Position
    local half = region.Size * .5
    return math.abs(delta.X) <= half.X and math.abs(delta.Y) <= half.Y and math.abs(delta.Z) <= half.Z
end

function CharacterBarriers:_denseTerrainAt(position)
    for _, region in self.terrainRegions do
        if pointInRegion(region,position) then
            local cell = Vector3.new(math.floor(position.X/4),math.floor(position.Y/4),math.floor(position.Z/4)) * 4
            local neighborhood = Region3.new(cell - Vector3.one*4,cell + Vector3.one*8)
            local materials,occupancies = Workspace.Terrain:ReadVoxels(neighborhood,4)


            for x=1,3 do
                for y=1,3 do
                    for z=1,3 do
                        local material = materials[x][y][z]
                        if material == Enum.Material.Air or material == Enum.Material.Water or occupancies[x][y][z] < .99 then
                            return false
                        end
                    end
                end
            end
            return true
        end
    end
    return false
end

local function overlapsSegmentBounds(region, previous, current)
    local center = region.CFrame.Position
    local half = region.Size*.5
    local low = center-half
    local high = center+half
    return math.max(previous.X,current.X) >= low.X and math.min(previous.X,current.X) <= high.X
        and math.max(previous.Y,current.Y) >= low.Y and math.min(previous.Y,current.Y) <= high.Y
        and math.max(previous.Z,current.Z) >= low.Z and math.min(previous.Z,current.Z) <= high.Z
end

function CharacterBarriers:_inspectTerrain(previous, current, collisionGroup, result)
    local terrain = Workspace.Terrain
    if #self.terrainRegions == 0 or not terrain.CanCollide
        or not PhysicsService:CollisionGroupsAreCollidable(collisionGroup,terrain.CollisionGroup) then return end
    if not result.inside and self:_denseTerrainAt(current) then
        result.inside = terrain
    end
    if result.crossed or not validVector(previous) then return end
    local delta = current-previous
    if delta.Magnitude < .05 or delta.Magnitude > 15000 then return end
    local nearRegion = false
    for _, region in self.terrainRegions do
        if overlapsSegmentBounds(region,previous,current) then
            nearRegion = true
            break
        end
    end
    if not nearRegion then return end
    local ray = RaycastParams.new()
    ray.FilterType = Enum.RaycastFilterType.Include
    ray.FilterDescendantsInstances = {terrain}
    ray.CollisionGroup = collisionGroup
    ray.RespectCanCollide = true
    ray.IgnoreWater = true
    local entry = Workspace:Raycast(previous,delta,ray)
    local exit = Workspace:Raycast(current,-delta,ray)
    if entry and exit and entry.Instance == terrain and exit.Instance == terrain
        and (exit.Position-entry.Position):Dot(delta.Unit) > 0
        and self:_denseTerrainAt((entry.Position+exit.Position)*.5) then
        result.crossed = terrain
    end
end

function CharacterBarriers:inspect(previous, current, collisionGroup)
    if not validVector(current) then return {} end
    local result = self:_inspectParts(previous,current,collisionGroup)
    self:_inspectTerrain(previous,current,collisionGroup,result)
    return result
end

return CharacterBarriers
