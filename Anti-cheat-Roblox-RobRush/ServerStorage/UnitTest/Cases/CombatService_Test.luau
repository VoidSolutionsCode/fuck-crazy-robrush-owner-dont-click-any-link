local Root = game:GetService("ServerStorage").AntiCheat
local CombatGuard = require(Root.CombatGuard)
local CombatService = require(Root.CombatService)
local CharacterSessions = require(Root.CharacterSessions)
local Evidence = require(Root.Evidence)

local definitions = {
    Training = { interval = 0.5, magazineSize = 3, range = 30, damage = 10, maxOriginDistance = 5 },
}

local function makePart(parent, name, position, size)
    local part = Instance.new("Part")
    part.Name = name
    part.Position = position
    part.Size = size
    part.Anchored = true
    part.Parent = parent
    return part
end

local function rig(parent, name, position)
    local model = Instance.new("Model")
    model.Name = name
    local root = makePart(model, "HumanoidRootPart", position, Vector3.new(2, 2, 1))
    root.CanCollide = false
    root.CanQuery = false
    model.PrimaryPart = root
    local torso = makePart(model, "Torso", position, Vector3.new(2, 4, 3))
    makePart(model, "Head", position + Vector3.new(0, 2.75, 0), Vector3.new(1, 1, 1))
    local humanoid = Instance.new("Humanoid")
    humanoid.RequiresNeck = false
    humanoid.BreakJointsOnDeath = false
    humanoid.EvaluateStateMachine = false
    humanoid.MaxHealth = 100
    humanoid.Health = 100
    humanoid.Parent = model
    model.Parent = parent
    return model, humanoid, torso
end

local function scenario(test)
    local folder = Instance.new("Folder")
    folder.Name = "CombatServiceTest"
    folder.Parent = workspace
    local position = Vector3.new(400, 160, 400)
    local actor = rig(folder, "Actor", position)
    local target, targetHumanoid, torso = rig(folder, "Target", position + Vector3.new(15, 0, 0))
    local player = { UserId = 123, Character = actor }
    local serial = 0
    local sessions = CharacterSessions.new(function() serial += 1 return tostring(serial) end)
    local session = sessions:bind(player, actor)
    local now = 10
    local evidence = Evidence.new(32)
    local guard = CombatGuard.new(definitions, evidence, function() return now end)
    guard:beginSession(player.UserId, session)
    local service = CombatService.new(sessions, guard, evidence, definitions, function(_, subject)
        return subject.kind == "npc" and subject.faction == "enemy"
    end)
    local tool = Instance.new("Tool")
    tool.Parent = actor
    local handle = makePart(tool, "Handle", position + Vector3.new(1, 0, 0), Vector3.new(0.5, 0.5, 0.5))
    handle.CanCollide = false
    handle.CanQuery = false
    local muzzle = Instance.new("Attachment")
    muzzle.Parent = handle
    service:registerTarget(target, "enemy")
    local fixture = {
        service = service, guard = guard, sessions = sessions, session = session,
        player = player, actor = actor, target = target, humanoid = targetHumanoid,
        torso = torso, tool = tool, handle = handle, muzzle = muzzle,
        position = position, folder = folder, evidence = evidence,
        advance = function(time) now += time or 1 end,
    }
    local ok, failure = pcall(function()
        assert(service:bindEquipment(player, "Training", tool, muzzle), "fixture equip failed")
        assert(service:replenish(player, 3), "fixture ammo failed")
        test(fixture)
    end)
    service:forget(player)
    folder:Destroy()
    assert(ok, failure)
end

return function(t)
    t.test("an eligible shot changes health by server damage and consumes one round", function()
        scenario(function(f)
            local accepted, reason, ammo, damage = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "damage_applied")
            t.expect.equal(ammo, 2)
            t.expect.equal(damage, 10)
            t.expect.equal(f.humanoid.Health, 90)
        end)
    end)

    t.test("a second trigger inside cadence does not change health or ammo", function()
        scenario(function(f)
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "fire_cadence")
            t.expect.equal(f.humanoid.Health, 90)
            t.expect.equal(f.service:statusFor(f.player).ammo, 2)
            f.advance()
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            t.expect.equal(f.humanoid.Health, 80)
        end)
    end)

    t.test("a normal miss still spends a valid round", function()
        scenario(function(f)
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.zAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "miss")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("an empty magazine prevents a damaging effect", function()
        scenario(function(f)
            t.expect.truthy(f.service:replenish(f.player, 0))
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "empty_magazine")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("a world obstruction receives the shot before the target", function()
        scenario(function(f)
            makePart(f.folder, "Wall", f.position + Vector3.new(8, 0, 0), Vector3.new(1, 8, 8))
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "world_hit")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("the muzzle cannot deliver effects through an obstruction from the actor", function()
        scenario(function(f)
            makePart(f.folder, "MuzzleWall", f.position + Vector3.new(0.5, 0, 0), Vector3.new(0.2, 5, 5))
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "muzzle_obstructed")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("a target outside the server weapon range receives no damage", function()
        scenario(function(f)
            f.target:PivotTo(CFrame.new(f.position + Vector3.new(50, 0, 0)))
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "miss")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("the faction policy protects an ally without refunding a valid trigger", function()
        scenario(function(f)
            f.service:registerTarget(f.target, "ally")
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "target_protected")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("normal ForceField protection is preserved by the damage API", function()
        scenario(function(f)
            local shield = Instance.new("ForceField")
            shield.Parent = f.target
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "target_protected")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("only server-registered NPCs receive effects", function()
        scenario(function(f)
            f.service:unregisterTarget(f.target)
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "world_hit")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("invalid aiming data has no effect on the magazine or health", function()
        scenario(function(f)
            for _, direction in { Vector3.zero, Vector3.new(0/0,0,0), Vector3.new(100,0,0), "invalid" } do
                local accepted, reason = f.service:fire(f.player, direction)
                t.expect.falsy(accepted)
                t.expect.equal(reason, "invalid_direction")
            end
            t.expect.equal(f.service:statusFor(f.player).ammo, 3)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("an implausible emitter displacement is refused before ammunition changes", function()
        scenario(function(f)
            f.handle.Position = f.position + Vector3.new(20, 0, 0)
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "origin_unverified")
            t.expect.equal(f.guard:status(f.player.UserId, f.session).ammo, 3)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("an unequipped tool cannot fire and re-equipping preserves ammo", function()
        scenario(function(f)
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            f.tool.Parent = f.folder
            f.service:unbind(f.player)
            f.advance()
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "weapon_binding_invalid")
            f.tool.Parent = f.actor
            t.expect.truthy(f.service:bindEquipment(f.player, "Training", f.tool, f.muzzle))
            t.expect.equal(f.service:statusFor(f.player).ammo, 2)
            t.expect.equal(f.humanoid.Health, 90)
        end)
    end)

    t.test("a character replacement invalidates the previous equipment binding", function()
        scenario(function(f)
            local replacement = rig(f.folder, "Replacement", f.position + Vector3.zAxis * 15)
            f.player.Character = replacement
            local token = f.sessions:bind(f.player, replacement)
            f.guard:beginSession(f.player.UserId, token)
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "weapon_binding_invalid")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("a raycast fault preserves the consumed trigger and does not apply damage", function()
        scenario(function(f)
            local original = f.service.raycast
            f.service.raycast = function() error("fixture ray failure") end
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "effect_unavailable")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
            f.service.raycast = original
            f.advance()
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            t.expect.equal(f.humanoid.Health, 90)
        end)
    end)

    t.test("a permission failure cannot grant damage", function()
        scenario(function(f)
            f.service.canDamage = function() error("fixture permission failure") end
            local accepted, reason, remaining = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "effect_unavailable")
            t.expect.equal(remaining, 2)
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("a yielding permission callback grants no effect", function()
        scenario(function(f)
            f.service.canDamage = function() coroutine.yield() return true end
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "effect_unavailable")
            t.expect.equal(f.humanoid.Health, 100)
            f.service.canDamage = function() return true end
            f.advance()
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            t.expect.equal(f.humanoid.Health, 90)
        end)
    end)

    t.test("a disappearing target registration invalidates the pending damage", function()
        scenario(function(f)
            f.service.canDamage = function()
                f.service:unregisterTarget(f.target)
                return true
            end
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "state_changed")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("a new world obstruction prevents the pending effect", function()
        scenario(function(f)
            f.service.canDamage = function()
                makePart(f.folder, "NewWall", f.position + Vector3.new(8, 0, 0), Vector3.new(1, 8, 8))
                return true
            end
            local accepted, reason = f.service:fire(f.player, Vector3.xAxis)
            t.expect.truthy(accepted)
            t.expect.equal(reason, "state_changed")
            t.expect.equal(f.humanoid.Health, 100)
        end)
    end)

    t.test("audit failure cannot turn a refused input into a damage effect", function()
        scenario(function(f)
            f.service.evidence = { record = function() error("fixture audit failure") end }
            t.expect.falsy(f.service:fire(f.player, Vector3.zero))
            t.expect.equal(f.service:healthSnapshot().auditFailures, 1)
            t.expect.equal(f.humanoid.Health, 100)
            t.expect.truthy(f.service:fire(f.player, Vector3.xAxis))
            t.expect.equal(f.humanoid.Health, 90)
        end)
    end)
end
