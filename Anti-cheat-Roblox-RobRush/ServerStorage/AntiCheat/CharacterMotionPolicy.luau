local CharacterMotionPolicy = {}
CharacterMotionPolicy.__index = CharacterMotionPolicy

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function finiteVector(value)
    return typeof(value) == "Vector3" and finite(value.X) and finite(value.Y) and finite(value.Z)
end

local function finiteFrame(value)
    if typeof(value) ~= "CFrame" then return false end
    for _, component in ipairs({ value:GetComponents() }) do
        if not finite(component) then return false end
    end
    return true
end

local modes = { ground = true, air = true, seat = true, authorized = true, uncertain = true }
local profileNumbers = { "windowSeconds", "speed", "distanceTolerance", "maxSampleGap", "airSeconds", "orientationSeconds" }

function CharacterMotionPolicy.new(profile)
    for _, name in ipairs(profileNumbers) do
        assert(finite(profile[name]) and profile[name] > 0, "Invalid profile field: " .. name)
    end
    assert(finite(profile.upDot) and profile.upDot >= -1 and profile.upDot <= 1)
    assert(finite(profile.requiredWindows) and profile.requiredWindows >= 2 and profile.requiredWindows % 1 == 0)
    if profile.flightObservationSeconds ~= nil then
        assert(finite(profile.flightObservationSeconds) and profile.flightObservationSeconds > 0)
        assert(finite(profile.flightVerticalTolerance) and profile.flightVerticalTolerance >= 0)
    end
    return setmetatable({ profile = table.clone(profile) }, CharacterMotionPolicy)
end

local function baseline(sample)
    return {
        last = sample, windowDuration = 0, windowDistance = 0, overWindows = 0,
        airDuration = 0, flightDuration = 0, orientationDuration = 0, emitted = {},
    }
end

local function addFinding(state, findings, reason, observed, elapsed)
    if not state.emitted[reason] then
        state.emitted[reason] = true
        table.insert(findings, { reason = reason, observed = observed, elapsed = elapsed })
    end
end

local function validSample(sample)
    return type(sample) == "table" and type(sample.session) == "string" and #sample.session > 0
        and finite(sample.at) and sample.at >= 0 and finiteVector(sample.position)
        and finite(sample.upDot) and math.abs(sample.upDot) <= 1
        and type(sample.mode) == "string" and modes[sample.mode]
        and (sample.supportAbsent == nil or type(sample.supportAbsent) == "boolean")
        and (sample.mode ~= "ground" or (sample.support ~= nil and finiteFrame(sample.supportFrame)))
end



function CharacterMotionPolicy:observe(state, sample)
    if not validSample(sample) then
        return nil, {}, "invalid_sample"
    end
    sample = table.clone(sample)
    if not state or state.last.session ~= sample.session then
        return baseline(sample), {}, "baseline"
    end

    local previous = state.last
    local dt = sample.at - previous.at
    if dt <= 0 then return state, {}, "out_of_order" end
    if dt > self.profile.maxSampleGap or previous.mode ~= sample.mode then
        return baseline(sample), {}, "context_changed"
    end
    if sample.mode ~= "ground" and sample.mode ~= "air" then
        return baseline(sample), {}, "context_observed"
    end
    if sample.mode == "ground" and previous.support ~= sample.support then
        return baseline(sample), {}, "support_changed"
    end

    local findings = {}
    local profile = self.profile
    state.last = sample
    if sample.mode == "ground" then
        local relative = previous.supportFrame:PointToObjectSpace(previous.position)
        local transported = sample.supportFrame:PointToWorldSpace(relative)
        local delta = sample.position - transported
        local planar = Vector3.new(delta.X, 0, delta.Z).Magnitude
        if not finite(planar) then return baseline(sample), {}, "invalid_displacement" end

        state.windowDuration += dt
        state.windowDistance += planar
        if state.windowDuration >= profile.windowSeconds then
            local speed = state.windowDistance / state.windowDuration
            if state.windowDistance > profile.speed * state.windowDuration + profile.distanceTolerance then
                state.overWindows += 1
                if state.overWindows >= profile.requiredWindows then
                    addFinding(state, findings, "ground_profile_discrepancy", speed, state.windowDuration)
                end
            else
                state.overWindows = 0
                state.emitted.ground_profile_discrepancy = nil
            end
            state.windowDuration = 0
            state.windowDistance = 0
        end

        if sample.upDot < profile.upDot and previous.upDot < profile.upDot then
            state.orientationDuration += dt
            if state.orientationDuration >= profile.orientationSeconds then
                addFinding(state, findings, "ground_orientation_observation", sample.upDot, state.orientationDuration)
            end
        else
            state.orientationDuration = 0
            state.emitted.ground_orientation_observation = nil
        end
    else
        state.airDuration += dt
        if state.airDuration >= profile.airSeconds then
            addFinding(state, findings, "extended_unsupported_motion", state.airDuration, state.airDuration)
        end


        if profile.flightObservationSeconds and previous.supportAbsent == true and sample.supportAbsent == true then
            local verticalSpeed = (sample.position.Y - previous.position.Y) / dt
            if finite(verticalSpeed) and verticalSpeed >= -profile.flightVerticalTolerance then
                state.flightDuration += dt
                if state.flightDuration >= profile.flightObservationSeconds then
                    addFinding(state, findings, "unsupported_sustained_motion", verticalSpeed, state.flightDuration)
                end
            else
                state.flightDuration = 0
                state.emitted.unsupported_sustained_motion = nil
            end
        else
            state.flightDuration = 0
            state.emitted.unsupported_sustained_motion = nil
        end
    end
    return state, findings, "observed"
end

return CharacterMotionPolicy
