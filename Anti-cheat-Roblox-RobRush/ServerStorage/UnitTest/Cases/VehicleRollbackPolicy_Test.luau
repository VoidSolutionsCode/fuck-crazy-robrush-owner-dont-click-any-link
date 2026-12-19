local Policy = require(game:GetService("ServerStorage").AntiCheat.VehicleRollbackPolicy)


local function profile(speed)
    return {
        speedLimit = speed,
        speedTolerance = 5,
        gravity = 196.2,
        minimumGravityFraction = 0.5,
        minimumWindow = 0.25,
        maximumSampleGap = 0.2,
        checkpointMaxAge = 2,
    }
end

local function window(speeds, grounded, vertical, authorized)
    local rows = {}
    for index, speed in speeds do
        rows[index] = {
            vehicleSession = "vehicle-session-1",
            trusted = true,
            time = 1 + (index - 1) * 0.1,
            planarSpeed = speed,
            verticalSpeed = if vertical then vertical[index] else 0,
            grounded = grounded,
            authorizedMotion = authorized == true,
        }
    end
    return rows
end

local function checkpoint()
    return { id = "safe-ground", safe = true, time = 0.9, vehicleSession = "vehicle-session-1" }
end

return function(t)
    t.test("malformed observation containers never authorize a correction", function()
        local rows = window({140,140,140,140}, true)
        t.expect.equal(Policy.evaluate("invalid", rows, checkpoint()).action, "observe")
        t.expect.equal(Policy.evaluate(profile(100), nil, checkpoint()).action, "observe")
        t.expect.equal(Policy.evaluate(profile(100), rows, "invalid").reason, "no_safe_checkpoint")
        rows[2] = "invalid"
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).reason, "sample_unverified")
    end)


    t.test("stock speed is allowed", function()
        local result = Policy.evaluate(profile(100), window({100, 100, 100, 100}, true), checkpoint())
        t.expect.equal(result.action, "allow")
    end)


    t.test("identical motion follows the selected profile", function()
        local rows = window({120, 120, 120, 120}, true)
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "rollback")
        t.expect.equal(Policy.evaluate(profile(123), rows, checkpoint()).action, "allow")
    end)


    for _, factor in {1.10, 1.20, 1.50, 3.00, 6.00} do
        t.test(string.format("synthetic sustained speed %.2fx requests rollback", factor), function()
            local rate = factor * 100
            local rows = window({rate, rate, rate, rate}, true)
            local result = Policy.evaluate(profile(100), rows, checkpoint())
            t.expect.equal(result.action, "rollback")
            t.expect.equal(result.checkpointId, "safe-ground")
        end)
    end


    t.test("one spike does not roll the car back", function()
        local rows = window({100, 170, 100, 100}, true)
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "allow")
    end)


    t.test("verified impact allows a fast vehicle to stay in play", function()
        local rows = window({160, 156, 149, 137}, true, nil, true)
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "allow")
    end)


    t.test("verified terrain launch is preserved", function()
        local rows = window({130, 130, 130, 130}, false, {10, 10, 10, 10}, true)
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "allow")
    end)


    t.test("server-confirmed self-righting is preserved", function()
        local rows = window({3, 3, 2, 2}, false, {1, 1, 1, 1})
        rows[3].authorizedMotion = true
        local decision = Policy.evaluate(profile(100), rows, checkpoint())
        t.expect.equal(decision.action, "allow")
        t.expect.equal(decision.reason, "authorized_motion")
    end)


    t.test("uncertain contact during recovery cannot request rollback", function()
        local rows = window({3, 3, 2, 2}, false, {1, 1, 1, 1})
        rows[2].grounded = nil
        local decision = Policy.evaluate(profile(100), rows, checkpoint())
        t.expect.equal(decision.action, "observe")
    end)


    t.test("ballistic flight through the apex is preserved", function()
        local rows = window({95, 95, 95, 95}, false, {20, 0, -20, -40})
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "allow")
    end)


    t.test("unsupported sustained flight requests rollback", function()
        local rows = window({80, 80, 80, 80}, false, {0, 0, 0, 0})
        local result = Policy.evaluate(profile(100), rows, checkpoint())
        t.expect.equal(result.action, "rollback")
        t.expect.equal(result.reason, "unsupported_flight")
    end)


    for _, invalid in {
        { label = "missing" },
        { label = "blocked", change = function(c) c.safe = false end },
        { label = "stale", change = function(c) c.time = -3 end },
        { label = "other session", change = function(c) c.vehicleSession = "previous-seat" end },
    } do
        t.test("a " .. invalid.label .. " checkpoint keeps the case in observation", function()
            local selected
            if invalid.change then
                selected = checkpoint()
                invalid.change(selected)
            end
            local rows = window({160, 160, 160, 160}, true)
            t.expect.equal(Policy.evaluate(profile(100), rows, selected).action, "observe")
        end)
    end


    t.test("unverified context stays in observation", function()
        local rows = window({160, 160, 160, 160}, true)
        rows[3].trusted = false
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "observe")
    end)


    t.test("mixed vehicle sessions stay in observation", function()
        local rows = window({160, 160, 160, 160}, true)
        rows[4].vehicleSession = "another-driver"
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "observe")
    end)


    t.test("a gap stays in observation", function()
        local rows = window({160, 160, 160, 160}, true)
        rows[4].time = 3
        t.expect.equal(Policy.evaluate(profile(100), rows, checkpoint()).action, "observe")
    end)


    t.test("an uncalibrated model stays in observation", function()
        local rows = window({160, 160, 160, 160}, true)
        t.expect.equal(Policy.evaluate(nil, rows, checkpoint()).action, "observe")
    end)
end