local Evidence = require(script.Parent.Evidence)
local CombatGuard = require(script.Parent.CombatGuard)
local CombatService = require(script.Parent.CombatService)
local ProtectedArea = require(script.Parent.ProtectedArea)
local CharacterSessions = require(script.Parent.CharacterSessions)
local CharacterObserver = require(script.Parent.CharacterObserver)
local ActionGate = require(script.Parent.ActionGate)
local PickupService = require(script.Parent.PickupService)
local VehicleRollbackPolicy = require(script.Parent.VehicleRollbackPolicy)
local VehicleRollbackActuator = require(script.Parent.VehicleRollbackActuator)
local VehicleObserver = require(script.Parent.VehicleObserver)
local CaseStore = require(script.Parent.CaseStore)
local ModerationLedger = require(script.Parent.ModerationLedger)
local ModerationWorker = require(script.Parent.ModerationWorker)
local ModerationAdmin = require(script.Parent.ModerationAdmin)
local ModerationScheduler = require(script.Parent.ModerationScheduler)
local RobloxRestrictions = require(script.Parent.RobloxRestrictions)
local PardonBatch = require(script.Parent.PardonBatch)
local Init = {}
local rejectionReasons = {
    actor_missing = true,
    rate_limited = true,
    invalid_route = true,
    unknown_route = true,
    actor_busy = true,
    route_rate_limited = true,
    handler_failed = true,
    invalid_item_id = true,
    item_unavailable = true,
    character_unavailable = true,
    item_out_of_range = true,
    item_obstructed = true,
}

function Init.new(config)
    local evidence = Evidence.new(config.evidenceCapacity or 256, nil, config.evidenceCoalescing)
    local characters = CharacterSessions.new()
    local combat = CombatGuard.new(config.weapons or {}, evidence)
    local vehiclePolicy = config.vehiclePolicy or VehicleRollbackPolicy
    local vehicleActuator = config.vehicleActuator or VehicleRollbackActuator
    local caseStore = if config.caseDataStore then CaseStore.new(config.caseDataStore) else nil
    local scheduling = config.moderationScheduling
    local clock = scheduling and scheduling.clock
    local moderation = if caseStore then ModerationLedger.new(caseStore, clock) else nil
    assert(not config.robloxRestrictions or (moderation and not config.restrictionAdapter),
        "Roblox restrictions require the case store and exclusive adapter configuration")
    local adapter = if config.robloxRestrictions then RobloxRestrictions.new(config.robloxRestrictions) else config.restrictionAdapter
    local worker = if moderation and adapter then ModerationWorker.new(moderation, adapter, nil, clock) else nil
    assert(not scheduling or worker, "Moderation scheduling requires a case store and a restriction adapter")
    assert(not config.pardonJobDataStore or (worker and type(config.authorizeModerator) == "function"
        and type(adapter.pardon) == "function" and type(adapter.verifyPardon) == "function"
        and config.pardonJobDataStore ~= config.caseDataStore),
        "Bulk pardon requires a separate job store, staff authorization and a complete restriction adapter")
    return {
        evidence = evidence,
        characters = characters,
        characterObserver = if config.characterMotion then CharacterObserver.new(characters, evidence, config.characterMotion, config.captureCharacterMotion) else nil,
        combat = combat,
        combatService = if config.combatEffects then CombatService.new(characters, combat, evidence, config.weapons, config.combatEffects.canDamage) else nil,
        actions = ActionGate,
        createActionGate = function(routes, globalLimit, clock)
            return ActionGate.new(routes, globalLimit, clock, function(actor, reason)
                local playerId = if typeof(actor) == "Instance" and actor:IsA("Player") then actor.UserId else nil
                local safeReason = if type(reason) == "string" and rejectionReasons[reason] then reason else "action_rejected"
                evidence:record("actions", safeReason, playerId)
            end)
        end,
        pickups = PickupService,
        vehiclePolicy = vehiclePolicy,
        vehicleActuator = vehicleActuator,
        vehicleObserver = if config.vehicleMotion then VehicleObserver.new(characters, evidence, vehiclePolicy, vehicleActuator, config.vehicleMotion) else nil,
        moderation = moderation,
        moderationWorker = worker,
        moderationScheduler = if scheduling then ModerationScheduler.new(moderation, worker, caseStore, scheduling) else nil,
        moderationAdmin = if moderation and config.authorizeModerator then ModerationAdmin.new(moderation, config.authorizeModerator, worker) else nil,
        pardonBatch = if config.pardonJobDataStore then PardonBatch.new(config.pardonJobDataStore, caseStore, moderation, worker,
            config.authorizeModerator, config.pardonBatchOptions) else nil,
        protect = function(container, options)
            return ProtectedArea.new(container, evidence, options)
        end,
    }
end

return Init