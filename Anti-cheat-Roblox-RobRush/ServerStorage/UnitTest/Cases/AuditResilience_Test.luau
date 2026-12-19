local Root = game:GetService("ServerStorage").AntiCheat
local ActionGate = require(Root.ActionGate)
local Init = require(Root.Init)
local Combat = require(Root.CombatGuard)
local Area = require(Root.ProtectedArea)

local function routes(handler)
    return { Interaction = { Claim = { limit = { capacity = 4, refillPerSecond = 1 }, handle = handler } } }
end
local limits = { capacity = 10, refillPerSecond = 1 }

return function(t)
    t.test("a rejected action is audited without changing its result", function()
        local runtime = Init.new({})
        local gate = runtime.createActionGate(routes(function() return false, "item_out_of_range" end), limits)
        local ok, reason = gate:dispatch({}, "Interaction", "Claim")
        t.expect.falsy(ok)
        t.expect.equal(reason, "item_out_of_range")
        local evidence = runtime.evidence:list()
        t.expect.equal(#evidence, 1)
        t.expect.equal(evidence[1].category, "actions")
        t.expect.equal(evidence[1].reason, "item_out_of_range")
        t.expect.equal(evidence[1].playerId, nil)
    end)
    t.test("the audit excludes arbitrary handler values and supplied payloads", function()
        local runtime = Init.new({})
        local gate = runtime.createActionGate(routes(function(_, payload) return false, payload end), limits)
        local actor = {}
        gate:dispatch(actor, "Interaction", "Claim", "untrusted fixture")
        gate:dispatch(actor, "Interaction", "Unknown", "untrusted fixture")
        local evidence = runtime.evidence:list()
        t.expect.equal(evidence[1].reason, "action_rejected")
        t.expect.equal(evidence[2].reason, "unknown_route")
        t.expect.equal(evidence[1].subject, nil)
    end)
    t.test("an audit failure does not permit a denied action or block an allowed action", function()
        local calls = 0
        local gate = ActionGate.new(routes(function(_, allowed)
            calls += 1
            return allowed, if allowed then "ok" else "denied"
        end), limits, nil, function() error("fixture audit failure") end)
        local actor = {}
        local ok, reason = gate:dispatch(actor, "Interaction", "Claim", false)
        t.expect.falsy(ok)
        t.expect.equal(reason, "denied")
        t.expect.truthy(gate:dispatch(actor, "Interaction", "Claim", true))
        t.expect.equal(calls, 2)
    end)
    t.test("a combat audit failure preserves denial, cooldown and ammo", function()
        local now = 100
        local combat = Combat.new({ Training = { interval = 0.5, magazineSize = 2 } },
            { record = function() error("fixture audit failure") end }, function() return now end)
        combat:beginSession(1, "session")
        combat:equip(1, "session", "Training")
        combat:replenish(1, "session", "Training", 2)
        t.expect.truthy(combat:authorizeShot(1, "session", "Training"))
        local ok, reason = combat:authorizeShot(1, "session", "Training")
        t.expect.falsy(ok)
        t.expect.equal(reason, "fire_cadence")
        now += 1
        local accepted, _, remaining = combat:authorizeShot(1, "session", "Training")
        t.expect.truthy(accepted)
        t.expect.equal(remaining, 0)
    end)
    t.test("a failed world audit can be retried without an incorrect attribution", function()
        local folder = Instance.new("Folder")
        folder.Parent = workspace
        local part = Instance.new("Part")
        part.Parent = folder
        local attempts = 0
        local area = Area.new(folder, { record = function(_, _, _, playerId)
            attempts += 1
            assert(playerId == nil)
            if attempts == 1 then error("fixture audit failure") end
        end })
        local ok, failure = pcall(function()
            local accepted, reason = area:inspect(part)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "unregistered_server_part")
            area:inspect(part)
            area:inspect(part)
            t.expect.equal(attempts, 2)
        end)
        area:stop()
        folder:Destroy()
        assert(ok, failure)
    end)
end
