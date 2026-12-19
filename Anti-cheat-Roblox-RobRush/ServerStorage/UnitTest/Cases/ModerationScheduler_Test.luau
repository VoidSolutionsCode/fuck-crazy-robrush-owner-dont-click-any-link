local ac = game:GetService("ServerStorage").AntiCheat
local CaseStore = require(ac.CaseStore)
local Ledger = require(ac.ModerationLedger)
local Worker = require(ac.ModerationWorker)
local Scheduler = require(ac.ModerationScheduler)
local Init = require(ac.Init)

local function fakeDataStore()
    local data = {}
    local db = { keys = {}, freshReads = 0, failedReads = {}, updateCount = 0, scans = 0, lostWrites = {} }
    function db:GetAsync(key, options)
        if options and options.UseCache == false then self.freshReads += 1 end
        if self.failedReads[key] then error("fixture read failure") end
        if self.stale and not (options and options.UseCache == false) then return nil end
        return data[key]
    end
    function db:UpdateAsync(key, transform)
        self.updateCount += 1
        local nextValue = transform(data[key])
        if nextValue then
            if not data[key] then table.insert(self.keys, key) end
            data[key] = nextValue
        end
        if self.lostWrites[key] then error("fixture response lost") end
        return nextValue
    end
    function db:ListKeysAsync(prefix, pageSize, cursor, excludeDeleted)
        assert(prefix == "User_" and cursor == "" and excludeDeleted)
        self.scans += 1
        local offset, keys = 1, table.clone(self.keys)
        local pages = { IsFinished = #keys <= pageSize }
        function pages:GetCurrentPage()
            local slice = {}
            for index = offset, math.min(#keys, offset + pageSize - 1) do
                table.insert(slice, {KeyName = keys[index]})
            end
            return slice
        end
        function pages:AdvanceToNextPageAsync()
            offset += pageSize
            self.IsFinished = offset + pageSize - 1 >= #keys
        end
        return pages
    end
    return db
end

local function incident(id)
    return {id = id or "case", rule = "fixture", version = "1", evidenceRef = "fixture-verified", summary = "Fixture only"}
end

local function setup(options)
    local now, serial = 1000, 0
    local db, outcomes, seen = fakeDataStore(), {}, {}
    local function clock() return now end
    local function token() serial += 1 return "token-" .. serial end
    local adapter = { apply = function(_, userId, case)
        table.insert(seen, {userId = userId, id = case.id, dueAt = case.dueAt, now = now})
        return outcomes[userId] or "applied"
    end }
    local function server(overrides)
        local store = CaseStore.new(db)
        local ledger = Ledger.new(store, clock)
        local worker = Worker.new(ledger, adapter, token, clock)
        local config = {clock = clock, budget = function() return true end}
        for key, value in pairs(overrides or options or {}) do config[key] = value end
        return Scheduler.new(ledger, worker, store, config), ledger, store
    end
    return {server = server, db = db, seen = seen, outcomes = outcomes, at = function(value) now = value end}
end

return function(t)
    t.test("scheduled confirmation waits exactly five minutes and executes once", function()
        local fixture = setup()
        local job, ledger = fixture.server()
        t.expect.equal(job:confirm(123, incident()).dueAt, 1300)
        fixture.at(1299)
        job:runDue()
        t.expect.equal(#fixture.seen, 0)
        fixture.at(1300)
        job:runDue()
        t.expect.equal(#fixture.seen, 1)
        t.expect.equal(fixture.seen[1].now, 1300)
        t.expect.equal(ledger:read(123).cases.case.state, "applied")
        fixture.at(1350)
        job:runDue()
        t.expect.equal(#fixture.seen, 1)
    end)

    t.test("reentry on a fresh server recovers an overdue case with an uncached read", function()
        local fixture = setup()
        local one = fixture.server()
        one:confirm(123, incident())
        fixture.db.stale = true
        local two = fixture.server()
        fixture.at(1301)
        t.expect.equal(two:checkAdmission(123), "pending")
        two:runDue()
        t.expect.equal(#fixture.seen, 1)
        t.expect.equal(two:checkAdmission(123), "restricted")
        t.expect.truthy(fixture.db.freshReads >= 3)
        one:runDue()
        t.expect.equal(#fixture.seen, 1)
    end)

    t.test("a valid future case still allows participation through the configured gate", function()
        local fixture = setup()
        local job = fixture.server()
        job:confirm(123, incident())
        t.expect.equal(job:checkAdmission(123), "ready")
        t.expect.equal(job:status().queued, 1)
    end)

    t.test("a recovery worker discovers offline work through successive durable pages", function()
        local fixture = setup()
        local first = fixture.server()
        first:confirm(123, incident())
        first:confirm(124, incident())
        fixture.at(1300)
        local recovery = fixture.server({recoveryPageSize = 1, tickSeconds = 1})
        recovery:runDue()
        t.expect.equal(#fixture.seen, 1)
        t.expect.equal(fixture.seen[1].userId, 123)
        t.expect.equal(fixture.db.scans, 1)
        fixture.at(1301)
        recovery:runDue()
        t.expect.equal(#fixture.seen, 2)
        t.expect.equal(fixture.seen[2].userId, 124)
        t.expect.equal(recovery:status().scanPages, 2)
    end)

    t.test("durable scanning accepts only canonical user keys", function()
        local fixture = setup()
        local _, _, store = fixture.server()
        fixture.db.keys = {"Settings", "User_0", "User_001", "User_123", "User_123_other"}
        local scan = store:newRecoveryScan(10)
        local users, finished = scan()
        t.expect.deepEqual(users, {123})
        t.expect.truthy(finished)
    end)

    t.test("store read failure delays retry without kicking or creating a restriction", function()
        local fixture = setup()
        local job = fixture.server()
        job:confirm(123, incident())
        fixture.at(1300)
        fixture.db.failedReads.User_123 = true
        job:runDue()
        t.expect.equal(job:checkAdmission(123), "unavailable")
        t.expect.equal(#fixture.seen, 0)
        fixture.db.failedReads.User_123 = false
        fixture.at(1304)
        job:runDue()
        t.expect.equal(#fixture.seen, 0)
        fixture.at(1305)
        job:runDue()
        t.expect.equal(fixture.seen[1].dueAt, 1300)
    end)

    t.test("admission treats a case as due if the deadline passes during the read", function()
        local fixture = setup()
        local job = fixture.server()
        job:confirm(123, incident())
        local read = fixture.db.GetAsync
        function fixture.db:GetAsync(...)
            fixture.at(1301)
            return read(self, ...)
        end
        fixture.at(1299)
        t.expect.equal(job:checkAdmission(123), "pending")
    end)

    t.test("write budget defer preserves the case and avoids external work", function()
        local fixture = setup()
        local canApply = false
        local job = fixture.server({budget = function(operation) return operation ~= "apply" or canApply end})
        job:confirm(123, incident())
        fixture.at(1300)
        local writes = fixture.db.updateCount
        job:runDue()
        t.expect.equal(#fixture.seen, 0)
        t.expect.equal(fixture.db.updateCount, writes)
        t.expect.equal(job:status().deferredBudget, 1)
        canApply = true
        fixture.at(1305)
        job:runDue()
        t.expect.equal(#fixture.seen, 1)
    end)

    t.test("an unconfirmed case is not created during an exhausted write budget", function()
        local fixture = setup()
        local job = fixture.server({budget = function(operation) return operation ~= "confirm" end})
        local case, reason = job:confirm(123, incident())
        t.expect.equal(case, nil)
        t.expect.equal(reason, "budget_unavailable")
        t.expect.equal(fixture.db.updateCount, 0)
        t.expect.equal(job:status().queued, 0)
    end)

    t.test("a lost confirmation response is recovered using the committed deadline", function()
        local fixture = setup()
        local job = fixture.server()
        fixture.db.lostWrites.User_123 = true
        local case, reason = job:confirm(123, incident())
        t.expect.equal(case, nil)
        t.expect.equal(reason, "store_unavailable")
        fixture.db.lostWrites.User_123 = false
        fixture.at(1005)
        job:runDue()
        t.expect.equal(#fixture.seen, 0)
        fixture.at(1300)
        job:runDue()
        t.expect.equal(#fixture.seen, 1)
        t.expect.equal(fixture.seen[1].dueAt, 1300)
    end)

    t.test("an ambiguous result requires review and cannot resend on a new worker", function()
        local fixture = setup()
        local first = fixture.server()
        first:confirm(123, incident())
        fixture.outcomes[123] = "uncertain"
        fixture.at(1300)
        first:runDue()
        local second = fixture.server({recoveryPageSize = 5})
        t.expect.equal(second:checkAdmission(123), "review")
        second:runDue()
        t.expect.equal(#fixture.seen, 1)
    end)

    t.test("an expired lease goes to review even when a pardon is pending", function()
        local fixture = setup()
        local job, ledger = fixture.server()
        job:confirm(123, incident())
        fixture.at(1300)
        t.expect.truthy(ledger:claimDue(123, "departed-server", 20))
        t.expect.truthy(ledger:requestPardon(123, "operation", 88))
        fixture.at(1321)
        t.expect.equal(job:checkAdmission(123), "pending")
        job:runDue()
        t.expect.equal(ledger:read(123).cases.case.state, "uncertain")
        t.expect.equal(job:checkAdmission(123), "review")
        t.expect.equal(#fixture.seen, 0)
    end)

    t.test("temporary sanctions expire without resetting historical strikes", function()
        local fixture = setup()
        local job, ledger = fixture.server()
        job:confirm(123, incident())
        fixture.at(1300)
        job:runDue()
        fixture.at(1300 + 86400)
        t.expect.equal(job:checkAdmission(123), "ready")
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("pending pardon cancels scheduled punishment", function()
        local fixture = setup()
        local job, ledger = fixture.server()
        job:confirm(123, incident())
        ledger:requestPardon(123, "operation", 88)
        fixture.at(1300)
        job:runDue()
        t.expect.equal(#fixture.seen, 0)
        t.expect.equal(job:checkAdmission(123), "ready")
        t.expect.equal(ledger:read(123).strikes, 1)
    end)

    t.test("a failing account does not block the other account in the same batch", function()
        local fixture = setup()
        local job = fixture.server()
        job:confirm(123, incident())
        job:confirm(124, incident())
        fixture.db.failedReads.User_123 = true
        fixture.at(1300)
        job:runDue()
        t.expect.equal(#fixture.seen, 1)
        t.expect.equal(fixture.seen[1].userId, 124)
    end)

    t.test("queue saturation preserves the persisted record for later recovery", function()
        local fixture = setup({queueLimit = 1, batchSize = 1})
        local job, ledger = fixture.server()
        job:confirm(123, incident())
        local second = job:confirm(124, incident())
        t.expect.equal(second.dueAt, 1300)
        t.expect.equal(job:status().saturated, 1)
        t.expect.equal(ledger:read(124).cases.case.state, "pending")
        fixture.at(1300)
        local restarted = fixture.server({recoveryPageSize = 2})
        restarted:runDue()
        t.expect.equal(#fixture.seen, 2)
    end)

    t.test("moderation scheduling is opt-in during initialization", function()
        local fake = fakeDataStore()
        t.expect.equal(Init.new({caseDataStore = fake}).moderationScheduler, nil)
        local config = {caseDataStore = fake, restrictionAdapter = {apply = function() return "applied" end},
            moderationScheduling = {clock = function() return 1000 end, budget = function() return true end}}
        local runtime = Init.new(config)
        t.expect.falsy(runtime.moderationScheduler:status().active)
        t.expect.equal(runtime.moderationScheduler:confirm(123, incident()).dueAt, 1300)
    end)
end
