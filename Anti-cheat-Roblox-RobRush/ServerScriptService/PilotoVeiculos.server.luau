local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")

if not RunService:IsStudio() then
    return
end

local runtime = require(ServerStorage.AntiCheat.PilotRuntime)
local monitor = runtime.vehicleObserver
local completedMonitoring = {}
monitor:start()

local vehicleSnapshot = Instance.new("BindableFunction")
vehicleSnapshot.Name = "StudioVehicleSnapshot"
vehicleSnapshot.OnInvoke = function(model)
    return {
        health = monitor:healthSnapshot(),
        vehicle = if model then monitor:statusFor(model) else nil,
        completed = completedMonitoring,
    }
end
vehicleSnapshot.Parent = ServerStorage.AntiCheat

local course = Instance.new("Folder")
course.Name = "Pista Do Piloto"
course.Parent = workspace

local status = Instance.new("StringValue")
status.Name = "ResultadoPilotoVeiculos"
status.Value = "Em andamento"
status.Parent = ReplicatedStorage

local function part(class, name, size, cf, color, anchored)
    local item = Instance.new(class)
    item.Name = name
    item.Size = size
    item.CFrame = cf
    item.Color = color
    item.Anchored = anchored
    item.TopSurface = Enum.SurfaceType.Smooth
    item.BottomSurface = Enum.SurfaceType.Smooth
    return item
end

local function ground(name, size, cf, color)
    local item = part("Part", name, size, cf, color or Color3.fromRGB(62, 68, 79), true)
    item.CustomPhysicalProperties = PhysicalProperties.new(1, 0.65, 0.05)
    item.Parent = course
    return item
end

local floor = ground("Piso plano", Vector3.new(330, 2, 150), CFrame.new(10, -1, 0))
runtime.characterObserver:registerBarrier(floor)



local terrainBounds = Region3.new(Vector3.new(136,0,44),Vector3.new(160,24,68))
local tunnelBounds = Region3.new(Vector3.new(132,0,48),Vector3.new(164,12,64))
workspace.Terrain:FillRegion(terrainBounds,4,Enum.Material.Rock)
workspace.Terrain:FillRegion(tunnelBounds,4,Enum.Material.Air)
runtime.characterObserver:registerTerrainRegion(terrainBounds)
ground("Rampa", Vector3.new(28, 1.4, 15), CFrame.new(-2, 3.32, 49) * CFrame.Angles(0, 0, math.rad(17)), Color3.fromRGB(211, 148, 57))
for step = 1, 4 do
    local height = step * 0.55
    ground("Degrau " .. step, Vector3.new(2.5, height, 10), CFrame.new(step * 2.5, height / 2, 31), Color3.fromRGB(96, 143, 181))
end
local spawn = part("SpawnLocation", "Entrada", Vector3.new(7, 1, 7), CFrame.new(-26, 0.5, -3), Color3.fromRGB(88, 190, 151), true)
spawn.Neutral = true
spawn.Parent = course

local profiles = {
    Van = { size = Vector3.new(5.2, 2.2, 8.6), density = 1.8, drive = 42, cap = 44, color = Color3.fromRGB(75, 157, 229) },
    Spark = { size = Vector3.new(4.1, 1.8, 6.2), density = 1.15, drive = 50, cap = 52, color = Color3.fromRGB(244, 164, 73) },
}

local function makeVehicle(key, name, position, canDrive)
    local profile = profiles[key]
    local rig = Instance.new("Model")
    rig.Name = name
    rig.Parent = course
    local cf = CFrame.lookAt(position, position + Vector3.xAxis)
    local body = part("Part", "Chassi", profile.size, cf, profile.color, false)
    body.CustomPhysicalProperties = PhysicalProperties.new(profile.density, 0.025, 0.05, 100, 1)
    body.RootPriority = 127
    body.Parent = rig
    rig.PrimaryPart = body
    local seat = part("VehicleSeat", "Motorista", Vector3.new(2, 0.7, 2), cf * CFrame.new(0, profile.size.Y / 2 + 0.25, 0), Color3.fromRGB(30, 37, 47), false)
    seat.CanCollide = false
    seat.Massless = true
    seat.Disabled = not canDrive
    seat.Parent = rig
    local weld = Instance.new("WeldConstraint")
    weld.Part0 = body
    weld.Part1 = seat
    weld.Parent = body
    local attachment = Instance.new("Attachment")
    attachment.Parent = body
    local drive = Instance.new("VectorForce")
    drive.Name = "Tracao do piloto"
    drive.RelativeTo = Enum.ActuatorRelativeTo.World
    drive.ApplyAtCenterOfMass = true
    drive.Attachment0 = attachment
    drive.Parent = body
    local torque = Instance.new("Torque")
    torque.Attachment0 = attachment
    torque.RelativeTo = Enum.ActuatorRelativeTo.World
    torque.Parent = body
    local rays = RaycastParams.new()
    rays.FilterDescendantsInstances = {rig}
    rays.FilterType = Enum.RaycastFilterType.Exclude
    local vehicle = {
        rig = rig,
        body = body,
        seat = seat,
        rays = rays,
        manual = canDrive,
        command = 0,
    }
    local canSetOwner = body:CanSetNetworkOwnership()
    if canSetOwner then
        body:SetNetworkOwner(nil)
    end
    vehicle.connection = RunService.PreSimulation:Connect(function()
        if not body.Parent then
            return
        end
        local control = vehicle.command
        local steer = 0
        if vehicle.manual then
            control = if seat.Occupant then seat.ThrottleFloat else 0
            steer = if seat.Occupant then seat.SteerFloat else 0
        end
        local forward = body.CFrame.LookVector * Vector3.new(1, 0, 1)
        if forward.Magnitude < 0.1 then
            drive.Force = Vector3.zero
            return
        end
        forward = forward.Unit
        local contact = workspace:Raycast(body.Position, Vector3.new(0, -profile.size.Y / 2 - 0.8, 0), rays)
        if not contact then
            drive.Force = Vector3.zero
            torque.Torque = Vector3.zero
            return
        end
        local velocity = body.AssemblyLinearVelocity
        local speed = velocity:Dot(forward)
        local mass = body.AssemblyMass
        local remaining = math.max(0, profile.cap - speed * math.sign(control))
        local acceleration = math.min(profile.drive, remaining * 4) * control
        drive.Force = forward * mass * acceleration
        torque.Torque = Vector3.new(0, -steer * mass * 20, 0)
    end)

    monitor:register(rig, seat, {
        speedLimit = profile.cap,
        speedTolerance = 10,
        gravity = workspace.Gravity,
        minimumGravityFraction = 0.4,
        minimumWindow = 0.6,
        maximumSampleGap = 0.55,
        checkpointMaxAge = 4,
    }, { fixture = not canDrive, probeClearance = 0.8 })
    return vehicle
end

local function dispose(vehicle)
    completedMonitoring[vehicle.rig.Name] = monitor:statusFor(vehicle.rig)
    monitor:unregister(vehicle.rig)
    vehicle.connection:Disconnect()
    vehicle.rig:Destroy()
end

local function observe(vehicle, seconds, phase)
    local deadline = os.clock() + 24
    local elapsed = 0
    local first = vehicle.body.Position
    local peak = 0
    local rise = 0
    local air = 0
    local samples = 0
    repeat
        local dt = RunService.PostSimulation:Wait()
        elapsed += dt
        local position = vehicle.body.Position
        local v = vehicle.body.AssemblyLinearVelocity
        peak = math.max(peak, Vector3.new(v.X, 0, v.Z).Magnitude)
        rise = math.max(rise, position.Y - first.Y)
        if not workspace:Raycast(position, Vector3.new(0, -vehicle.body.Size.Y / 2 - 0.8, 0), vehicle.rays) then
            air += dt
        end
        samples += 1
    until elapsed >= seconds or os.clock() >= deadline
    local delta = vehicle.body.Position - first
    return {
        cenario = phase,
        amostras = samples,
        segundosSimulados = math.round(elapsed * 100) / 100,
        duracaoCompleta = elapsed >= seconds,
        percursoStuds = math.round(Vector3.new(delta.X, 0, delta.Z).Magnitude * 10) / 10,
        picoStudsPorSegundo = math.round(peak * 10) / 10,
        subidaStuds = math.round(rise * 10) / 10,
        segundosNoAr = math.round(air * 100) / 100,
    }
end

local function baseline(key, z)
    local vehicle = makeVehicle(key, "Ensaio " .. key, Vector3.new(-83, 1.3, z), false)
    task.wait(0.25)
    vehicle.command = 1
    local sample = observe(vehicle, 2.3, "Plano - " .. key)
    sample.verificado = sample.duracaoCompleta and sample.percursoStuds > 20 and sample.picoStudsPorSegundo > 18
    dispose(vehicle)
    return sample
end

local function ramp()
    local vehicle = makeVehicle("Spark", "Ensaio em rampa", Vector3.new(-60, 1.15, 49), false)
    task.wait(0.25)
    vehicle.command = 1
    local sample = observe(vehicle, 3.4, "Rampa - Spark")
    sample.verificado = sample.duracaoCompleta and sample.subidaStuds > 2 and sample.segundosNoAr > 0.05
    dispose(vehicle)
    return sample
end

local function collision()
    local striker = makeVehicle("Van", "Origem da colisao", Vector3.new(-46, 1.3, 17), false)
    local target = makeVehicle("Spark", "Alvo estacionado", Vector3.new(-14, 1.3, 17), false)
    task.wait(0.25)
    striker.command = 1
    local sample = observe(target, 2.5, "Colisao - Spark sem motorista e sem acelerador")
    sample.verificado = sample.duracaoCompleta and sample.picoStudsPorSegundo > 3 and target.seat.Occupant == nil
    dispose(striker)
    dispose(target)
    return sample
end

local function stairs()
    local vehicle = makeVehicle("Van", "Ensaio em degraus", Vector3.new(-25, 1.3, 31), false)
    local contactWithStep = false
    local contact = vehicle.body.Touched:Connect(function(other)
        if other.Parent == course and string.sub(other.Name, 1, 7) == "Degrau " then
            contactWithStep = true
        end
    end)
    task.wait(0.25)
    vehicle.command = 1
    local sample = observe(vehicle, 2.5, "Escada - Van")
    sample.contatoDegrau = contactWithStep
    sample.verificado = sample.duracaoCompleta and contactWithStep
    contact:Disconnect()
    dispose(vehicle)
    return sample
end



local function recovery()
    local vehicle = makeVehicle("Van", "Ensaio de recuperacao", Vector3.new(-35, 3.5, 47), false)
    vehicle.rig:PivotTo(CFrame.new(-35, 3.5, 47) * CFrame.Angles(0, 0, math.rad(90)))
    monitor:rebase(vehicle.rig)
    local tilted = observe(vehicle, 0.7, "Capotagem controlada - Van")
    local pivot = CFrame.lookAt(Vector3.new(-35, 1.2, 47), Vector3.new(-34, 1.2, 47))
    vehicle.rig:PivotTo(pivot)
    vehicle.body.AssemblyLinearVelocity = Vector3.zero
    vehicle.body.AssemblyAngularVelocity = Vector3.zero
    monitor:rebase(vehicle.rig)
    local restored = observe(vehicle, 0.9, "Recuperacao autorizada - Van")
    tilted.verificado = tilted.duracaoCompleta
    restored.verificado = restored.duracaoCompleta and vehicle.body.CFrame.UpVector:Dot(Vector3.yAxis) > 0.9
    dispose(vehicle)
    return tilted, restored
end

task.spawn(function()
    task.wait(0.4)
    local inputs = {baseline("Van", -51), baseline("Spark", -35), ramp(), collision(), stairs()}
    local tipped, restored = recovery()
    table.insert(inputs, tipped)
    table.insert(inputs, restored)
    status.Value = HttpService:JSONEncode(inputs)
    print("[PILOTO VEICULOS] " .. status.Value)
    makeVehicle("Van", "Van de teste", Vector3.new(-12, 1.3, -13), true)
    makeVehicle("Spark", "Spark de teste", Vector3.new(-12, 1.3, 5), true)
end)
