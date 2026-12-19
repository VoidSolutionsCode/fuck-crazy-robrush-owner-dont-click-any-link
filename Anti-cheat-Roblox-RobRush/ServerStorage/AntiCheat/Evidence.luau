local Evidence = {}
Evidence.__index = Evidence

function Evidence.new(capacity, clock, coalesce)
    assert(type(capacity) == "number" and capacity % 1 == 0 and capacity >= 1 and capacity <= 10000)
    if coalesce then
        assert(type(coalesce.categories) == "table")
        assert(type(coalesce.windowSeconds) == "number" and coalesce.windowSeconds > 0 and coalesce.windowSeconds < math.huge)
    end
    return setmetatable({
        capacity = capacity,
        clock = clock or os.clock,
        entries = {},
        nextIndex = 1,
        size = 0,
        sequence = 0,
        window = coalesce and coalesce.windowSeconds,
        categories = coalesce and table.clone(coalesce.categories),
        recent = {},
        entryKeys = {},
    }, Evidence)
end


function Evidence:record(category, reason, playerId, subject)
    assert(type(category) == "string" and #category <= 64)
    assert(type(reason) == "string" and #reason <= 64)
    assert(playerId == nil or (type(playerId) == "number" and playerId % 1 == 0))
    assert(subject == nil or (type(subject) == "string" and #subject <= 120))

    local now = self.clock()
    assert(type(now) == "number" and now == now and math.abs(now) < math.huge)



    local key
    if self.categories and self.categories[category] and subject == nil then
        key = string.format("%d:%s%d:%s:%s", #category, category, #reason, reason, tostring(playerId))
        local prior = self.recent[key]
        if prior and now >= (prior.lastTime or prior.time) and now - prior.time < self.window then
            prior.lastTime = now
            prior.occurrences = (prior.occurrences or 1) + 1
            return prior.sequence
        end
    end

    local slot = self.nextIndex
    local oldKey = self.entryKeys[slot]
    if oldKey and self.recent[oldKey] == self.entries[slot] then
        self.recent[oldKey] = nil
    end
    self.sequence += 1
    local entry = {
        sequence = self.sequence,
        time = now,
        category = category,
        reason = reason,
        playerId = playerId,
        subject = subject,
    }

    self.entries[slot] = entry
    self.entryKeys[slot] = key
    if key then self.recent[key] = entry end
    self.nextIndex = self.nextIndex % self.capacity + 1
    self.size = math.min(self.capacity, self.size + 1)
    return self.sequence
end

function Evidence:list()
    local result = {}
    local first = (self.nextIndex - self.size - 1) % self.capacity + 1
    for offset = 0, self.size - 1 do
        local index = (first + offset - 1) % self.capacity + 1
        result[#result + 1] = table.clone(self.entries[index])
    end
    return result
end

return Evidence