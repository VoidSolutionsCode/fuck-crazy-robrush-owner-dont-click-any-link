local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local CombatService = {}
CombatService.__index = CombatService

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validVector(value)
    return typeof(value) == "Vector3" and finite(value.X) and finite(value.Y) and finite(value.Z)
end

local function validUnitDirection(value)
    if not validVector(value) then return false end
    local magnitude = value.Magnitude
    return finite(magnitude) and magnitude >= 0.99 and magnitude <= 1.01
end

local function liveHumanoid(character)
    if not character or not character:IsDescendantOf(Workspace) then return nil end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = humanoid and humanoid.RootPart
    if not humanoid or not (humanoid.Health > 0) or not root
        or not root:IsDescendantOf(character) then return nil end
    return humanoid, root
end

function CombatService.new(sessions, guard, evidence, definitions, canDamage, dependencies)
    assert(sessions and guard and evidence and type(definitions) == "table")
    assert(type(canDamage) == "function", "A server-owned combat permission policy is required")
    local weapons = {}
    for weaponId, definition in pairs(definitions) do
        assert(type(weaponId) == "string" and guard.weapons[weaponId])
        assert(finite(definition.range) and definition.range > 0 and definition.range <= 15000)
        assert(finite(definition.damage) and definition.damage > 0)
        assert(finite(definition.maxOriginDistance) and definition.maxOriginDistance > 0)
        assert(definition.collisionGroup == nil or type(definition.collisionGroup) == "string")
        weapons[weaponId] = {
            range = definition.range, damage = definition.damage, maxOriginDistance = definition.maxOriginDistance,
            collisionGroup = definition.collisionGroup, ignoreWater = definition.ignoreWater == true,
            friendlyFire = definition.friendlyFire == true,
        }
    end
    dependencies = dependencies or {}
    return setmetatable({
        sessions = sessions, guard = guard, evidence = evidence, weapons = weapons,
        canDamage = canDamage,
        raycast = dependencies.raycast or function(origin, delta, params)
            return Workspace:Raycast(origin, delta, params)
        end,
        equipment = setmetatable({}, { __mode = "k" }),
        npcs = setmetatable({}, { __mode = "k" }),
        busy = setmetatable({}, { __mode = "k" }),
        health = { requests = 0, accepted = 0, rejected = 0, damageEvents = 0, damageTotal = 0, failures = 0, auditFailures = 0, outcomes = {} },
    }, CombatService)
end



function CombatService:bindEquipment(player, weaponId, tool, muzzle)
    local session, character = self.sessions:get(player)
    if not session or not liveHumanoid(character) or not self.weapons[weaponId]
        or typeof(tool) ~= "Instance" or not tool:IsA("Tool") or tool.Parent ~= character
        or typeof(muzzle) ~= "Instance" or not muzzle:IsA("Attachment")
        or not muzzle:IsDescendantOf(tool) or not muzzle.Parent:IsA("BasePart") then
        return false
    end
    if not self.guard:equip(player.UserId, session, weaponId) then return false end
    self.equipment[player] = { session = session, character = character, weaponId = weaponId, tool = tool, muzzle = muzzle }
    return true
end

function CombatService:_binding(player)
    local session, character = self.sessions:get(player)
    local humanoid, root = liveHumanoid(character)
    if not session or not humanoid then return nil, nil, "character_session_invalid" end
    local binding = self.equipment[player]
    if not binding or binding.session ~= session or binding.character ~= character
        or binding.tool.Parent ~= character or not binding.muzzle:IsDescendantOf(binding.tool)
        or not binding.muzzle.Parent:IsA("BasePart") then
        return nil, nil, "weapon_binding_invalid"
    end
    return binding, root
end


function CombatService:replenish(player, ammo)
    local binding = self:_binding(player)
    if not binding then return false end
    return self.guard:replenish(player.UserId, binding.session, binding.weaponId, ammo)
end

function CombatService:unbind(player)
    local binding = self.equipment[player]
    if binding then self.guard:unequip(player.UserId, binding.session) end
    self.equipment[player] = nil
end

function CombatService:forget(player)
    self:unbind(player)
end

function CombatService:registerTarget(model, faction)
    assert(typeof(model) == "Instance" and model:IsA("Model") and model:IsDescendantOf(Workspace))
    assert(type(faction) == "string" and #faction > 0 and #faction <= 64)
    local humanoid = model:FindFirstChildOfClass("Humanoid")
    assert(humanoid and Players:GetPlayerFromCharacter(model) == nil, "Only server-defined NPC targets may be registered")
    self.npcs[model] = { humanoid = humanoid, faction = faction }
end

function CombatService:unregisterTarget(model)
    self.npcs[model] = nil
end

function CombatService:_target(instance)
    local node = instance
    while node and node ~= Workspace do
        if node:IsA("Model") then
            local registered = self.npcs[node]
            local humanoid = liveHumanoid(node)
            if registered then
                if humanoid ~= registered.humanoid then return nil end
                return { kind = "npc", character = node, humanoid = humanoid, faction = registered.faction, registration = registered }
            end
            local player = Players:GetPlayerFromCharacter(node)
            if player then
                local session, current = self.sessions:get(player)
                if not session or current ~= node or not humanoid then return nil end
                return { kind = "player", character = node, humanoid = humanoid, player = player, session = session }
            end
        end
        node = node.Parent
    end
    return nil
end

function CombatService:_origin(binding, root)
    local position = binding.muzzle.WorldPosition
    local rootPosition = root.Position
    if not validVector(position) or not validVector(rootPosition)
        or not ((position - rootPosition).Magnitude <= self.weapons[binding.weaponId].maxOriginDistance) then
        return nil
    end
    return position
end

function CombatService:originFor(player)
    local binding, root = self:_binding(player)
    if not binding then return nil end
    return self:_origin(binding, root)
end

function CombatService:_audit(player, reason)
    local ok = pcall(function()
        self.evidence:record("combat_effects", reason, player and player.UserId)
    end)
    if not ok then self.health.auditFailures += 1 end
end

function CombatService:_reject(player, reason, audit)
    self.health.rejected += 1
    if audit then self:_audit(player, reason) end
    return false, reason
end

local function rayParams(binding, root, definition)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { binding.character }
    params.RespectCanCollide = false
    params.CollisionGroup = definition.collisionGroup or root.CollisionGroup
    params.IgnoreWater = definition.ignoreWater
    return params
end

local function friendlyFireBlocked(player, target, definition)
    return target.kind == "player" and not definition.friendlyFire
        and player.Team ~= nil and player.Team == target.player.Team
        and not player.Neutral and not target.player.Neutral
end



local function evaluatePermission(policy, player, target)
    local subject = table.freeze({
        kind = target.kind, character = target.character, humanoid = target.humanoid,
        player = target.player, faction = target.faction,
    })
    local thread = coroutine.create(policy)
    local ok, allowed = coroutine.resume(thread, player, subject)
    if not ok then error("Combat permission policy failed") end
    if coroutine.status(thread) ~= "dead" then
        coroutine.close(thread)
        error("Combat permission policy yielded")
    end
    return allowed == true
end

function CombatService:_finish(reason, attempt, damage)
    self.health.outcomes[reason] = (self.health.outcomes[reason] or 0) + 1
    return true, reason, attempt.remaining, damage or 0
end



function CombatService:_fire(player, direction, attempt)
    if not validUnitDirection(direction) then return self:_reject(player, "invalid_direction", true) end
    local binding, root, reason = self:_binding(player)
    if not binding then return self:_reject(player, reason, true) end
    local origin = self:_origin(binding, root)
    if not origin then return self:_reject(player, "origin_unverified", true) end
    local definition = self.weapons[binding.weaponId]


    local accepted, guardReason, remaining = self.guard:authorizeShot(player.UserId, binding.session, binding.weaponId)
    if not accepted then return self:_reject(player, guardReason, false) end
    self.health.accepted += 1
    attempt.consumed, attempt.remaining = true, remaining

    local params = rayParams(binding, root, definition)
    local toMuzzle = origin - root.Position
    if toMuzzle.Magnitude > 0.01 and self.raycast(root.Position, toMuzzle, params) then
        return self:_finish("muzzle_obstructed", attempt)
    end
    local hit = self.raycast(origin, direction.Unit * definition.range, params)
    if not hit then return self:_finish("miss", attempt) end
    local target = self:_target(hit.Instance)
    if not target or target.character == binding.character then
        return self:_finish("world_hit", attempt)
    end

    if friendlyFireBlocked(player, target, definition)
        or not evaluatePermission(self.canDamage, player, target) then
        return self:_finish("target_protected", attempt)
    end



    local currentBinding, currentRoot = self:_binding(player)
    local currentTarget = self:_target(hit.Instance)
    if currentBinding ~= binding or not currentTarget or currentTarget.humanoid ~= target.humanoid
        or currentTarget.registration ~= target.registration or currentTarget.session ~= target.session
        or currentTarget.faction ~= target.faction or friendlyFireBlocked(player, currentTarget, definition) then
        return self:_finish("state_changed", attempt)
    end
    local currentOrigin = self:_origin(currentBinding, currentRoot)
    if not currentOrigin or (currentOrigin - origin).Magnitude > 0.1 then
        return self:_finish("state_changed", attempt)
    end
    local currentParams = rayParams(currentBinding, currentRoot, definition)
    local currentDelta = currentOrigin - currentRoot.Position
    if currentDelta.Magnitude > 0.01 and self.raycast(currentRoot.Position, currentDelta, currentParams) then
        return self:_finish("state_changed", attempt)
    end
    local confirmed = self.raycast(currentOrigin, direction.Unit * definition.range, currentParams)
    local confirmedTarget = confirmed and self:_target(confirmed.Instance)
    if not confirmedTarget or confirmedTarget.humanoid ~= target.humanoid
        or confirmedTarget.registration ~= target.registration or confirmedTarget.session ~= target.session then
        return self:_finish("state_changed", attempt)
    end
    local before = target.humanoid.Health
    target.humanoid:TakeDamage(definition.damage)
    local dealt = math.max(0, before - target.humanoid.Health)
    if dealt > 0 then
        self.health.damageEvents += 1
        self.health.damageTotal += dealt
        return self:_finish("damage_applied", attempt, dealt)
    end
    return self:_finish("target_protected", attempt)
end

function CombatService:fire(player, direction)
    self.health.requests += 1
    if player == nil then return self:_reject(nil, "actor_missing", false) end
    if self.busy[player] then return self:_reject(player, "actor_busy", false) end
    local attempt = {}
    self.busy[player] = attempt
    local ok, accepted, reason, remaining, damage = pcall(self._fire, self, player, direction, attempt)
    if self.busy[player] == attempt then self.busy[player] = nil end
    if not ok then
        self.health.failures += 1

        if attempt.consumed then
            self.health.outcomes.effect_unavailable = (self.health.outcomes.effect_unavailable or 0) + 1
            return true, "effect_unavailable", attempt.remaining, nil
        end
        return self:_reject(player, "combat_unavailable", false)
    end
    return accepted, reason, remaining, damage
end

function CombatService:statusFor(player)
    local binding = self:_binding(player)
    if not binding then return nil end
    return self.guard:status(player.UserId, binding.session)
end

function CombatService:healthSnapshot()
    local snapshot = table.clone(self.health)
    snapshot.outcomes = table.clone(self.health.outcomes)
    return snapshot
end

return CombatService
