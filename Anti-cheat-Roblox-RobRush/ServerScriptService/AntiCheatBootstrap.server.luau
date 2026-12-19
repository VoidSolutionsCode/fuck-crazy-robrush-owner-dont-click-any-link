local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")


if not RunService:IsStudio() then
    return
end

local runtime = require(ServerStorage.AntiCheat.PilotRuntime)
local motion = runtime.characterObserver
local combat = runtime.combatService


local snapshot = Instance.new("BindableFunction")
snapshot.Name = "StudioEvidenceSnapshot"
snapshot.OnInvoke = function()
    return runtime.evidence:list()
end
snapshot.Parent = ServerStorage.AntiCheat

local motionSnapshot = Instance.new("BindableFunction")
motionSnapshot.Name = "StudioCharacterSnapshot"
motionSnapshot.OnInvoke = function(player)
    return { health = motion:healthSnapshot(), player = motion:statusFor(player) }
end
motionSnapshot.Parent = ServerStorage.AntiCheat

local folder = Instance.new("Folder")
folder.Name = "AntiCheatTraining"
folder.Parent = Workspace

local protected = runtime.protect(folder, { enforce = true })
protected:start()

local targets = {}
local stations = {}

local function makeTarget(name, location, faction, color, shielded)
    local model = Instance.new("Model")
    model.Name = name
    local root = Instance.new("Part")
    root.Name = "HumanoidRootPart"
    root.Size = Vector3.new(2, 2, 1)
    root.Position = location
    root.Anchored = true
    root.Transparency = 1
    root.CanCollide = false
    root.CanQuery = false
    root.Parent = model
    model.PrimaryPart = root

    local torso = Instance.new("Part")
    torso.Name = "Torso"
    torso.Size = Vector3.new(2, 4, 4)
    torso.Position = location
    torso.Color = color
    torso.Anchored = true
    torso.Parent = model

    local head = Instance.new("Part")
    head.Name = "Head"
    head.Size = Vector3.new(1.5, 1.5, 1.5)
    head.Position = location + Vector3.new(0, 2.75, 0)
    head.Color = color
    head.Anchored = true
    head.Parent = model

    local humanoid = Instance.new("Humanoid")
    humanoid.RequiresNeck = false
    humanoid.BreakJointsOnDeath = false
    humanoid.EvaluateStateMachine = false
    humanoid.MaxHealth = 100
    humanoid.Health = 100
    humanoid.Parent = model
    if shielded then
        local field = Instance.new("ForceField")
        field.Parent = model
    end
    protected:register(model)
    model.Parent = folder
    combat:registerTarget(model, faction)
    targets[name] = { model = model, torso = torso, humanoid = humanoid }
    return targets[name]
end

local function makeStation(name, location, label, target)
    local station = Instance.new("Part")
    station.Name = name
    station.Size = Vector3.new(3.5, 1, 3.5)
    station.Position = location
    station.Anchored = true
    station.Color = Color3.fromRGB(63, 126, 202)
    protected:register(station)
    station.Parent = folder
    local prompt = Instance.new("ProximityPrompt")
    prompt.ActionText = "Disparar"
    prompt.ObjectText = label
    prompt.MaxActivationDistance = 8
    prompt.Parent = station
    stations[station] = { prompt = prompt, target = target }
end

local enemy = makeTarget("Alvo inimigo", Vector3.new(-48, 3, 8), "training_enemy", Color3.fromRGB(208, 94, 88), false)
local friendly = makeTarget("Alvo aliado", Vector3.new(-54, 3, -3), "training_ally", Color3.fromRGB(90, 190, 140), false)
local obscured = makeTarget("Alvo atrás da parede", Vector3.new(-54, 3, -21), "training_enemy", Color3.fromRGB(208, 94, 88), false)
local shielded = makeTarget("Alvo protegido", Vector3.new(-54, 3, 38), "training_enemy", Color3.fromRGB(122, 155, 221), true)

local wall = Instance.new("Part")
wall.Name = "Parede de treino"
wall.Size = Vector3.new(1.5, 8, 10)
wall.Position = Vector3.new(-44, 4, -21)
wall.Anchored = true
wall.Color = Color3.fromRGB(114, 120, 132)
protected:register(wall)
wall.Parent = folder
motion:registerBarrier(wall)

makeStation("EstacaoDeTreino", Vector3.new(-30, 0.5, 8), "Alvo inimigo", enemy)
makeStation("EstacaoAliado", Vector3.new(-34, 0.5, -3), "Alvo aliado", friendly)
makeStation("EstacaoObstrucao", Vector3.new(-34, 0.5, -21), "Alvo atrás da parede", obscured)
makeStation("EstacaoEscudo", Vector3.new(-34, 0.5, 38), "Alvo protegido", shielded)

local shotSnapshot = Instance.new("BindableFunction")
shotSnapshot.Name = "StudioCombatSnapshot"
shotSnapshot.OnInvoke = function(player)
    local health = {}
    for name, target in pairs(targets) do health[name] = target.humanoid.Health end
    return { health = combat:healthSnapshot(), magazine = combat:statusFor(player), targets = health }
end
shotSnapshot.Parent = ServerStorage.AntiCheat

local sessions = runtime.characters
local connections = {}
local trainingTools = {}

local function startCharacter(player, character)
    local token, changed = sessions:bind(player, character)
    if not changed then
        return
    end
    runtime.combat:beginSession(player.UserId, token)
    combat:forget(player)
    local previous = trainingTools[player]
    trainingTools[player] = nil
    if previous then previous:Destroy() end

    task.spawn(function()
        local humanoid = character:WaitForChild("Humanoid", 8)
        local root = character:WaitForChild("HumanoidRootPart", 8)
        local backpack = player:WaitForChild("Backpack", 8)
        local current, currentCharacter = sessions:get(player)
        if current ~= token or currentCharacter ~= character or not humanoid or not root or not backpack then return end

        local tool = Instance.new("Tool")
        tool.Name = "Emissor de treino"
        tool.CanBeDropped = false
        local handle = Instance.new("Part")
        handle.Name = "Handle"
        handle.Size = Vector3.new(0.35, 0.35, 1.5)
        handle.Color = Color3.fromRGB(63, 126, 202)
        handle.Massless = true
        handle.CanCollide = false
        handle.CanQuery = false
        handle.CanTouch = false
        handle.Parent = tool
        local muzzle = Instance.new("Attachment")
        muzzle.Name = "Muzzle"
        muzzle.Position = Vector3.new(0, 0, -0.7)
        muzzle.Parent = handle

        trainingTools[player] = tool
        local initialized = false
        local function equipped()
            if trainingTools[player] ~= tool or sessions:get(player) ~= token then return end
            if combat:bindEquipment(player, "Training", tool, muzzle) and not initialized then
                initialized = combat:replenish(player, 12)
            end
        end
        tool.Equipped:Connect(equipped)
        tool.Unequipped:Connect(function()
            if trainingTools[player] == tool then combat:unbind(player) end
        end)
        tool.Parent = backpack
        humanoid:EquipTool(tool)
        equipped()
    end)
end

local function addPlayer(player)
    if connections[player] then
        return
    end
    connections[player] = player.CharacterAdded:Connect(function(character)
        startCharacter(player, character)
    end)
    if player.Character then
        startCharacter(player, player.Character)
    end
end

Players.PlayerAdded:Connect(addPlayer)
Players.PlayerRemoving:Connect(function(player)
    local connection = connections[player]
    if connection then connection:Disconnect() end
    connections[player] = nil
    combat:forget(player)
    local tool = trainingTools[player]
    trainingTools[player] = nil
    if tool then tool:Destroy() end
    sessions:forget(player)
    runtime.combat:forget(player.UserId)
end)

for _, player in ipairs(Players:GetPlayers()) do
    addPlayer(player)
end
motion:start()


local function createTransitPad(name, location, destination)
    local pad = Instance.new("Part")
    pad.Name = name
    pad.Size = Vector3.new(5, 1, 5)
    pad.Position = location
    pad.Anchored = true
    pad.Color = Color3.fromRGB(159, 110, 220)
    protected:register(pad)
    pad.Parent = folder
    local transit = Instance.new("ProximityPrompt")
    transit.ActionText = "Viajar"
    transit.ObjectText = "Portal de treino"
    transit.MaxActivationDistance = 8
    transit.Parent = pad
    transit.Triggered:Connect(function(player)
        local session, character = sessions:get(player)
        local humanoid = character and character:FindFirstChildOfClass("Humanoid")
        local root = humanoid and humanoid.RootPart
        if not session or not root or humanoid.Health <= 0 or humanoid.SeatPart
            or not ((root.Position - pad.Position).Magnitude <= transit.MaxActivationDistance) then
            return
        end
        local ray = RaycastParams.new()
        ray.FilterType = Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances = { character }
        ray.RespectCanCollide = true
        ray.CollisionGroup = root.CollisionGroup
        local obstruction = Workspace:Raycast(root.Position, pad.Position - root.Position, ray)
        if obstruction and obstruction.Instance ~= pad then return end
        local overlap = OverlapParams.new()
        overlap.FilterType = Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances = { character }
        overlap.RespectCanCollide = true
        if #Workspace:GetPartBoundsInBox(CFrame.new(destination), Vector3.new(4, 5, 4), overlap) > 0 then
            return
        end
        character:PivotTo(character:GetPivot() + (destination - root.Position))
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
        motion:rebase(player, character)
        pad:SetAttribute("TrainingTrips", (pad:GetAttribute("TrainingTrips") or 0) + 1)
    end)
end
createTransitPad("Portal de treino A", Vector3.new(-17, 0.5, -12), Vector3.new(36, 4, -12))
createTransitPad("Portal de treino B", Vector3.new(40, 0.5, -12), Vector3.new(-21, 4, -12))



local gate = runtime.createActionGate({
    Training = {
        Fire = {
            limit = { capacity = 8, refillPerSecond = 6 },
            handle = function(player, station)
                local registered = stations[station]
                local session, character = sessions:get(player)
                local humanoid = character and character:FindFirstChildOfClass("Humanoid")
                local root = humanoid and humanoid.RootPart
                if not registered or not session or not root or humanoid.Health <= 0 or humanoid.SeatPart
                    or not ((root.Position - station.Position).Magnitude <= registered.prompt.MaxActivationDistance) then
                    return false, "invalid_interaction"
                end
                local ray = RaycastParams.new()
                ray.FilterType = Enum.RaycastFilterType.Exclude
                ray.FilterDescendantsInstances = { character }
                ray.RespectCanCollide = true
                local obstruction = Workspace:Raycast(root.Position, station.Position - root.Position, ray)
                if obstruction and obstruction.Instance ~= station then return false, "item_obstructed" end
                local origin = combat:originFor(player)
                if not origin then return false, "weapon_binding_invalid" end
                local direction = registered.target.torso.Position - origin
                if direction.Magnitude < 0.01 then return false, "invalid_direction" end

                local accepted, reason, remaining, damage = combat:fire(player, direction.Unit)
                if accepted then
                    station:SetAttribute("TrainingShots", (station:GetAttribute("TrainingShots") or 0) + 1)
                    station:SetAttribute("TrainingRemaining", remaining)
                    if damage then
                        station:SetAttribute("TrainingDamage", (station:GetAttribute("TrainingDamage") or 0) + damage)
                    end
                end
                return accepted, reason
            end,
        },
    },
}, { capacity = 12, refillPerSecond = 8 })
for station, registered in pairs(stations) do
    registered.prompt.Triggered:Connect(function(player)
        gate:dispatch(player, "Training", "Fire", station)
    end)
end
Players.PlayerRemoving:Connect(function(player) gate:forget(player) end)