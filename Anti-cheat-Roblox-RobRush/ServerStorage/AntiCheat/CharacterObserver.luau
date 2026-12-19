local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local CharacterMotionPolicy = require(script.Parent.CharacterMotionPolicy)
local CharacterIntegrityPolicy = require(script.Parent.CharacterIntegrityPolicy)
local CharacterBarriers = require(script.Parent.CharacterBarriers)
local CharacterObserver = {}
CharacterObserver.__index = CharacterObserver

local uncertainStates = {
    [Enum.HumanoidStateType.Climbing] = true,
    [Enum.HumanoidStateType.Swimming] = true,
    [Enum.HumanoidStateType.Ragdoll] = true,
    [Enum.HumanoidStateType.FallingDown] = true,
    [Enum.HumanoidStateType.Physics] = true,
    [Enum.HumanoidStateType.PlatformStanding] = true,
    [Enum.HumanoidStateType.GettingUp] = true,
    [Enum.HumanoidStateType.Seated] = true,
}



local function captureHumanoid(_, character, probeDistance)
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = humanoid and humanoid.RootPart
    if not humanoid or humanoid.Health <= 0 or not root
        or not root:IsDescendantOf(character) or not character:IsDescendantOf(Workspace) then
        return nil
    end

    local sample = { root = root, position = root.Position, upDot = math.clamp(root.CFrame.UpVector.Y, -1, 1) }
    local seat = humanoid.SeatPart
    if seat and (seat:IsA("Seat") or seat:IsA("VehicleSeat")) and seat.Occupant == humanoid then
        sample.mode = "seat"
        return sample
    end
    if uncertainStates[humanoid:GetState()] or root.Anchored then
        sample.mode = "uncertain"
        return sample
    end



    local ray = RaycastParams.new()
    ray.FilterDescendantsInstances = { character }
    ray.FilterType = Enum.RaycastFilterType.Exclude
    ray.IgnoreWater = true
    ray.RespectCanCollide = true
    ray.CollisionGroup = root.CollisionGroup
    local radius = math.min(root.Size.X, root.Size.Z) * 0.35
    local result
    local dynamicOrSteep = false
    for _, offset in ipairs({Vector3.zero, Vector3.xAxis * radius, -Vector3.xAxis * radius,
        Vector3.zAxis * radius, -Vector3.zAxis * radius}) do
        local hit = Workspace:Raycast(root.Position + offset, Vector3.new(0, -probeDistance, 0), ray)
        if hit then
            if hit.Normal.Y >= 0.5 and (hit.Instance == Workspace.Terrain or hit.Instance.Anchored) then
                if not result or hit.Distance < result.Distance then result = hit end
            else
                dynamicOrSteep = true
            end
        end
    end
    if not result then
        sample.mode = if dynamicOrSteep then "uncertain" else "air"
        sample.supportAbsent = not dynamicOrSteep
        return sample
    end

    if humanoid.FloorMaterial == Enum.Material.Air or dynamicOrSteep then
        sample.mode = if dynamicOrSteep then "uncertain" else "air"
        sample.supportAbsent = false
        return sample
    end
    local support = result.Instance
    if support == Workspace.Terrain then
        sample.supportFrame = CFrame.identity
    elseif support:IsA("BasePart") and support.Anchored then
        sample.supportFrame = support.CFrame
    else
        sample.mode = "uncertain"
        return sample
    end
    sample.mode = "ground"
    sample.supportAbsent = false
    sample.support = support
    return sample
end

function CharacterObserver.new(sessions, evidence, config, capture, clock)
    assert(sessions and evidence and config)
    assert(type(config.sampleInterval) == "number" and config.sampleInterval > 0 and config.sampleInterval < math.huge)
    assert(type(config.probeDistance) == "number" and config.probeDistance > 0 and config.probeDistance < math.huge)
    return setmetatable({
        sessions = sessions,
        evidence = evidence,
        policy = CharacterMotionPolicy.new(config.profile),
        integrity = if config.integrity then CharacterIntegrityPolicy.new(config.integrity) else nil,
        barriers = if config.integrity then CharacterBarriers.new() else nil,
        capture = capture or captureHumanoid,
        clock = clock or time,
        sampleInterval = config.sampleInterval,
        probeDistance = config.probeDistance,
        states = {},
        connections = {},
        lastTick = nil,
        health = { ticks = 0, sampled = 0, captureErrors = 0, invalidSamples = 0, findings = 0,
            auditFailures = 0, geometryErrors = 0, modeSamples = {}, networkSamples = {}, reasons = {} },
    }, CharacterObserver)
end

function CharacterObserver:registerBarrier(part)
    assert(self.barriers, "Character integrity must be configured")
    self.barriers:register(part)
end

function CharacterObserver:unregisterBarrier(part)
    if self.barriers then self.barriers:unregister(part) end
end

function CharacterObserver:registerTerrainRegion(region)
    assert(self.barriers, "Character integrity must be configured")
    self.barriers:registerTerrainRegion(region)
end

function CharacterObserver:unregisterTerrainRegion(region)
    if self.barriers then self.barriers:unregisterTerrainRegion(region) end
end

local function serverPing(player)
    if typeof(player) ~= "Instance" or not player:IsA("Player") then return nil end
    local ok, seconds = pcall(player.GetNetworkPing, player)
    if ok and type(seconds) == "number" and seconds >= 0 and seconds < math.huge then
        return seconds * 1000
    end
    return nil
end

function CharacterObserver:forget(player)
    self.states[player] = nil
end



function CharacterObserver:rebase(player, character)
    local session, current = self.sessions:get(player)
    if not session or current ~= character then return false end
    self:forget(player)
    return true
end

function CharacterObserver:stepPlayer(player, now)
    local session, character = self.sessions:get(player)
    if not session then
        self:forget(player)
        return "no_session"
    end
    local ok, sample = pcall(self.capture, player, character, self.probeDistance)
    if not ok then
        self.health.captureErrors += 1
        self:forget(player)
        return "capture_error"
    end
    if type(sample) ~= "table" or typeof(sample.root) ~= "Instance"
        or not sample.root:IsA("BasePart") or not sample.root:IsDescendantOf(character) then
        self:forget(player)
        return "capture_unavailable"
    end
    sample = table.clone(sample)
    sample.session = session
    sample.at = now
    sample.pingMs = serverPing(player)
    local record = self.states[player]
    if not record or record.root ~= sample.root or record.session ~= session then
        record = { root = sample.root, session = session, count = 0, findings = 0 }
        self.states[player] = record
    end
    local state, findings, status = self.policy:observe(record.state, sample)
    record.state = state
    if self.integrity then
        local previous = record.integrityState and record.integrityState.last
        local geometry
        if typeof(sample.position) == "Vector3" and (sample.mode == "air" or sample.mode == "ground") then
            local ok, result = pcall(self.barriers.inspect, self.barriers,
                previous and previous.position, sample.position, sample.root.CollisionGroup)
            if ok then geometry = result else self.health.geometryErrors += 1 end
        end
        local integrityState, observed = self.integrity:observe(record.integrityState, sample, geometry)
        record.integrityState = integrityState
        record.network = self.integrity:networkQuality(sample)
        self.health.networkSamples[record.network] = (self.health.networkSamples[record.network] or 0) + 1
        for _, finding in ipairs(observed) do table.insert(findings, finding) end
    end
    record.pingMs = sample.pingMs
    self.health.sampled += 1
    if state then
        self.health.modeSamples[sample.mode] = (self.health.modeSamples[sample.mode] or 0) + 1
    else
        self.health.invalidSamples += 1
    end
    record.count += 1
    record.mode = sample.mode
    record.status = status
    for _, finding in ipairs(findings) do
        record.findings += 1
        self.health.findings += 1
        self.health.reasons[finding.reason] = (self.health.reasons[finding.reason] or 0) + 1
        local ping = finding.pingMs or sample.pingMs
        local summary = string.format("observed=%.2f elapsed=%.2f network=%s pingMs=%s", finding.observed,
            finding.elapsed, finding.network or record.network or "unknown", if ping then string.format("%.1f", ping) else "unknown")
        local recorded = pcall(function()
            self.evidence:record("character_motion", finding.reason, player.UserId, summary)
        end)
        if not recorded then self.health.auditFailures += 1 end
    end
    return status
end

function CharacterObserver:statusFor(player)
    local record = self.states[player]
    if not record then return nil end
    return {
        count = record.count, findings = record.findings,
        mode = record.mode, status = record.status, network = record.network, pingMs = record.pingMs,
    }
end

function CharacterObserver:healthSnapshot()
    local health = table.clone(self.health)
    health.modeSamples = table.clone(self.health.modeSamples)
    health.networkSamples = table.clone(self.health.networkSamples)
    health.reasons = table.clone(self.health.reasons)
    health.running = self.connections.tick ~= nil
    return health
end

function CharacterObserver:start()
    if self.connections.tick then return end
    assert(RunService:IsServer(), "CharacterObserver must run on the server")
    self.connections.removing = Players.PlayerRemoving:Connect(function(player)
        self:forget(player)
    end)
    self.connections.tick = RunService.PostSimulation:Connect(function()
        local now = self.clock()
        if self.lastTick ~= nil and now - self.lastTick < self.sampleInterval then return end
        self.lastTick = now
        self.health.ticks += 1
        for _, player in Players:GetPlayers() do
            self:stepPlayer(player, now)
        end
    end)
end

function CharacterObserver:stop()
    for _, connection in pairs(self.connections) do connection:Disconnect() end
    table.clear(self.connections)
    table.clear(self.states)
    self.lastTick = nil
end

return CharacterObserver
