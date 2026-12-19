local CharacterIntegrityPolicy = {}
CharacterIntegrityPolicy.__index = CharacterIntegrityPolicy

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validVector(value)
    return typeof(value) == "Vector3" and finite(value.X) and finite(value.Y) and finite(value.Z)
end

function CharacterIntegrityPolicy.new(profile)
    for _, key in ipairs({"maxSampleGap", "inversionSeconds", "seatRecoverySeconds", "maxJumpRise",
        "jumpObservationSeconds", "insideSeconds", "maxReliablePingMs"}) do
        assert(finite(profile[key]) and profile[key] > 0, "Invalid integrity profile: " .. key)
    end
    assert(finite(profile.invertedUpDot) and profile.invertedUpDot >= -1 and profile.invertedUpDot < 0)
    return setmetatable({ profile = table.clone(profile) }, CharacterIntegrityPolicy)
end

local function onFoot(sample)
    return sample.mode == "ground" or sample.mode == "air"
end

local function exempt(sample)
    return sample.mode == "seat" or sample.mode == "authorized"
end

local function valid(sample)
    return type(sample) == "table" and type(sample.session) == "string" and #sample.session > 0
        and finite(sample.at) and sample.at >= 0 and validVector(sample.position)
        and finite(sample.upDot) and math.abs(sample.upDot) <= 1
        and (onFoot(sample) or exempt(sample) or sample.mode == "uncertain")
        and (sample.pingMs == nil or (finite(sample.pingMs) and sample.pingMs >= 0))
end

local function baseline(sample, graceUntil)
    return { last = sample, graceUntil = graceUntil or sample.at, episodes = {},
        jumpOrigin = nil, stableGround = false, barrier = nil }
end

local function quality(profile, reading)
    if not finite(reading.pingMs) then return "unknown" end
    return if reading.pingMs > profile.maxReliablePingMs then "degraded" else "normal"
end

function CharacterIntegrityPolicy:networkQuality(sample)
    return quality(self.profile, sample)
end



local function evidence(profile, state, key, active, duration, observed, previous, sample, output)
    if not active then
        state.episodes[key] = nil
        return
    end
    local episode = state.episodes[key]
    if not episode then
        episode = { start = sample.at, emitted = false, maxPingMs = nil, quality = "normal" }
        state.episodes[key] = episode
    end
    for _, reading in ipairs({previous, sample}) do
        local current = quality(profile, reading)
        if current == "unknown" or (current == "degraded" and episode.quality == "normal") then
            episode.quality = current
        end
        if reading.pingMs ~= nil then episode.maxPingMs = math.max(episode.maxPingMs or 0, reading.pingMs) end
    end
    local elapsed = sample.at - episode.start
    if not episode.emitted and elapsed >= duration then
        episode.emitted = true
        table.insert(output, { reason = key, observed = observed, elapsed = elapsed,
            network = episode.quality, pingMs = episode.maxPingMs })
    end
end

function CharacterIntegrityPolicy:observe(state, sample, geometry)
    if not valid(sample) then return nil, {}, "invalid_sample" end
    local profile = self.profile
    sample = table.clone(sample)
    if not state or state.last.session ~= sample.session then
        return baseline(sample), {}, "baseline"
    end
    local previous = state.last
    local dt = sample.at - previous.at
    if dt <= 0 then return state, {}, "out_of_order" end

    if exempt(sample) then
        return baseline(sample, sample.at + profile.seatRecoverySeconds), {}, "context_observed"
    end
    if exempt(previous) or dt > profile.maxSampleGap then
        return baseline(sample, math.max(state.graceUntil, sample.at + profile.seatRecoverySeconds)), {}, "context_changed"
    end
    if sample.at < state.graceUntil then
        return baseline(sample, state.graceUntil), {}, "recovering"
    end

    local output = {}
    state.last = sample



    local inverted = previous.upDot <= profile.invertedUpDot and sample.upDot <= profile.invertedUpDot
    if not inverted then
        state.inversionUnclassified = false
    elseif not onFoot(previous) or not onFoot(sample) then
        state.inversionUnclassified = true
    end
    local inversionDuration = profile.inversionSeconds * (if state.inversionUnclassified then 2 else 1)
    evidence(profile, state, "character_inverted", inverted,
        inversionDuration, sample.upDot, previous, sample, output)
    if state.inversionUnclassified and #output > 0 then
        output[#output].reason = "character_unclassified_inversion"
    end

    if not onFoot(sample) or not onFoot(previous) then
        state.jumpOrigin = nil
        state.stableGround = false
        state.barrier = nil
        state.episodes.jump_height_discrepancy = nil
        state.episodes.character_inside_solid = nil
        return state, output, "context_observed"
    end



    if sample.mode == "ground" then
        state.stableGround = previous.mode == "ground" and sample.support ~= nil
            and previous.support == sample.support and previous.supportFrame ~= nil
            and previous.supportFrame == sample.supportFrame
        state.jumpOrigin = nil
    elseif previous.mode == "ground" then
        state.jumpOrigin = if state.stableGround then previous.position.Y else nil
        state.stableGround = false
    end
    local rise = if state.jumpOrigin then sample.position.Y - state.jumpOrigin else 0
    evidence(profile, state, "jump_height_discrepancy",
        sample.mode == "air" and state.jumpOrigin ~= nil and rise > profile.maxJumpRise,
        profile.jumpObservationSeconds, rise, previous, sample, output)



    geometry = geometry or {}
    local inside = geometry.inside
    if inside ~= state.barrier then
        state.episodes.character_inside_solid = nil
        state.barrier = inside
    end
    evidence(profile, state, "character_inside_solid", inside ~= nil,
        profile.insideSeconds, 1, previous, sample, output)
    if geometry.crossed then
        local network = if quality(profile, previous) == "unknown" or quality(profile, sample) == "unknown" then "unknown"
            elseif quality(profile, previous) == "degraded" or quality(profile, sample) == "degraded" then "degraded" else "normal"
        table.insert(output, { reason = "character_solid_crossing", observed = (sample.position-previous.position).Magnitude,
            elapsed = dt, network = network, pingMs = if previous.pingMs or sample.pingMs then math.max(previous.pingMs or 0,sample.pingMs or 0) else nil })
    end

    return state, output, "observed"
end

return CharacterIntegrityPolicy
