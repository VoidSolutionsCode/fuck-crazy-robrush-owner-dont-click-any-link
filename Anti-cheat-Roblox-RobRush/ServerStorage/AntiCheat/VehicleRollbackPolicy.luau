local VehicleRollbackPolicy = {}

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validProfile(profile)
    return type(profile) == "table"
        and finite(profile.speedLimit) and profile.speedLimit > 0
        and finite(profile.speedTolerance) and profile.speedTolerance >= 0
        and finite(profile.gravity) and profile.gravity > 0
        and finite(profile.minimumGravityFraction)
        and profile.minimumGravityFraction > 0 and profile.minimumGravityFraction <= 1
        and finite(profile.minimumWindow) and profile.minimumWindow > 0
        and finite(profile.maximumSampleGap) and profile.maximumSampleGap > 0
        and finite(profile.checkpointMaxAge) and profile.checkpointMaxAge > 0
end

VehicleRollbackPolicy.isValidProfile = validProfile

local function result(action, reason, checkpointId)
    return { action = action, reason = reason, checkpointId = checkpointId }
end



function VehicleRollbackPolicy.evaluate(profile, samples, checkpoint)
    if not validProfile(profile) then
        return result("observe", "profile_unverified")
    end
    if type(samples) ~= "table" or #samples < 3 then
        return result("observe", "window_incomplete")
    end

    local first = samples[1]
    if type(first) ~= "table" then return result("observe", "sample_unverified") end
    local previous
    local authorizedMotion = false
    local sustainedGroundSpeed = true
    local unsupportedFlight = true

    for _, sample in samples do
        if type(sample) ~= "table" or sample.trusted ~= true
            or type(sample.vehicleSession) ~= "string" or sample.vehicleSession == ""
            or sample.vehicleSession ~= first.vehicleSession
            or not finite(sample.time)
            or not finite(sample.planarSpeed) or sample.planarSpeed < 0
            or not finite(sample.verticalSpeed)
            or type(sample.grounded) ~= "boolean" then
            return result("observe", "sample_unverified")
        end

        authorizedMotion = authorizedMotion or sample.authorizedMotion == true
        sustainedGroundSpeed = sustainedGroundSpeed and sample.grounded
            and sample.planarSpeed > profile.speedLimit + profile.speedTolerance
        unsupportedFlight = unsupportedFlight and not sample.grounded

        if previous then
            local interval = sample.time - previous.time
            if interval <= 0 or interval > profile.maximumSampleGap then
                return result("observe", "sample_gap")
            end
            local acceleration = (sample.verticalSpeed - previous.verticalSpeed) / interval
            unsupportedFlight = unsupportedFlight
                and acceleration > -profile.gravity * profile.minimumGravityFraction
        end
        previous = sample
    end

    if previous.time - first.time < profile.minimumWindow then
        return result("observe", "window_incomplete")
    end
    if authorizedMotion then
        return result("allow", "authorized_motion")
    end
    if not sustainedGroundSpeed and not unsupportedFlight then
        return result("allow", "no_sustained_anomaly")
    end

    if type(checkpoint) ~= "table" or checkpoint.safe ~= true
        or type(checkpoint.id) ~= "string" or checkpoint.id == ""
        or checkpoint.vehicleSession ~= first.vehicleSession
        or not finite(checkpoint.time)
        or checkpoint.time > first.time
        or previous.time - checkpoint.time > profile.checkpointMaxAge then
        return result("observe", "no_safe_checkpoint")
    end

    local reason = if sustainedGroundSpeed then "sustained_speed" else "unsupported_flight"
    return result("rollback", reason, checkpoint.id)
end

return VehicleRollbackPolicy