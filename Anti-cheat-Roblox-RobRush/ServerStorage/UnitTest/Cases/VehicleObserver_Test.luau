local root = game:GetService("ServerStorage").AntiCheat
local Observer = require(root.VehicleObserver)
local Policy = require(root.VehicleRollbackPolicy)
local Evidence = require(root.Evidence)

local profile = {
    speedLimit = 20, speedTolerance = 3, gravity = 196.2, minimumGravityFraction = 0.5,
    minimumWindow = 0.3, maximumSampleGap = 0.25, checkpointMaxAge = 3,
}
local config = { sampleInterval = 0.1, maxSamples = 12, contactHold = 0.4 }

local function scenario(options, test)
    local model = Instance.new("Model")
    model.Parent = workspace
    local body = Instance.new("Part")
    body.Anchored = true
    body.Position = Vector3.new(400, 200, 400)
    body.Parent = model
    model.PrimaryPart = body
    local seat = Instance.new("VehicleSeat")
    seat.Anchored = true
    seat.Parent = model
    local player = { UserId = 123 }
    local token, status = "character-a", "occupied"
    local reading = {context = "ground", planarSpeed = 10, verticalSpeed = 0, grounded = true, trusted = true, pivot = CFrame.identity}
    local evidence = Evidence.new(32)
    local count = 0
    local actuator = {
        checkpointSafe = function() return true end,
        apply = function()
            count += 1
            return true, "applied"
        end,
    }
    local serial = 0
    local observer = Observer.new({}, evidence, Policy, actuator, config, {
        capture = function() return reading end,
        resolveDriver = function() return player, token, status end,
        makeId = function() serial += 1 return tostring(serial) end,
    })
    observer:register(model, seat, profile, options)
    local function driver(value, id, mode)
        player, token, status = value, id, mode
    end
    local ok, failure = pcall(test, observer, model, reading, driver, evidence, actuator, function() return count end)
    observer:stop()
    model:Destroy()
    assert(ok, failure)
end

local function observations(observer, model, start, count)
    for index = 0, count-1 do observer:stepVehicle(model, start + index * 0.11) end
end

return function(t)
    t.test("ordinary chassis motion is evaluated without a finding", function()
        scenario({}, function(observer, model)
            observations(observer, model, 0, 12)
            local status = observer:statusFor(model)
            t.expect.equal(status.findings, 0)
            t.expect.equal(status.lastDecision, "no_sustained_anomaly")
            t.expect.equal(status.counts.ground, 12)
        end)
    end)

    t.test("observation mode records a sustained fixture discrepancy once", function()
        scenario({}, function(observer, model, reading, _, evidence, _, calls)
            observer:stepVehicle(model, 0)
            reading.planarSpeed = 10
            observations(observer, model, 0.11, 3)
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 12)
            t.expect.equal(observer:statusFor(model).findings, 1)
            t.expect.equal(evidence:list()[1].playerId, 123)
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("a verified matching session reaches the configured correction adapter", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observations(observer, model, 0, 4)
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 4)
            t.expect.equal(calls(), 1)
            t.expect.equal(observer:statusFor(model).corrections, 1)
            t.expect.equal(observer:healthSnapshot().corrections, 1)
        end)
    end)

    t.test("a changed driver never inherits another driver's safe checkpoint", function()
        scenario({ correction = true }, function(observer, model, reading, driver, evidence, _, calls)
            observations(observer, model, 0, 4)
            driver({ UserId = 321 }, "character-b", "occupied")
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 5)
            t.expect.equal(calls(), 0)
            t.expect.equal(observer:statusFor(model).lastDecision, "no_safe_checkpoint")
            t.expect.equal(evidence:list()[1].playerId, 321)
        end)
    end)

    t.test("unoccupied regular vehicles cannot produce a driver-attributed correction", function()
        scenario({ correction = true }, function(observer, model, reading, driver, _, _, calls)
            driver(nil, nil, "unoccupied")
            reading.planarSpeed = 50
            observations(observer, model, 0, 8)
            t.expect.equal(observer:statusFor(model).counts.unoccupied, 8)
            t.expect.equal(observer:statusFor(model).findings, 0)
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("an unoccupied Studio fixture cannot apply a correction", function()
        scenario({ correction = true, fixture = true }, function(observer, model, reading, driver, evidence, _, calls)
            driver(nil, nil, "unoccupied")
            observations(observer, model, 0, 4)
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 5)
            t.expect.equal(observer:statusFor(model).findings, 1)
            t.expect.equal(evidence:list()[1].playerId, nil)
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("an unknown network owner cannot authorize a correction", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observations(observer, model, 0, 4)
            reading.context = "authority_unverified"
            observations(observer, model, 0.44, 6)
            t.expect.equal(observer:statusFor(model).counts.authority_unverified, 6)
            t.expect.equal(observer:statusFor(model).findings, 0)
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("contact and unstable orientation are contextual observations", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observations(observer, model, 0, 4)
            reading.planarSpeed = 50
            reading.context = "contact"
            observations(observer, model, 0.44, 5)
            reading.context = "unstable_orientation"
            observations(observer, model, 0.99, 5)
            t.expect.equal(observer:statusFor(model).counts.contact, 5)
            t.expect.equal(observer:statusFor(model).counts.unstable_orientation, 5)
            t.expect.equal(observer:statusFor(model).findings, 0)
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("normal ballistic descent remains an allowed profile", function()
        scenario({}, function(observer, model, reading)
            observations(observer, model, 0, 4)
            reading.context = "air"
            reading.grounded = false
            for index = 0, 6 do
                reading.verticalSpeed = 30 - index * 21.582
                observer:stepVehicle(model, 0.44 + index * 0.11)
            end
            t.expect.equal(observer:statusFor(model).findings, 0)
            t.expect.equal(observer:statusFor(model).counts.air, 7)
        end)
    end)

    t.test("authorized recovery discards the previous physical reference", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observations(observer, model, 0, 4)
            t.expect.truthy(observer:rebase(model))
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 5)
            t.expect.equal(observer:statusFor(model).rebases, 1)
            t.expect.equal(observer:statusFor(model).lastDecision, "no_safe_checkpoint")
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("a missing interval removes a stale correction reference", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observations(observer, model, 0, 4)
            reading.planarSpeed = 40
            observations(observer, model, 2, 5)
            t.expect.equal(observer:statusFor(model).lastDecision, "no_safe_checkpoint")
            t.expect.equal(calls(), 0)
        end)
    end)

    t.test("an invalid physical sample is counted and the next capture recovers", function()
        scenario({}, function(observer, model, reading)
            reading.planarSpeed = 0/0
            t.expect.equal(observer:stepVehicle(model, 0), "invalid_sample")
            reading.planarSpeed = 10
            observations(observer, model, 0.11, 5)
            t.expect.equal(observer:healthSnapshot().invalidSamples, 1)
            t.expect.equal(observer:statusFor(model).counts.ground, 5)
            t.expect.equal(observer:statusFor(model).counts.invalid_sample, 1)
        end)
    end)

    t.test("the capture exception can recover without affecting other validation", function()
        scenario({}, function(observer, model)
            local capture = observer.capture
            observer.capture = function() error("fixture unavailable") end
            t.expect.equal(observer:stepVehicle(model, 0), "capture_unavailable")
            observer.capture = capture
            observations(observer, model, 0.11, 5)
            t.expect.equal(observer:healthSnapshot().captureErrors, 1)
            t.expect.equal(observer:statusFor(model).lastDecision, "no_sustained_anomaly")
        end)
    end)

    t.test("a recorder failure preserves a validated correction outcome", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, _, calls)
            observer.evidence = {record = function() error("fixture unavailable") end}
            observations(observer, model, 0, 4)
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 4)
            t.expect.equal(calls(), 1)
            t.expect.equal(observer:healthSnapshot().corrections, 1)
            t.expect.equal(observer:healthSnapshot().auditFailures, 2)
        end)
    end)

    t.test("an actuator that declines a destination does not count a correction", function()
        scenario({ correction = true }, function(observer, model, reading, _, _, actuator)
            actuator.apply = function() return false, "target_occupied" end
            observations(observer, model, 0, 4)
            reading.planarSpeed = 40
            observations(observer, model, 0.44, 4)
            t.expect.equal(observer:healthSnapshot().corrections, 0)
            t.expect.equal(observer:healthSnapshot().correctionErrors, 1)
        end)
    end)

    t.test("a destroyed registered root retires the observation without repeated errors", function()
        scenario({}, function(observer, model)
            observer:stepVehicle(model, 0)
            model.PrimaryPart:Destroy()
            t.expect.equal(observer:stepVehicle(model, 0.11), "removed")
            t.expect.equal(observer:healthSnapshot().registered, 0)
            t.expect.equal(observer:healthSnapshot().retired, 1)
            t.expect.equal(observer:healthSnapshot().captureErrors, 0)
        end)
    end)

    t.test("unregister removes the vehicle and its transient state", function()
        scenario({}, function(observer, model)
            observer:stepVehicle(model, 0)
            observer:unregister(model)
            t.expect.equal(observer:statusFor(model), nil)
            t.expect.equal(observer:stepVehicle(model, 0.11), "not_registered")
        end)
    end)
end
