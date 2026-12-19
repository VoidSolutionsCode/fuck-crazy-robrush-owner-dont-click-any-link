local Workspace = game:GetService("Workspace")

local VehicleRollbackActuator = {}
local lastApplied = setmetatable({}, { __mode = "k" })
local groundClearance = 0.1

local function validSequence(sequence)
    return type(sequence) == "number" and sequence >= 1
        and sequence < math.huge and sequence % 1 == 0
end

local function validPivot(pivot)
    if typeof(pivot) ~= "CFrame" then return false end
    for _, component in ipairs({pivot:GetComponents()}) do
        if component ~= component or math.abs(component) >= math.huge then return false end
    end
    return true
end

local function controlledRoot(vehicle)
    if typeof(vehicle) ~= "Instance" or not vehicle:IsA("Model") or not vehicle:IsDescendantOf(Workspace) then
        return nil
    end
    local root = vehicle.PrimaryPart
    if not root or root.Anchored or root.AssemblyRootPart ~= root or root:GetNetworkOwner() ~= nil then
        return nil
    end
    return root
end

local function findSafeTarget(vehicle, root, pivot)
    local bounds, size = vehicle:GetBoundingBox()
    local target = pivot * vehicle:GetPivot():ToObjectSpace(bounds)
    if not (target.UpVector:Dot(Vector3.yAxis) >= 0.95) then
        return false, "unsafe_orientation"
    end

    local exclusions = { vehicle }
    local attachedOccupants = {}
    local allowedCharacters = {}
    for _, item in vehicle:GetDescendants() do
        if item:IsA("BasePart") and (item.Anchored or item.AssemblyRootPart ~= root) then
            return false, "multi_assembly_unverified"
        end
        if item:IsA("Seat") or item:IsA("VehicleSeat") then
            local humanoid = item.Occupant
            if humanoid and humanoid.SeatPart == item and humanoid.Parent then
                allowedCharacters[humanoid.Parent] = true
            end
        end
    end
    for _, connected in root:GetConnectedParts(true) do
        if not connected:IsDescendantOf(vehicle) then
            local known = false
            for character in pairs(allowedCharacters) do
                if connected:IsDescendantOf(character) then
                    known = true
                    break
                end
            end
            if not known then return false, "assembly_unverified" end
            table.insert(attachedOccupants, connected)
            table.insert(exclusions, connected)
        end
    end

    local overlap = OverlapParams.new()
    overlap.FilterType = Enum.RaycastFilterType.Exclude
    overlap.FilterDescendantsInstances = exclusions
    overlap.CollisionGroup = root.CollisionGroup
    overlap.RespectCanCollide = true
    overlap.MaxParts = 1


    local checkedSize = Vector3.new(size.X, math.max(0.05, size.Y - groundClearance), size.Z)
    if #Workspace:GetPartBoundsInBox(target + Vector3.new(0, groundClearance / 2, 0), checkedSize, overlap) > 0 then
        return false, "target_occupied"
    end

    local currentPivot = vehicle:GetPivot()
    for _, occupantPart in attachedOccupants do
        local destination = pivot * currentPivot:ToObjectSpace(occupantPart.CFrame)
        if #Workspace:GetPartBoundsInBox(destination, occupantPart.Size, overlap) > 0 then
            return false, "occupant_target_occupied"
        end
    end

    local ray = RaycastParams.new()
    ray.FilterType = Enum.RaycastFilterType.Exclude
    ray.FilterDescendantsInstances = exclusions
    ray.CollisionGroup = root.CollisionGroup
    ray.RespectCanCollide = true
    for _, offset in ipairs({
        Vector3.zero,
        Vector3.new(size.X * 0.3, 0, size.Z * 0.3),
        Vector3.new(-size.X * 0.3, 0, -size.Z * 0.3),
    }) do
        local origin = target:PointToWorldSpace(offset)
        local support = Workspace:Raycast(origin, -Vector3.yAxis * (size.Y / 2 + 0.35), ray)
        if not support or (support.Instance ~= Workspace.Terrain and not support.Instance.Anchored)
            or support.Normal:Dot(Vector3.yAxis) < 0.7 then
            return false, "target_unsupported"
        end
    end
    return true
end

function VehicleRollbackActuator.checkpointSafe(vehicle, pivot)
    if not validPivot(pivot) then return false, "checkpoint_mismatch" end
    local root = controlledRoot(vehicle)
    if not root then return false, "vehicle_not_server_controlled" end
    return findSafeTarget(vehicle, root, pivot)
end



function VehicleRollbackActuator.apply(vehicle, decision, checkpoint, sessionId, incidentSequence)
    if not decision or decision.action ~= "rollback" then
        return false, "no_rollback_requested"
    end
    if type(sessionId) ~= "string" or sessionId == "" or not validSequence(incidentSequence)
        or not checkpoint or checkpoint.safe ~= true or checkpoint.vehicleSession ~= sessionId
        or type(checkpoint.id) ~= "string" or checkpoint.id == "" or checkpoint.id ~= decision.checkpointId
        or not validPivot(checkpoint.pivot) then
        return false, "checkpoint_mismatch"
    end
    local root = controlledRoot(vehicle)
    if not root then
        return false, "vehicle_not_server_controlled"
    end

    local prior = lastApplied[vehicle]
    if prior and prior.sessionId == sessionId and incidentSequence <= prior.sequence then
        return false, "incident_already_applied"
    end

    local safe, reason = findSafeTarget(vehicle, root, checkpoint.pivot)
    if not safe then
        return false, reason
    end

    vehicle:PivotTo(checkpoint.pivot)
    root.AssemblyLinearVelocity = Vector3.zero
    root.AssemblyAngularVelocity = Vector3.zero
    lastApplied[vehicle] = { sessionId = sessionId, sequence = incidentSequence }
    return true, "applied"
end

return VehicleRollbackActuator
