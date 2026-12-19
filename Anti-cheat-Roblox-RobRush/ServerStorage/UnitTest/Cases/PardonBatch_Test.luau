local ac = game:GetService("ServerStorage").AntiCheat
local CaseStore = require(ac.CaseStore)
local Ledger = require(ac.ModerationLedger)
local Worker = require(ac.ModerationWorker)
local Batch = require(ac.PardonBatch)

local function setup(options)
    local now, serial = 1000, 0
    local function token() serial += 1 return "token-" .. serial end
    local function clock() return now end
    local function fakeStore()
        local db = { rows = {}, writes = 0 }
        function db:GetAsync(key) return self.rows[key] end
        function db:UpdateAsync(key, transform)
            local result = transform(self.rows[key])
            if result then
                self.writes += 1
                if self.rejectCheckpoint and result.token == nil and (result.pages or 0) > 0 then
                    error("fixture checkpoint lost")
                end
                self.rows[key] = result
            end
            return result
        end
        return db
    end
    local cases, jobs = fakeStore(), fakeStore()
    function cases:ListKeysAsync(prefix, size, cursor, excludeDeleted)
        assert(prefix == "User_" and excludeDeleted)
        local keys = {}
        for key in pairs(self.rows) do if key > cursor then table.insert(keys, key) end end
        table.sort(keys)
        local rows = {}
        for index = 1, math.min(#keys, size) do table.insert(rows, {KeyName = keys[index]}) end
        if self.onList then self.onList(cursor, rows) end
        local finished = #keys <= size
        return { IsFinished = finished,
            Cursor = if finished then "" elseif self.badCursor then cursor else rows[#rows].KeyName,
            GetCurrentPage = function() return rows end }
    end
    local mode = { authorized = true, uncertain = false, confirmedUnban = false }
    local calls = {}
    local adapter = {}
    function adapter:apply()
        return "applied"
    end
    function adapter:pardon(userId, _, canSend)
        if not canSend() then return "not_sent" end
        table.insert(calls, userId)
        return if mode.uncertain then "uncertain" else "cleared"
    end
    function adapter:verifyPardon()
        if mode.confirmedUnban then return "cleared" end
        return nil, "awaiting_history"
    end
    local function authorize(id, action)
        return (id == 88 or id == 89) and action == "pardon_all" and mode.authorized
    end
    local function server()
        local store = CaseStore.new(cases)
        local ledger = Ledger.new(store, clock)
        local worker = Worker.new(ledger, adapter, token, clock)
        local batch = Batch.new(jobs, store, ledger, worker, authorize, {
            clock = clock, makeToken = token, pageSize = options and options.pageSize or 2,
            budget = function(kind) return not mode.low or kind ~= "account" end,
        })
        return batch, ledger, worker
    end
    return {server=server, calls=calls, mode=mode, at=function(value) now=value end, cases=cases,jobs=jobs}
end

local function confirm(ledger, userId, id)
    local case, reason = ledger:confirm(userId, {id=id or "case",rule="fixture",version="1",
        evidenceRef="fixture",summary="Private fixture"})
    assert(case, reason)
    return case
end

return function(t)
    t.test("a bulk pardon requires a distinct staff permission before touching storage", function()
        local f = setup()
        local job = f.server()
        local denied, reason = job:create(123, "all")
        t.expect.equal(denied, nil)
        t.expect.equal(reason, "forbidden")
        t.expect.equal(f.jobs.writes, 0)
        t.expect.equal(f.cases.writes, 0)
    end)

    t.test("a fixed cutoff leaves same-second and newer infractions outside the bulk pardon", function()
        local f = setup({pageSize=8})
        local job, ledger = f.server()
        confirm(ledger, 123, "old")
        f.at(1001)
        t.expect.equal(job:create(88, "all").cutoff, 1001)
        confirm(ledger, 123, "same")
        f.at(1002)
        confirm(ledger, 124, "new")
        local result = job:runPage(88, "all")
        t.expect.equal(result.state, "complete")
        t.expect.equal(result.cleared, 1)
        t.expect.equal(result.skipped, 1)
        local record = ledger:read(123)
        t.expect.equal(record.cases.old.state, "pardoned")
        t.expect.equal(record.cases.same.state, "pending")
        t.expect.equal(record.strikes, 2)
        t.expect.equal(ledger:read(124).cases.new.state, "pending")
        t.expect.equal(#f.calls, 0)
    end)

    t.test("another worker resumes the next persisted cursor across pages", function()
        local f = setup({pageSize=1})
        local first, ledger = f.server()
        confirm(ledger, 123)
        confirm(ledger, 124)
        f.at(1001)
        first:create(88, "all")
        t.expect.equal(first:runPage(88, "all").pages, 1)
        local second = f.server()
        local result = second:runPage(88, "all")
        t.expect.equal(result.pages, 2)
        t.expect.equal(result.cleared, 2)
        t.expect.equal(result.state, "complete")
        t.expect.equal(result.pageResults[1].userId, 124)
        t.expect.equal(f.jobs.rows.Pardon_all.users, nil)
    end)

    t.test("a lost page checkpoint cannot replay a completed external unban", function()
        local f = setup()
        local first, ledger, worker = f.server()
        confirm(ledger, 123)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        first:create(88, "all")
        f.jobs.rejectCheckpoint = true
        local result, failure = first:runPage(88, "all")
        t.expect.equal(result, nil)
        t.expect.equal(failure, "job_store_unavailable")
        t.expect.equal(#f.calls, 1)
        t.expect.equal(ledger:read(123).cases.case.state, "pardoned")
        f.at(1482)
        f.jobs.rejectCheckpoint = false
        local second = f.server()
        t.expect.equal(second:runPage(88, "all").state, "complete")
        t.expect.equal(#f.calls, 1)
    end)

    t.test("an in-flight page lease admits a single worker", function()
        local f = setup()
        local first, ledger = f.server()
        local second = f.server()
        confirm(ledger, 123)
        f.at(1001)
        first:create(88, "all")
        f.cases.onList = function()
            local _, status = second:runPage(88, "all")
            t.expect.equal(status, "page_in_progress")
        end
        t.expect.equal(first:runPage(88, "all").cleared, 1)
    end)

    t.test("bulk retry resolves review entries without widening the cutoff or resending", function()
        local f = setup()
        local first, ledger, worker = f.server()
        confirm(ledger, 123, "old")
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        first:create(88, "all")
        f.mode.uncertain = true
        local before = first:runPage(88, "all")
        t.expect.equal(before.state, "review")
        t.expect.equal(before.review, 1)
        t.expect.equal(#f.calls, 1)
        f.at(1400)
        confirm(ledger, 123, "new")
        f.mode.confirmedUnban = true
        local second = f.server()
        t.expect.equal(second:retry(88, "all").cutoff, 1301)
        local after = second:runPage(88, "all")
        t.expect.equal(after.state, "complete")
        t.expect.equal(after.pass, 2)
        t.expect.equal(after.cleared, 1)
        t.expect.equal(#f.calls, 1)
        t.expect.equal(ledger:read(123).cases.new.state, "pending")
    end)

    t.test("revoked permission stops before the account records are changed", function()
        local f = setup()
        local job, ledger = f.server()
        confirm(ledger, 123)
        f.at(1001)
        job:create(88, "all")
        f.cases.onList = function() f.mode.authorized = false end
        local _, reason = job:runPage(88, "all")
        t.expect.equal(reason, "forbidden")
        t.expect.equal(ledger:read(123).cases.case.state, "pending")
    end)

    t.test("a malformed or nonadvancing cursor never commits progress", function()
        local f = setup({pageSize=1})
        local job, ledger = f.server()
        confirm(ledger, 123)
        confirm(ledger, 124)
        f.at(1001)
        job:create(88, "all")
        f.cases.badCursor = true
        local _, reason = job:runPage(88, "all")
        t.expect.equal(reason, "scan_unavailable")
        t.expect.equal(job:status(88, "all").pages, 0)
        t.expect.equal(ledger:read(123).cases.case.state, "pending")
    end)

    t.test("a user key deleted after discovery is not recreated", function()
        local f = setup()
        local job, ledger = f.server()
        confirm(ledger, 123)
        f.at(1001)
        job:create(88, "all")
        f.cases.onList = function() f.cases.rows.User_123 = nil end
        local result = job:runPage(88, "all")
        t.expect.equal(result.state, "review")
        t.expect.equal(f.cases.rows.User_123, nil)
    end)

    t.test("a resumed page uses the persisted cutoff and original owner", function()
        local f = setup()
        local job = f.server()
        job:create(88, "all")
        f.at(2000)
        t.expect.equal(job:create(88, "all").cutoff, 1000)
        local _, reason = job:runPage(89, "all")
        t.expect.equal(reason, "job_conflict")
    end)

    t.test("an expired page must not change account state and can be resumed", function()
        local f = setup()
        local job, ledger = f.server()
        confirm(ledger, 123)
        f.at(1001)
        job:create(88, "all")
        f.cases.onList = function() f.at(1182) end
        local _, reason = job:runPage(88, "all")
        t.expect.equal(reason, "page_lease_expired")
        t.expect.equal(ledger:read(123).cases.case.state, "pending")
        f.cases.onList = nil
        t.expect.equal(job:runPage(88, "all").state, "complete")
    end)

    t.test("budget exhaustion leaves the page available for a later run", function()
        local f = setup()
        local job, ledger = f.server()
        confirm(ledger, 123)
        f.at(1001)
        job:create(88, "all")
        f.mode.low = true
        local _, reason = job:runPage(88, "all")
        t.expect.equal(reason, "budget_unavailable")
        t.expect.equal(job:status(88, "all").pages, 0)
        f.mode.low = false
        t.expect.equal(job:runPage(88, "all").cleared, 1)
    end)

    t.test("retrying a cleared selection ignores a newer in-flight restriction", function()
        local f = setup()
        local job, ledger, worker = f.server()
        confirm(ledger, 123, "old")
        f.at(1001)
        job:create(88, "all")
        job:runPage(88, "all")
        f.at(1002)
        confirm(ledger, 123, "new")
        f.at(1302)
        t.expect.equal(ledger:claimDue(123, "new-attempt", 60).state, "applying")
        t.expect.equal(worker:pardonUser(123, "bulk:all", 88), "cleared")
        t.expect.equal(ledger:read(123).cases.new.state, "applying")
        t.expect.equal(#f.calls, 0)
    end)

    t.test("a different pending pardon scope is not taken over", function()
        local f = setup()
        local job, ledger, worker = f.server()
        confirm(ledger, 123)
        f.at(1300)
        worker:processDue(123)
        ledger:requestPardon(123, "selected", 89)
        f.at(1301)
        job:create(88, "all")
        local result = job:runPage(88, "all")
        t.expect.equal(result.review, 1)
        t.expect.equal(ledger:read(123).cases.case.pardonOperationId, "selected")
        t.expect.equal(#f.calls, 0)
    end)
end
