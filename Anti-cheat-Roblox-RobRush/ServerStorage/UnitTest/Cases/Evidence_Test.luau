local Evidence = require(game:GetService("ServerStorage").AntiCheat.Evidence)

return function(t)
    t.test("a bounded record retains the newest entries in order", function()
        local events = Evidence.new(2, function() return 4 end)
        events:record("world", "first")
        events:record("world", "second")
        events:record("combat", "third", 10)
        local rows = events:list()
        t.expect.equal(#rows, 2)
        t.expect.equal(rows[1].reason, "second")
        t.expect.equal(rows[2].reason, "third")
        t.expect.equal(rows[2].playerId, 10)
        t.expect.equal(rows[2].sequence, 3)
    end)

    t.test("reading a snapshot cannot alter the evidence", function()
        local events = Evidence.new(2)
        events:record("world", "original")
        local rows = events:list()
        rows[1].reason = "modified"
        t.expect.equal(events:list()[1].reason, "original")
    end)

    t.test("a burst of one rejection preserves unrelated entries", function()
        local now = 4
        local events = Evidence.new(3, function() return now end, {
            windowSeconds = 5, categories = {actions = true},
        })
        events:record("world", "protected_area_change")
        local first = events:record("actions", "rate_limited", 10)
        for index = 1, 1000 do
            now = 4 + index * 0.004
            t.expect.equal(events:record("actions", "rate_limited", 10), first)
        end
        events:record("actions", "invalid_route", 10)
        local rows = events:list()
        t.expect.equal(#rows, 3)
        t.expect.equal(rows[1].reason, "protected_area_change")
        t.expect.equal(rows[2].occurrences, 1001)
        t.expect.equal(rows[2].time, 4)
        t.expect.equal(rows[2].lastTime, 8)
        t.expect.equal(rows[3].reason, "invalid_route")
    end)

    t.test("coalescing is scoped to user, category, reason and time window", function()
        local now = 4
        local events = Evidence.new(8, function() return now end, {
            windowSeconds = 5, categories = {actions = true, combat = true},
        })
        events:record("actions", "same", 10)
        events:record("actions", "same", 20)
        events:record("combat", "same", 10)
        events:record("actions", "other", 10)
        now = 9
        events:record("actions", "same", 10)
        events:record("actions", "same", 10)
        local rows = events:list()
        t.expect.equal(#rows, 5)
        t.expect.equal(rows[1].occurrences, nil)
        t.expect.equal(rows[5].occurrences, 2)
    end)

    t.test("eviction releases the index for a discarded rejection", function()
        local events = Evidence.new(2, function() return 4 end, {
            windowSeconds = 5, categories = {actions = true},
        })
        events:record("actions", "rate_limited", 10)
        events:record("world", "first")
        events:record("world", "second")
        t.expect.equal(events:record("actions", "rate_limited", 10), 4)
        local rows = events:list()
        t.expect.equal(rows[1].reason, "second")
        t.expect.equal(rows[2].sequence, 4)
    end)

    t.test("an older generation of a key cannot clear the current generation", function()
        local now = 4
        local events = Evidence.new(2, function() return now end, {
            windowSeconds = 5, categories = {actions = true},
        })
        events:record("actions", "rate_limited", 10)
        now = 10
        local current = events:record("actions", "rate_limited", 10)
        events:record("world", "first")
        t.expect.equal(events:record("actions", "rate_limited", 10), current)
        t.expect.equal(events:list()[1].occurrences, 2)
    end)

    t.test("detailed evidence remains independent in a coalesced category", function()
        local events = Evidence.new(4, function() return 4 end, {
            windowSeconds = 5, categories = {actions = true},
        })
        events:record("actions", "state", 10, "first")
        events:record("actions", "state", 10, "second")
        local rows = events:list()
        t.expect.equal(#rows, 2)
        t.expect.equal(rows[1].subject, "first")
        t.expect.equal(rows[2].subject, "second")
    end)

    t.test("unknown object origin can be recorded without a player", function()
        local events = Evidence.new(2)
        events:record("world", "unregistered_server_part", nil, "Part")
        t.expect.equal(events:list()[1].playerId, nil)
    end)
end