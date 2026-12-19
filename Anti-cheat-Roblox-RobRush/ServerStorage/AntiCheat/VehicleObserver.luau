local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")

local VehicleObserver = {}
VehicleObserver.__index = VehicleObserver

local physicalContexts = {
    ground = true, air = true, unstable_orientation = true,
    support_unverified = true, authority_unverified = true, contact = true,
}

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function resolveDriver(seat, sessions)
    local humanoid = seat.Occupant
    if not humanoid then return nil, nil, "unoccupied" end
    local character = humanoid.Parent
    local player = character and Players:GetPlayerFromCharacter(character)
    if not player or humanoid.Health <= 0 or humanoid.SeatPart ~= seat then
        return nil, nil, "driver_unverified"
    end
    local id, current = sessions:get(player)
    if not id or current ~= character then return nil, nil, "driver_unverified" end
    return player, id, "occupied"
end


local function capture(record)
    local model, body, seat = record.model, record.root, record.seat
    if not model:IsDescendantOf(Workspace) or model.PrimaryPart ~= body
        or not body:IsDescendantOf(model) or not seat:IsDescendantOf(model)
        or body.Anchored or body.AssemblyRootPart ~= body or seat.AssemblyRootPart ~= body then
        return nil
    end
    if body:GetNetworkOwner() ~= nil then return { context = "authority_unverified" } end

    local velocity = body.AssemblyLinearVelocity
    local cf = body.CFrame
    local reading = {
        planarSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude,
        verticalSpeed = velocity.Y,
        pivot = model:GetPivot(),
        trusted = true,
    }
    if cf.UpVector:Dot(Vector3.yAxis) < 0.75 then
        reading.context = "unstable_orientation"
        return reading
    end
    local exclusions = { model }
    if seat.Occupant then table.insert(exclusions, seat.Occupant.Parent) end
    local ray = RaycastParams.new()
    ray.FilterType = Enum.RaycastFilterType.Exclude
    ray.FilterDescendantsInstances = exclusions
    ray.RespectCanCollide = true
    ray.CollisionGroup = body.CollisionGroup
    local half = body.Size * 0.5
    local grounded = false
    local uncertainSupport = false
    for _, offset in ipairs({
        Vector3.zero,
        Vector3.new(half.X * 0.7, 0, half.Z * 0.7),
        Vector3.new(-half.X * 0.7, 0, half.Z * 0.7),
        Vector3.new(half.X * 0.7, 0, -half.Z * 0.7),
        Vector3.new(-half.X * 0.7, 0, -half.Z * 0.7),
    }) do
        local origin = cf:PointToWorldSpace(offset)
        local hit = Workspace:Raycast(origin, -Vector3.yAxis * (half.Y + record.probeClearance), ray)
        if hit then
            if (hit.Instance == Workspace.Terrain or hit.Instance.Anchored)
                and hit.Normal:Dot(Vector3.yAxis) >= 0.65 then
                grounded = true
            else
                uncertainSupport = true
            end
        end
    end
    reading.grounded = grounded
    reading.context = if uncertainSupport then "support_unverified" elseif grounded then "ground" else "air"
    return reading
end

function VehicleObserver.new(sessions, evidence, policy, actuator, config, dependencies)
    assert(sessions and evidence and policy and actuator and config)
    assert(finite(config.sampleInterval) and config.sampleInterval > 0)
    assert(finite(config.maxSamples) and config.maxSamples % 1 == 0 and config.maxSamples >= 3 and config.maxSamples <= 120)
    assert(finite(config.contactHold) and config.contactHold >= 0)
    dependencies = dependencies or {}
    return setmetatable({
        sessions = sessions, evidence = evidence, policy = policy, actuator = actuator,
        config = table.clone(config), capture = dependencies.capture or capture,
        resolveDriver = dependencies.resolveDriver or resolveDriver,
        makeId = dependencies.makeId or function() return HttpService:GenerateGUID(false) end,
        clock = dependencies.clock or time,
        records = {},
        health = { sampled = 0, captureErrors = 0, invalidSamples = 0, auditFailures = 0, policyErrors = 0, corrections = 0, correctionErrors = 0, retired = 0 },
    }, VehicleObserver)
end

local function clearWindow(record)
    table.clear(record.window)
    record.windowCheckpoint = nil
end

local function resetPhysicalReference(record)
    clearWindow(record)
    record.lastTime = nil
    record.checkpoint = nil
    record.lastFinding = nil
end

function VehicleObserver:register(model, seat, profile, options)
    assert(typeof(model) == "Instance" and model:IsA("Model") and model:IsDescendantOf(Workspace))
    assert(typeof(seat) == "Instance" and seat:IsA("VehicleSeat") and seat:IsDescendantOf(model))
    assert(model.PrimaryPart and not self.records[model])
    assert(type(profile) == "table" and self.policy.isValidProfile(profile), "Invalid vehicle profile")
    options = options or {}
    assert(not options.fixture or RunService:IsStudio(), "Fixtures are Studio only")
    local record = {
        model = model, root = model.PrimaryPart, seat = seat, profile = table.clone(profile),
        fixture = options.fixture == true, correction = options.correction == true and options.fixture ~= true,
        probeClearance = options.probeClearance or 0.8,
        checkpointVerticalSpeed = options.checkpointVerticalSpeed or 5,
        session = self.makeId(), window = {}, incident = 0,
        counts = {}, findings = 0, corrections = 0, errors = 0, transitions = 0,
        contactUntil = -math.huge, connections = {},
    }
    assert(finite(record.probeClearance) and record.probeClearance > 0)
    assert(finite(record.checkpointVerticalSpeed) and record.checkpointVerticalSpeed >= 0)
    record.connections.occupant = seat:GetPropertyChangedSignal("Occupant"):Connect(function()
        record.sessionDirty = true
    end)
    if record.root.CanTouch then
        record.connections.contact = record.root.Touched:Connect(function(other)
            if other.CanCollide and not other.Anchored and not other:IsDescendantOf(model)
                and other.AssemblyRootPart ~= record.root then
                record.contactUntil = self.clock() + self.config.contactHold
            end
        end)
    end
    self.records[model] = record
end

function VehicleObserver:unregister(model)
    local record = self.records[model]
    if not record then return end
    for _, connection in pairs(record.connections) do connection:Disconnect() end
    self.records[model] = nil
    self.health.retired += 1
end



function VehicleObserver:rebase(model)
    local record = self.records[model]
    if not record then return false end
    resetPhysicalReference(record)
    record.contactUntil = -math.huge
    record.rebases = (record.rebases or 0) + 1
    return true
end

function VehicleObserver:_report(record, reason, subject)
    local playerId = record.driver and record.driver.UserId
    local ok = pcall(function()
        self.evidence:record("vehicle_motion", reason, playerId, subject)
    end)
    if not ok then self.health.auditFailures += 1 end
end

function VehicleObserver:_checkpoint(record, now, reading)
    if not reading.grounded or reading.planarSpeed > record.profile.speedLimit
        or math.abs(reading.verticalSpeed) > record.checkpointVerticalSpeed or typeof(reading.pivot) ~= "CFrame" then
        return
    end

    local ok, safe = pcall(self.actuator.checkpointSafe, record.model, reading.pivot)
    if ok and safe then
        record.checkpoint = {
            safe = true, id = self.makeId(), vehicleSession = record.session,
            time = now, pivot = reading.pivot,
        }
    end
end

function VehicleObserver:_setContext(record, context)
    record.context = context
    record.counts[context] = (record.counts[context] or 0) + 1
end

function VehicleObserver:_driverContext(record)
    local driver, token, status = self.resolveDriver(record.seat, self.sessions)
    if record.driver ~= driver or record.driverToken ~= token or record.driverStatus ~= status or record.sessionDirty then
        record.session = self.makeId()
        record.driver, record.driverToken, record.driverStatus = driver, token, status
        record.sessionDirty = false
        record.incident = 0
        record.transitions += 1
        resetPhysicalReference(record)
    end
    return status
end

function VehicleObserver:stepVehicle(model, now)
    local record = self.records[model]
    if not record then return "not_registered" end
    if not finite(now) or now < 0 then return "invalid_clock" end
    if not model:IsDescendantOf(Workspace) or model.PrimaryPart ~= record.root
        or not record.root:IsDescendantOf(model) or not record.seat:IsDescendantOf(model) then
        self:unregister(model)
        return "removed"
    end
    local driverStatus = self:_driverContext(record)
    local ok, reading = pcall(self.capture, record)
    if not ok or type(reading) ~= "table" then
        self.health.captureErrors += 1
        record.errors += 1
        resetPhysicalReference(record)
        self:_setContext(record, "capture_unavailable")
        return "capture_unavailable"
    end
    self.health.sampled += 1

    local context = if type(reading.context) == "string" and physicalContexts[reading.context] then reading.context else "unknown_context"
    if context == "ground" or context == "air" then
        if now <= record.contactUntil then
            context = "contact"
        elseif driverStatus ~= "occupied" and not (driverStatus == "unoccupied" and record.fixture) then
            context = driverStatus
        end
    end
    if context ~= "ground" and context ~= "air" then
        resetPhysicalReference(record)
        self:_setContext(record, context or "unknown_context")
        return record.context
    end
    if reading.trusted ~= true or type(reading.grounded) ~= "boolean"
        or reading.grounded ~= (context == "ground") or not finite(reading.planarSpeed)
        or reading.planarSpeed < 0 or not finite(reading.verticalSpeed) then
        self.health.invalidSamples += 1
        resetPhysicalReference(record)
        self:_setContext(record, "invalid_sample")
        return "invalid_sample"
    end

    self:_setContext(record, context)
    if record.lastTime and (now <= record.lastTime or now - record.lastTime > record.profile.maximumSampleGap) then
        resetPhysicalReference(record)
    end
    if #record.window == 0 then
        self:_checkpoint(record, now, reading)
        record.windowCheckpoint = record.checkpoint
    end

    local sample = {
        time = now, vehicleSession = record.session, trusted = true,
        planarSpeed = reading.planarSpeed, verticalSpeed = reading.verticalSpeed, grounded = reading.grounded,
    }
    table.insert(record.window, sample)
    record.lastTime = now
    if #record.window < 3 then return "window_incomplete" end
    local evaluated, decision = pcall(self.policy.evaluate, record.profile, record.window, record.windowCheckpoint)
    if not evaluated or type(decision) ~= "table" then
        self.health.policyErrors += 1
        resetPhysicalReference(record)
        return "policy_unavailable"
    end
    if decision.reason == "window_incomplete" and #record.window < self.config.maxSamples then
        return decision.reason
    end

    local checkpoint = record.windowCheckpoint
    clearWindow(record)
    record.lastDecision = decision.reason
    if decision.action == "rollback" or decision.reason == "no_safe_checkpoint" then
        if record.lastFinding ~= decision.reason then
            record.findings += 1
            record.lastFinding = decision.reason
            record.incident += 1
            self:_report(record, decision.reason, string.format("planar=%.2f vertical=%.2f", reading.planarSpeed, reading.verticalSpeed))
            if record.correction and decision.action == "rollback" and record.driver then

                local driver, token, status = self.resolveDriver(record.seat, self.sessions)
                if status == "occupied" and driver == record.driver and token == record.driverToken and not record.sessionDirty then
                    local applied, success, reason = pcall(self.actuator.apply, model, decision, checkpoint, record.session, record.incident)
                    if applied and success then
                        self.health.corrections += 1
                        record.corrections += 1
                        self:_report(record, "correction_applied", decision.reason)
                        resetPhysicalReference(record)
                    else
                        self.health.correctionErrors += 1
                        self:_report(record, "correction_unavailable", if applied and type(reason) == "string" then reason else "actuator_failed")
                    end
                end
            end
        end
    elseif decision.action == "allow" then
        record.lastFinding = nil
        self:_checkpoint(record, now, reading)
    end
    return decision.reason
end

function VehicleObserver:statusFor(model)
    local record = self.records[model]
    if not record then return nil end
    return {
        context = record.context, counts = table.clone(record.counts),
        findings = record.findings, corrections = record.corrections, errors = record.errors,
        driverTransitions = record.transitions, rebases = record.rebases or 0,
        driverId = record.driver and record.driver.UserId, lastDecision = record.lastDecision,
    }
end

function VehicleObserver:healthSnapshot()
    local result = table.clone(self.health)
    local count = 0
    for _ in pairs(self.records) do count += 1 end
    result.registered = count
    result.running = self.connection ~= nil
    return result
end

function VehicleObserver:start()
    if self.connection then return end
    assert(RunService:IsServer(), "VehicleObserver must run on the server")
    self.connection = RunService.PostSimulation:Connect(function()
        local now = self.clock()
        if self.lastTick and now - self.lastTick < self.config.sampleInterval then return end
        self.lastTick = now
        for model in pairs(self.records) do
            local ok = pcall(self.stepVehicle, self, model, now)
            if not ok then
                self.health.captureErrors += 1
                local record = self.records[model]
                if record then resetPhysicalReference(record) end
            end
        end
    end)
end

function VehicleObserver:stop()
    if self.connection then self.connection:Disconnect() self.connection = nil end
    self.lastTick = nil
    for model in pairs(self.records) do self:unregister(model) end
end

return VehicleObserver
