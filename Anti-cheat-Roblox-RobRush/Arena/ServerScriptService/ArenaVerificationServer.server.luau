local Players = game:GetService("Players")
local Teams = game:GetService("Teams")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StudioTestService = game:GetService("StudioTestService")
local ServerStorage = game:GetService("ServerStorage")
if not RunService:IsStudio() then return end

local init = require(ServerStorage.AntiCheat.Init)
local runtime = init.new({
    characterMotion = {
        sampleInterval = .2,
        probeDistance = 6,
        profile = {
            windowSeconds = 1.5, speed = 24, distanceTolerance = 8, maxSampleGap = 1.25,
            requiredWindows = 2, airSeconds = 4, upDot = .35, orientationSeconds = 1.5,
            flightObservationSeconds = 2.5, flightVerticalTolerance = 4,
        },
        integrity = {
            maxSampleGap = .85, inversionSeconds = 1.5, invertedUpDot = -.7,
            seatRecoverySeconds = .8, maxJumpRise = 16, jumpObservationSeconds = .5,
            insideSeconds = .6, maxReliablePingMs = 250,
        },
    },
    weapons = {
        Arena = {interval = 0.5, magazineSize = 6, range = 50, damage = 25, maxOriginDistance = 4},
    },
    combatEffects = { canDamage = function(_, target) return target.kind == "player" end },
})

local result = Instance.new("Folder")
result.Name = "ArenaVerification"
local argsOk, args = pcall(StudioTestService.GetTestArgs, StudioTestService)
local automatic = argsOk and args == "ArenaVerificationAutomated"
local unitSummary
if automatic then
    unitSummary = require(ServerStorage.UnitTest.RunUnitTest)(nil, 5)
end

result:SetAttribute("Stage", "Waiting")
result.Parent = ReplicatedStorage

local arena = Instance.new("Folder")
arena.Name = "ArenaLocal"
arena.Parent = workspace

local function part(name, size, position, color)
    local instance = Instance.new("Part")
    instance.Name, instance.Size, instance.Position, instance.Color = name, size, position, color
    instance.Anchored = true
    instance.Parent = arena
    return instance
end

local floor = part("Quadra", Vector3.new(70, 2, 50), Vector3.new(0, -1, 0), Color3.fromRGB(40, 63, 72))
floor.Material = Enum.Material.Concrete
local motion = runtime.characterObserver
motion:registerBarrier(floor)
motion:start()
local pickup = part("Item de disputa",Vector3.new(1.5,1.5,1.5),Vector3.new(0,2,10),Color3.fromRGB(93,222,174))
local spawn = Instance.new("SpawnLocation")
spawn.Name = "Entrada"
spawn.Size = Vector3.new(7, 1, 6)
spawn.Position = Vector3.new(0, 0.5, -15)
spawn.Anchored, spawn.Neutral, spawn.Duration = true, true, 0
spawn.Parent = arena

local function side(name, color)
    local team = Instance.new("Team")
    team.AutoAssignable, team.Name, team.TeamColor = false, name, BrickColor.new(color)
    team.Parent = Teams
    return team
end

local amber = side("Âmbar", "Bright orange")
local blue = side("Azul", "Bright blue")

local function getCharacter(player)
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    return character, humanoid and humanoid.RootPart, humanoid
end

local function awaitTwoPlayers()
    local deadline = os.clock()+60
    repeat
        local active = Players:GetPlayers()
        table.sort(active, function(a,b) return a.Name < b.Name end)
        if #active == 2 then
            local _, one = getCharacter(active[1])
            local _, two = getCharacter(active[2])
            if one and two then return active[1], active[2] end
        end
        task.wait(0.25)
    until os.clock() > deadline
    local players = Players:GetPlayers()
    local ready = 0
    for _, player in ipairs(players) do
        local _, root = getCharacter(player)
        if root then ready += 1 end
    end
    error(string.format("Servidor e Clientes: %d jogadores conectados e %d personagens prontos; esperado 2.", #players, ready))
end

local function prepare(player, team, position)
    local character, root, humanoid = getCharacter(player)
    player.Team, player.Neutral = team, false
    root.Anchored = true
    character:PivotTo(CFrame.new(position))
    for _, descendant in character:GetChildren() do
        if descendant:IsA("ForceField") or (descendant:IsA("Script") and descendant.Name == "Health") then
            descendant:Destroy()
        end
    end
    humanoid.MaxHealth, humanoid.Health = 100, 100
    local session = runtime.characters:bind(player, character)
    runtime.combat:beginSession(player.UserId, session)
    local tool = Instance.new("Tool")
    tool.Name, tool.RequiresHandle, tool.CanBeDropped = "Emissor da arena", false, false
    local emitter = Instance.new("Part")
    emitter.Name, emitter.Size, emitter.CFrame = "Emitter", Vector3.new(0.3,0.3,0.3), root.CFrame + Vector3.new(1,0,0)
    emitter.CanCollide, emitter.CanTouch, emitter.CanQuery, emitter.Massless = false,false,false,true
    emitter.Parent = tool
    local weld = Instance.new("WeldConstraint")
    weld.Part0, weld.Part1, weld.Parent = root, emitter, emitter
    local muzzle = Instance.new("Attachment")
    muzzle.Parent = emitter
    tool.Parent = character
    assert(runtime.combatService:bindEquipment(player,"Arena",tool,muzzle), "Equipamento não vinculado.")
    assert(runtime.combatService:replenish(player,6), "Carregador não inicializado.")
    return character, root, humanoid
end

local function run()
    local attacker, target = awaitTwoPlayers()
    local ca, ra = prepare(attacker, amber, Vector3.new(-8,3,0))
    local cb, rb, hb = prepare(target, amber, Vector3.new(8,3,0))
    result:SetAttribute("Target", target.Name)
    result:SetAttribute("Stage", "Combat")
    task.wait(2.0)

    local combat = runtime.combatService
    local function fire()
        local origin = combat:originFor(attacker)
        assert(origin)
        return combat:fire(attacker, (rb.Position-origin).Unit)
    end
    local allied, allyReason = fire()
    result:SetAttribute("AllyPassed", allied and allyReason == "target_protected" and hb.Health == 100)
    target.Team = blue
    local wall = part("Parede da arena",Vector3.new(2,9,10),Vector3.new(0,4.5,0),Color3.fromRGB(100,112,126))
    motion:registerBarrier(wall)
    task.wait(0.65)
    local blocked, blockReason = fire()
    result:SetAttribute("WallPassed", blocked and blockReason == "world_hit" and hb.Health == 100)
    motion:unregisterBarrier(wall)
    wall:Destroy()
    task.wait(0.65)
    local hit, hitReason, remaining, damage = fire()
    result:SetAttribute("EnemyPassed", hit and hitReason == "damage_applied" and damage == 25 and hb.Health == 75)
    local allowed, cadence = fire()
    result:SetAttribute("CadencePassed", not allowed and cadence == "fire_cadence" and combat:statusFor(attacker).ammo == remaining)
    result:SetAttribute("Ammo", remaining)
    result:SetAttribute("Health", hb.Health)
    result:SetAttribute("Stage", "Damage")
    task.wait(2.5)

    ca:PivotTo(CFrame.new(-4,3,10))
    cb:PivotTo(CFrame.new(4,3,10))
    assert(motion:rebase(attacker,ca))
    assert(motion:rebase(target,cb))
    ra.Anchored, rb.Anchored = false, false
    assert(pickup.Parent == arena)
    local service = runtime.pickups.new(getCharacter, 9)
    service:register("shared", pickup)
    local gate = runtime.createActionGate({
        Arena = { PickUp = { limit = {capacity=2,refillPerSecond=1}, handle=function(player)
            return service:claim(player, "shared")
        end } },
    }, {capacity=4,refillPerSecond=1})
    result:SetAttribute("Stage", "Pickup")

    task.wait(5)
    local ping = {[attacker.Name]={},[target.Name]={}}
    for _ = 1, 5 do
        for _, player in ipairs({attacker,target}) do
            table.insert(ping[player.Name], math.round(player:GetNetworkPing() * 10000) / 10)
        end
        task.wait(0.8)
    end
    task.wait(2.5)

    local finished, wins = 0, 0
    for _, contestant in ipairs({attacker,target}) do
        task.defer(function()
            local accepted = gate:dispatch(contestant,"Arena","PickUp",nil)
            if accepted then wins += 1 end
            finished += 1
        end)
    end
    local deadline = os.clock() + 4
    repeat task.wait() until finished == 2 or os.clock() >= deadline
    local awards = service:count(attacker)+service:count(target)
    result:SetAttribute("Claims", finished)
    result:SetAttribute("Awards", awards)
    result:SetAttribute("PickupPassed", wins == 1 and awards == 1 and pickup.Parent == nil)
    local connected = #Players:GetPlayers()
    local observerHealth = motion:healthSnapshot()
    local attackerMotion, targetMotion = motion:statusFor(attacker), motion:statusFor(target)
    local motionPassed = attackerMotion and targetMotion and attackerMotion.count > 0 and targetMotion.count > 0
        and (observerHealth.modeSamples.ground or 0) > 0 and observerHealth.findings == 0
        and observerHealth.captureErrors == 0 and observerHealth.geometryErrors == 0
    result:SetAttribute("MotionPassed", motionPassed == true)
    result:SetAttribute("MotionSamples", observerHealth.sampled)
    result:SetAttribute("Stage", "Done")
    print(string.format("ARENA SERVIDOR | PvP=%s aliado=%s parede=%s cadência=%s tentativas=%d prêmios=%d vida=%d munição=%d",
        tostring(result:GetAttribute("EnemyPassed")), tostring(result:GetAttribute("AllyPassed")),
        tostring(result:GetAttribute("WallPassed")), tostring(result:GetAttribute("CadencePassed")),
        finished, awards, hb.Health, remaining))
    if automatic then

        task.wait(6)
        local checks = {}
        for _, key in ipairs({"EnemyPassed","AllyPassed","WallPassed","CadencePassed","PickupPassed","MotionPassed","MotionSamples","Ammo","Health","Claims","Awards"}) do
            checks[key] = result:GetAttribute(key)
        end
        StudioTestService:EndTest({checks=checks, players=connected, pingMs=ping, unitSummary=unitSummary})
    end
    return
end
local ok, problem = pcall(run)
if not ok then
    result:SetAttribute("Stage", "Error")
    warn("ARENA SERVIDOR | " .. tostring(problem))
    if automatic then StudioTestService:EndTest({error=tostring(problem)}) end
end
