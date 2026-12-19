local CombatGuard = {}
CombatGuard.__index = CombatGuard

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function whole(value)
    return finite(value) and value % 1 == 0
end

function CombatGuard.new(config, evidence, clock)
    local weapons = {}
    for id, definition in pairs(config) do
        assert(type(id) == "string" and #id > 0 and #id <= 64)
        assert(finite(definition.interval) and definition.interval > 0)
        assert(whole(definition.magazineSize) and definition.magazineSize > 0)
        weapons[id] = { interval = definition.interval, magazineSize = definition.magazineSize }
    end
    return setmetatable({
        weapons = weapons,
        evidence = evidence,
        clock = clock or os.clock,
        actors = {},
    }, CombatGuard)
end


function CombatGuard:beginSession(playerId, session)
    assert(whole(playerId))
    assert(type(session) == "string" and session ~= "")
    local state = self.actors[playerId]
    if not state or state.session ~= session then
        self.actors[playerId] = { session = session, weaponState = {} }
    end
end


function CombatGuard:equip(playerId, session, weaponId)
    local actor = self.actors[playerId]
    local definition = self.weapons[weaponId]
    if not actor or actor.session ~= session or not definition then
        return false
    end
    local weapon = actor.weaponState[weaponId]
    if not weapon then
        weapon = { ammo = 0, nextShot = -math.huge }
        actor.weaponState[weaponId] = weapon
    end
    actor.equipped = weaponId
    return true
end

function CombatGuard:replenish(playerId, session, weaponId, newAmmo)
    local actor = self.actors[playerId]
    local definition = self.weapons[weaponId]
    local weapon = actor and actor.weaponState[weaponId]
    if not actor or actor.session ~= session or not definition or not weapon
        or not whole(newAmmo) or newAmmo < 0 or newAmmo > definition.magazineSize then
        return false
    end
    weapon.ammo = newAmmo
    return true
end

function CombatGuard:unequip(playerId, session)
    local actor = self.actors[playerId]
    if actor and actor.session == session then
        actor.equipped = nil
    end
end




function CombatGuard:authorizeShot(playerId, session, weaponId)
    local actor = self.actors[playerId]
    local definition = self.weapons[weaponId]
    local weapon = actor and actor.weaponState[weaponId]
    local reason
    if not actor or actor.session ~= session then
        reason = "character_session_invalid"
    elseif not definition or not weapon or actor.equipped ~= weaponId then
        reason = "weapon_not_equipped"
    elseif weapon.ammo <= 0 then
        reason = "empty_magazine"
    else
        local now = self.clock()
        if not finite(now) then
            reason = "clock_invalid"
        elseif now < weapon.nextShot then
            reason = "fire_cadence"
        else
            weapon.nextShot = now + definition.interval
            weapon.ammo -= 1
            return true, "accepted", weapon.ammo
        end
    end

    if self.evidence then

        pcall(function()
            self.evidence:record("combat", reason, playerId)
        end)
    end
    return false, reason
end

function CombatGuard:status(playerId, session)
    local actor = self.actors[playerId]
    if not actor or actor.session ~= session or not actor.equipped then return nil end
    local weapon = actor.weaponState[actor.equipped]
    if not weapon then return nil end
    return { weaponId = actor.equipped, ammo = weapon.ammo }
end

function CombatGuard:forget(playerId)
    self.actors[playerId] = nil
end

return CombatGuard