local Root = game:GetService("ServerStorage").AntiCheat
local CaseStore = require(Root.CaseStore)
local Ledger = require(Root.ModerationLedger)
local Worker = require(Root.ModerationWorker)
local Admin = require(Root.ModerationAdmin)

local function fakeDataStore()
    local data = {}
    local store = {
        reject = false,
        loseResponse = false,
        callbacks = 0,
        lastUserIds = nil,
        lastMetadata = nil,
    }

    function store:GetAsync(key)
        if self.reject then error("simulated unavailable") end
        return data[key]
    end

    function store:UpdateAsync(key, callback)
        if self.reject then error("simulated unavailable") end
        local keyInfo = { GetMetadata = function() return { fixture = true } end }

        callback(data[key], keyInfo)
        self.callbacks += 1
        local value, userIds, metadata = callback(data[key], keyInfo)
        self.callbacks += 1
        if value ~= nil then
            data[key] = value
            self.lastUserIds = userIds
            self.lastMetadata = metadata
        end
        if self.loseResponse then error("simulated response loss") end
        return value
    end

    return store
end

local function setup()
    local current = 1000
    local store = fakeDataStore()
    local adapter = CaseStore.new(store)
    local function clock() return current end
    return Ledger.new(adapter, clock), function(now) current = now end, store, adapter, clock
end

local function incident(id)
    return { id = id, rule = "fixture", version = "1", evidenceRef = "verified-test-case", summary = "Synthetic verified event" }
end

return function(t)
    t.test("the first case is due five minutes after confirmation", function()
        local ledger, advance = setup()
        local case = ledger:confirm(123, incident("a"))
        t.expect.equal(case.dueAt, 1300)
        t.expect.equal(case.duration, 86400)
        advance(1299)
        local claim, reason = ledger:claimDue(123, "worker-1", 30)
        t.expect.equal(claim, nil)
        t.expect.equal(reason, "no_claim")
        advance(1300)
        t.expect.equal(ledger:claimDue(123, "worker-1", 30).id, "a")
    end)

    t.test("confirmed cases progress through the four agreed durations", function()
        local ledger = setup()
        local durations = {86400, 604800, 1296000, -1, -1}
        for i, expected in ipairs(durations) do
            local case = ledger:confirm(123, incident("case-" .. i))
            t.expect.equal(case.strike, i)
            t.expect.equal(case.duration, expected)
        end
    end)

    t.test("an identical incident never increments the counter twice", function()
        local ledger, advance, store = setup()
        local first = ledger:confirm(123, incident("same"))
        advance(2000)
        local again = ledger:confirm(123, incident("same"))
        t.expect.equal(again.dueAt, first.dueAt)
        local record = ledger:read(123)
        t.expect.equal(record.strikes, 1)
        t.expect.truthy(store.callbacks > 1)
    end)

    t.test("a new ledger instance retrieves the original pending case", function()
        local ledger, advance, _, adapter, clock = setup()
        ledger:confirm(123, incident("old"))
        advance(1350)
        local restarted = Ledger.new(adapter, clock)
        local claimed = restarted:claimDue(123, "new-server", 30)
        t.expect.equal(claimed.dueAt, 1300)
        t.expect.equal(claimed.strike, 1)
    end)

    t.test("another worker cannot claim a case while a claim is active", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("one"))
        ledger:confirm(123, incident("two"))
        advance(1300)
        t.expect.equal(ledger:claimDue(123, "A", 30).id, "one")
        local nextCase, reason = ledger:claimDue(123, "B", 30)
        t.expect.equal(nextCase, nil)
        t.expect.equal(reason, "no_claim")
    end)

    t.test("a lost worker lease leaves the case uncertain instead of repeating it", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        advance(1331)
        t.expect.equal(ledger:claimDue(123, "B", 30), nil)
        t.expect.equal(ledger:read(123).cases.a.state, "uncertain")
    end)

    t.test("a confirmed restriction in history reconciles an uncertain case", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        ledger:finishApply(123, "a", "A", "uncertain")
        t.expect.equal(ledger:reconcile(123, "a", "applied").state, "applied")
        t.expect.equal(ledger:claimDue(123, "B", 30), nil)
    end)

    t.test("a verified not-sent result preserves the original deadline for retry", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        t.expect.equal(ledger:finishApply(123, "a", "A", "not_sent").state, "pending")
        advance(1400)
        local nextCase = ledger:claimDue(123, "B", 30)
        t.expect.equal(nextCase.dueAt, 1300)
        t.expect.equal(nextCase.applyToken, "B")
    end)

    t.test("a stale worker token cannot alter the current application", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        ledger:finishApply(123, "a", "A", "not_sent")
        ledger:claimDue(123, "B", 30)
        ledger:finishApply(123, "a", "A", "applied")
        t.expect.equal(ledger:read(123).cases.a.applyToken, "B")
        t.expect.equal(ledger:read(123).cases.a.state, "applying")
    end)

    t.test("pardon cancels pending cases without resetting the strike count", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        local record = ledger:requestPardon(123, "admin-a", 88)
        t.expect.equal(record.cases.a.state, "pardoned")
        t.expect.equal(record.strikes, 1)
        advance(1600)
        t.expect.equal(ledger:claimDue(123, "A", 30), nil)
    end)

    t.test("pardon during application waits for the worker outcome and reversal", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        ledger:requestPardon(123, "admin-a", 88)
        t.expect.equal(ledger:finishPardon(123, "a").state, "applying")
        ledger:finishApply(123, "a", "A", "applied")
        t.expect.equal(ledger:finishPardon(123, "a").state, "pardoned")
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("pardon during an uncertain outcome is preserved until reconciliation", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        ledger:finishApply(123, "a", "A", "uncertain")
        ledger:requestPardon(123, "admin-a", 88)
        t.expect.equal(ledger:finishPardon(123, "a").state, "uncertain")
        t.expect.equal(ledger:reconcile(123, "a", "not_sent").state, "pardoned")
    end)

    t.test("resetting counters keeps applied sanctions and existing incident identities", function()
        local ledger, advance = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        ledger:claimDue(123, "A", 30)
        ledger:finishApply(123, "a", "A", "applied")
        local reset = ledger:resetCounter(123, "reset-a", 88)
        t.expect.equal(reset.strikes, 0)
        t.expect.equal(reset.cases.a.state, "applied")
        ledger:confirm(123, incident("a"))
        t.expect.equal(ledger:read(123).strikes, 0)
        t.expect.equal(ledger:confirm(123, incident("b")).duration, 86400)
    end)

    t.test("a retried reset cannot clear offenses confirmed after the original reset", function()
        local ledger = setup()
        ledger:confirm(123, incident("a"))
        ledger:resetCounter(123, "admin-1", 88)
        ledger:confirm(123, incident("b"))
        t.expect.equal(ledger:resetCounter(123, "admin-1", 88).strikes, 1)
    end)

    t.test("a reused administrative operation ID cannot change its meaning", function()
        local ledger = setup()
        ledger:confirm(123, incident("a"))
        ledger:requestPardon(123, "op", 88)
        local _, reason = ledger:resetCounter(123, "op", 88)
        t.expect.equal(reason, "operation_conflict")
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("database unavailability does not create a confirmed case", function()
        local ledger, _, store = setup()
        store.reject = true
        local case, reason = ledger:confirm(123, incident("a"))
        t.expect.equal(case, nil)
        t.expect.equal(reason, "store_unavailable")
        store.reject = false
        t.expect.equal(ledger:read(123).strikes, 0)
    end)

    t.test("a lost confirmation response can retry the same incident safely", function()
        local ledger, _, store = setup()
        store.loseResponse = true
        local _, reason = ledger:confirm(123, incident("a"))
        t.expect.equal(reason, "store_unavailable")
        store.loseResponse = false
        ledger:confirm(123, incident("a"))
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("persistent case keys and metadata identify the affected user", function()
        local ledger, _, store, adapter = setup()
        ledger:confirm(123, incident("a"))
        t.expect.equal(adapter:key(123), "User_123")
        t.expect.equal(store.lastUserIds[1], 123)
        t.expect.equal(store.lastMetadata.fixture, true)
    end)

    t.test("a different user has independent records", function()
        local ledger = setup()
        ledger:confirm(123, incident("a"))
        t.expect.equal(ledger:read(124).strikes, 0)
        t.expect.equal(ledger:confirm(124, incident("a")).strike, 1)
    end)

    t.test("a worker processes the due case after reentry and never reapplies it", function()
        local ledger, advance, _, adapter, clock = setup()
        ledger:confirm(123, incident("a"))
        local calls = 0
        local restriction = { apply = function(_, userId, case)
            calls += 1
            t.expect.equal(userId, 123)
            t.expect.equal(case.duration, 86400)
            return "applied"
        end }
        local worker = Worker.new(ledger, restriction, nil, clock)
        advance(1299)
        local _, reason = worker:processDue(123)
        t.expect.equal(reason, "no_due_case")
        t.expect.equal(calls, 0)
        advance(1300)
        local restarted = Worker.new(Ledger.new(adapter, clock), restriction, nil, clock)
        t.expect.equal(restarted:processDue(123).state, "applied")
        t.expect.equal(restarted:processDue(123), nil)
        t.expect.equal(calls, 1)
    end)

    t.test("a worker that loses the external response requires reconciliation", function()
        local ledger, advance, _, _, clock = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        local calls = 0
        local worker = Worker.new(ledger, { apply = function()
            calls += 1
            error("fixture external response lost")
        end }, nil, clock)
        t.expect.equal(worker:processDue(123).state, "uncertain")
        local _, failure = worker:processDue(123)
        t.expect.equal(failure, "reconciliation_required")
        t.expect.equal(calls, 1)
    end)

    t.test("a lost database response after external success does not cause duplicate application", function()
        local ledger, advance, store, _, clock = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        local calls = 0
        local worker = Worker.new(ledger, { apply = function()
            calls += 1
            store.loseResponse = true
            return "applied"
        end }, nil, clock)
        local _, failure = worker:processDue(123)
        t.expect.equal(failure, "store_unavailable")
        store.loseResponse = false
        t.expect.equal(ledger:read(123).cases.a.state, "applied")
        t.expect.equal(worker:processDue(123), nil)
        t.expect.equal(calls, 1)
    end)

    t.test("a storage failure leaves the external restriction adapter untouched", function()
        local ledger, advance, store, _, clock = setup()
        ledger:confirm(123, incident("a"))
        advance(1300)
        store.reject = true
        local calls = 0
        local worker = Worker.new(ledger, { apply = function()
            calls += 1
            return "applied"
        end }, nil, clock)
        local _, failure = worker:processDue(123)
        t.expect.equal(failure, "store_unavailable")
        t.expect.equal(calls, 0)
    end)

    t.test("an unauthorized administrator cannot write a case record", function()
        local ledger, _, store = setup()
        local admin = Admin.new(ledger, function() return false end)
        local _, reason = admin:run(88, "pardon", "batch", {123})
        t.expect.equal(reason, "forbidden")
        t.expect.equal(store.callbacks, 0)
    end)

    t.test("selected pardon and reset stay independent and are idempotent", function()
        local ledger = setup()
        ledger:confirm(123, incident("a"))
        ledger:confirm(124, incident("a"))
        local admin = Admin.new(ledger, function(id) return id == 88 end)
        local results = admin:run(88, "pardon", "pardon-batch", {123,123,124})
        t.expect.equal(#results, 2)
        t.expect.equal(results[1].status, "recorded")
        t.expect.equal(results[2].status, "recorded")
        t.expect.equal(ledger:read(123).cases.a.state, "pardoned")
        t.expect.equal(ledger:read(124).strikes, 1)
        admin:run(88, "reset", "reset-batch", {123})
        ledger:confirm(123, incident("b"))
        admin:run(88, "reset", "reset-batch", {123})
        t.expect.equal(ledger:read(123).strikes, 1)
        t.expect.equal(ledger:read(124).strikes, 1)
    end)

    t.test("a malformed administrative batch changes no user's record", function()
        local ledger, _, store = setup()
        local admin = Admin.new(ledger, function() return true end)
        local _, reason = admin:run(88, "pardon", "batch", {123,0})
        t.expect.equal(reason, "invalid_batch")
        t.expect.equal(store.callbacks, 0)
    end)

    t.test("a repeated operation ID does not change the recorded moderator", function()
        local ledger = setup()
        ledger:confirm(123, incident("a"))
        ledger:resetCounter(123, "op", 88)
        local _, failure = ledger:resetCounter(123, "op", 89)
        t.expect.equal(failure, "operation_conflict")
        t.expect.equal(ledger:read(123).admin.op.by, 88)
    end)

    t.test("a confirmed summary survives a new ledger instance", function()
        local ledger, _, _, adapter, clock = setup()
        local event = incident("summary")
        ledger:confirm(123, event)
        event.summary = "changed outside the database"
        local restarted = Ledger.new(adapter, clock)
        t.expect.equal(restarted:read(123).cases.summary.summary, "Synthetic verified event")
        local _, failure = ledger:confirm(123, event)
        t.expect.equal(failure, "incident_conflict")
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("a missing or oversized evidence summary does not confirm a case", function()
        local ledger = setup()
        local event = incident("summary")
        event.summary = nil
        local _, failure = ledger:confirm(123, event)
        t.expect.equal(failure, "incident_invalid")
        event.summary = string.rep("a", 301)
        local _, oversized = ledger:confirm(123, event)
        t.expect.equal(oversized, "incident_invalid")
        t.expect.equal(ledger:read(123).strikes, 0)
    end)

    t.test("a case without a server evidence reference is rejected", function()
        local ledger = setup()
        local invalid = incident("no-evidence")
        invalid.evidenceRef = nil
        local case, reason = ledger:confirm(123, invalid)
        t.expect.equal(case, nil)
        t.expect.equal(reason, "incident_invalid")
        t.expect.equal(ledger:read(123).strikes, 0)
    end)
end