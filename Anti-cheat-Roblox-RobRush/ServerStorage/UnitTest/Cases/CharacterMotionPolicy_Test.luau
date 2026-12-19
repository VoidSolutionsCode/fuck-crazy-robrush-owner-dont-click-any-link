local Policy = require(game:GetService("ServerStorage").AntiCheat.CharacterMotionPolicy)
local config = {
    windowSeconds = 1, speed = 10, distanceTolerance = 2,
    maxSampleGap = 0.8, requiredWindows = 2, airSeconds = 2,
    upDot = 0.5, orientationSeconds = 1,
}

local function sample(at, x, mode, upDot, support, frame, session)
    return {
        at = at, position = Vector3.new(x, 3, 0), mode = mode or "ground",
        upDot = upDot or 1, support = support or "floor",
        supportFrame = frame or CFrame.identity, session = session or "generation-a",
    }
end

local function feed(policy, samples)
    local state
    local found = {}
    for _, reading in ipairs(samples) do
        local issues
        state, issues = policy:observe(state, reading)
        for _, issue in ipairs(issues) do table.insert(found, issue) end
    end
    return found, state
end

local function airborneProfile()
    local profile = table.clone(config)
    profile.airSeconds = 10
    profile.flightObservationSeconds = 2
    profile.flightVerticalTolerance = 4
    return profile
end

local function unsupported(at, height)
    local reading = sample(at, 0, "air")
    reading.position = Vector3.new(0, height, 0)
    reading.supportAbsent = true
    return reading
end

return function(t)
    t.test("sustained stationary height without server geometry generates an observation", function()
        local readings = {}
        for i = 0, 6 do readings[#readings+1] = unsupported(i * 0.5, 50) end
        local findings = feed(Policy.new(airborneProfile()), readings)
        t.expect.equal(#findings, 1)
        t.expect.equal(findings[1].reason, "unsupported_sustained_motion")
    end)

    t.test("continued ascent without support generates an observation", function()
        local readings = {}
        for i = 0, 6 do readings[#readings+1] = unsupported(i * 0.5, 50 + i * 5) end
        local findings = feed(Policy.new(airborneProfile()), readings)
        t.expect.equal(#findings, 1)
        t.expect.equal(findings[1].reason, "unsupported_sustained_motion")
    end)

    t.test("ballistic fall does not generate an unsupported ascent observation", function()
        local readings = {}
        for i = 0, 6 do
            local at = i * 0.5
            readings[#readings+1] = unsupported(at, 1000 - 0.5 * 196.2 * at * at)
        end
        t.expect.equal(#feed(Policy.new(airborneProfile()), readings), 0)
    end)

    t.test("a normal ballistic jump returns before sustained evidence", function()
        local readings = {}
        for i = 0, 4 do
            local at = i * 0.2
            readings[#readings+1] = unsupported(at, 10 + 60 * at - 98.1 * at * at)
        end
        readings[#readings+1] = sample(1, 0)
        t.expect.equal(#feed(Policy.new(airborneProfile()), readings), 0)
    end)

    t.test("geometry or authorized motion interrupts an unsupported observation", function()
        local readings = {unsupported(0, 50), unsupported(0.5, 50), unsupported(1, 50)}
        local grounded = unsupported(1.5, 50)
        grounded.mode = "authorized"
        readings[#readings+1] = grounded
        for i = 4, 6 do readings[#readings+1] = unsupported(i * 0.5, 50) end
        t.expect.equal(#feed(Policy.new(airborneProfile()), readings), 0)
    end)

    t.test("ordinary walking remains within its declared profile", function()
        local samples = {}
        for index = 0, 12 do table.insert(samples, sample(index * 0.5, index * 4)) end
        local findings = feed(Policy.new(config), samples)
        t.expect.equal(#findings, 0)
    end)

    t.test("a single displacement correction does not establish sustained evidence", function()
        local samples = {
            sample(0, 0), sample(0.5, 30), sample(1, 30),
            sample(1.5, 30), sample(2, 30), sample(2.5, 30), sample(3, 30),
        }
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("repeated incompatible synthetic ground movement produces one observation", function()
        local samples = {}
        for index = 0, 12 do table.insert(samples, sample(index * 0.5, index * 12)) end
        local findings = feed(Policy.new(config), samples)
        t.expect.equal(#findings, 1)
        t.expect.equal(findings[1].reason, "ground_profile_discrepancy")
    end)

    t.test("normal movement separates two independent discrepancy episodes", function()
        local samples = {}
        local x = 0
        for index = 0, 14 do
            if index > 0 and (index <= 4 or index >= 9) then x += 12 end
            table.insert(samples, sample(index * 0.5, x))
        end
        local findings = feed(Policy.new(config), samples)
        t.expect.equal(#findings, 2)
    end)

    t.test("transport on the same moving platform preserves relative position", function()
        local samples = {}
        for index = 0, 8 do
            local frame = CFrame.new(index * 16, 0, 0)
            table.insert(samples, sample(index * 0.5, index * 16 + 2, "ground", 1, "platform", frame))
        end
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("a rotating support transports the character in its local reference frame", function()
        local samples = {}
        for index = 0, 8 do
            local frame = CFrame.Angles(0, index * math.pi / 2, 0)
            local reading = sample(index * 0.5, 0, "ground", 1, "platform", frame)
            reading.position = frame:PointToWorldSpace(Vector3.new(20, 3, 0))
            samples[#samples + 1] = reading
        end
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("support changes create a new context instead of comparing different supports", function()
        local policy = Policy.new(config)
        local state = policy:observe(nil, sample(0, 0))
        local nextState, findings, status = policy:observe(state, sample(0.5, 50, "ground", 1, "new support"))
        t.expect.equal(status, "support_changed")
        t.expect.equal(nextState.windowDistance, 0)
        t.expect.equal(#findings, 0)
    end)

    t.test("a brief ordinary jump creates no unsupported-motion observation", function()
        local samples = { sample(0, 0), sample(0.5, 2, "air"), sample(1, 5, "air"), sample(1.5, 7) }
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("a continued unsupported interval records only a contextual observation", function()
        local samples = {}
        for index = 0, 10 do table.insert(samples, sample(index * 0.5, index, "air")) end
        local findings = feed(Policy.new(config), samples)
        t.expect.equal(#findings, 1)
        t.expect.equal(findings[1].reason, "extended_unsupported_motion")
        t.expect.equal(findings[1].elapsed, 2)
    end)

    t.test("orientation is observed only after sustained ordinary ground context", function()
        local samples = {}
        for index = 0, 6 do table.insert(samples, sample(index * 0.5, 0, "ground", -1)) end
        local findings = feed(Policy.new(config), samples)
        t.expect.equal(#findings, 1)
        t.expect.equal(findings[1].reason, "ground_orientation_observation")
    end)

    t.test("one brief tilt and a seated orientation have no ground finding", function()
        local samples = {
            sample(0, 0), sample(0.5, 0, "ground", -1), sample(1, 0),
            sample(1.5, 20, "seat", -1), sample(2, 60, "seat", -1), sample(2.5, 110, "seat", -1),
        }
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("a missing interval and delayed samples establish a new baseline", function()
        local policy = Policy.new(config)
        local state = policy:observe(nil, sample(0, 0))
        local reset, findings, status = policy:observe(state, sample(3, 100))
        t.expect.equal(status, "context_changed")
        t.expect.equal(reset.windowDistance, 0)
        t.expect.equal(#findings, 0)
        local previous, rejected, reason = policy:observe(reset, sample(2, 50))
        t.expect.equal(previous, reset)
        t.expect.equal(reason, "out_of_order")
        t.expect.equal(#rejected, 0)
    end)

    t.test("a new character generation does not inherit the previous distance", function()
        local policy = Policy.new(config)
        local state = policy:observe(nil, sample(0, 0))
        local changed, findings, status = policy:observe(state, sample(0.5, 100, "ground", 1, nil, nil, "generation-b"))
        t.expect.equal(status, "baseline")
        t.expect.equal(changed.windowDistance, 0)
        t.expect.equal(#findings, 0)
    end)

    t.test("authorized motion and unclassified activity carry no discrepancy", function()
        local samples = {
            sample(0, 0), sample(0.5, 100, "authorized"),
            sample(1, 200, "authorized"), sample(1.5, 300, "uncertain"), sample(2, 310),
        }
        t.expect.equal(#feed(Policy.new(config), samples), 0)
    end)

    t.test("malformed coordinates and incomplete support clear the sample baseline", function()
        local policy = Policy.new(config)
        local invalid = sample(0, 0)
        invalid.position = Vector3.new(0/0, 0, 0)
        local state, findings, reason = policy:observe(nil, invalid)
        t.expect.equal(state, nil)
        t.expect.equal(reason, "invalid_sample")
        t.expect.equal(#findings, 0)
        invalid = sample(0, 0)
        invalid.supportFrame = nil
        t.expect.equal(policy:observe(nil, invalid), nil)
    end)
end
