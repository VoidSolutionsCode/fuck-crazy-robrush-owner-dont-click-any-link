local ac = game:GetService("ServerStorage").AntiCheat
local CaseStore = require(ac.CaseStore)
local Ledger = require(ac.ModerationLedger)
local Worker = require(ac.ModerationWorker)
local Admin = require(ac.ModerationAdmin)
local Restrictions = require(ac.RobloxRestrictions)

local function setup()
    local now, serial = 1000, 0
    local function clock() return now end
    local function token() serial += 1 return "attempt-" .. serial end
    local db = { rows = {} }
    function db:GetAsync(key) return self.rows[key] end
    function db:UpdateAsync(key, transform)
        local value = transform(self.rows[key])
        if value then self.rows[key] = value end
        return value
    end
    local gateway = { history = {}, bans = {}, pardons = {}, pageSize = 2 }
    function gateway:push(userId, ban, scope, duration, marker)
        local rows = self.history[userId] or {}
        self.history[userId] = rows
        table.insert(rows, {
            Ban = ban, PlaceId = scope, Duration = duration,
            StartTime = DateTime.fromUnixTimestamp(now):ToIsoDate(), PrivateReason = marker,
        })
    end
    function gateway:GetBanHistoryAsync(userId)
        if self.onHistory then self.onHistory() end
        if self.failHistory then error("fixture read error") end
        local rows = table.clone(self.history[userId] or {})
        local index = 1
        local limit = self.pageSize
        local pages = {IsFinished = #rows <= limit}
        function pages:GetCurrentPage()
            local page = {}
            for row = index, math.min(index+limit-1, #rows) do page[#page+1] = rows[row] end
            return page
        end
        function pages:AdvanceToNextPageAsync()
            index += limit
            self.IsFinished = index+limit-1 >= #rows
        end
        return pages
    end
    function gateway:BanAsync(config)
        self.bans[#self.bans+1] = config
        if not self.dropBan then self:push(config.UserIds[1], true, -1, config.Duration, config.PrivateReason) end
        if self.dropBan or self.loseBan then error("fixture lost ban result") end
    end
    function gateway:UnbanAsync(config)
        self.pardons[#self.pardons+1] = config
        if not self.dropPardon then self:push(config.UserIds[1], false, -1) end
        if self.dropPardon or self.losePardon then error("fixture lost pardon result") end
    end
    local config = {universeId = 444, namespace = "Pilot", displayReason = "Violação confirmada. Solicite revisão à moderação."}
    local store = CaseStore.new(db)
    local function server()
        local ledger = Ledger.new(store, clock)
        local adapter = Restrictions.new(config, gateway, clock)
        local worker = Worker.new(ledger, adapter, token, clock)
        local admin = Admin.new(ledger, function(by) return by == 88 end, worker)
        return ledger, worker, admin, adapter
    end
    return {gateway=gateway,config=config,server=server,at=function(value) now=value end, clock=clock}
end

local function confirm(ledger, id)
    return ledger:confirm(123, {id = id or "case", rule = "fixture", version = "1",
        evidenceRef = "private-evidence", summary = "Private details"})
end

return function(t)
    t.test("the official adapter uses account-only universe restrictions and a private attempt marker", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        local case = worker:processDue(123)
        local ban = f.gateway.bans[1]
        t.expect.equal(case.state, "applied")
        t.expect.equal(case.restrictionToken, "attempt-1")
        t.expect.deepEqual(ban.UserIds, {123})
        t.expect.equal(ban.Duration, 86400)
        t.expect.truthy(ban.ApplyToUniverse)
        t.expect.truthy(ban.ExcludeAltAccounts)
        t.expect.falsy(ban.ApplyDeviceBlock)
        t.expect.equal(ban.PrivateReason, "Pilot:apply:attempt-1")
    end)

    t.test("another scope does not substitute for the configured universe restriction", function()
        local f = setup()
        local ledger, worker = f.server()
        f.gateway:push(123, true, 32, -1, "Other place")
        confirm(ledger)
        f.at(1300)
        t.expect.equal(worker:processDue(123).state, "applied")
        t.expect.equal(#f.gateway.bans, 1)
    end)

    t.test("an active third-party restriction is preserved for staff review", function()
        local f = setup()
        local ledger, worker = f.server()
        f.gateway:push(123, true, -1, 90000, "Owner restriction")
        confirm(ledger)
        f.at(1300)
        t.expect.equal(worker:processDue(123).state, "blocked")
        t.expect.equal(#f.gateway.bans, 0)
        local _, failure = worker:processDue(123)
        t.expect.equal(failure, "reconciliation_required")
    end)

    t.test("a stronger own restriction is not replaced with a shorter duration", function()
        local f = setup()
        local ledger, worker = f.server()
        f.gateway:push(123, true, -1, -1, "Pilot:apply:previous-attempt")
        confirm(ledger)
        f.at(1300)
        t.expect.equal(worker:processDue(123).state, "covered")
        t.expect.equal(#f.gateway.bans, 0)
    end)

    t.test("the next stronger confirmed sanction can extend a prior own restriction", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger, "one")
        f.at(1300)
        worker:processDue(123)
        confirm(ledger, "two")
        f.at(1600)
        t.expect.equal(worker:processDue(123).state, "applied")
        t.expect.equal(f.gateway.bans[2].Duration, 604800)
    end)

    t.test("an unavailable history leaves the case pending without sending a ban", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        f.gateway.failHistory = true
        t.expect.equal(worker:processDue(123).state, "pending")
        t.expect.equal(#f.gateway.bans, 0)
    end)

    t.test("loss of the ban response reconciles exact history without another API call", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        f.gateway.loseBan = true
        t.expect.equal(worker:processDue(123).state, "uncertain")
        f.gateway:push(123, true, 55, -1, "Other place")
        f.at(1500)
        local _, _, admin = f.server()
        local closed = admin:reconcile(88, 123, "case")
        t.expect.equal(closed.state, "applied")
        t.expect.equal(closed.appliedAt, 1300)
        t.expect.equal(#f.gateway.bans, 1)
    end)

    t.test("missing history after an uncertain request never permits automatic resend", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        f.gateway.dropBan = true
        t.expect.equal(worker:processDue(123).state, "uncertain")
        local found, reason = admin:reconcile(88, 123, "case")
        t.expect.equal(found, nil)
        t.expect.equal(reason, "awaiting_history")
        t.expect.equal(worker:processDue(123), nil)
        t.expect.equal(#f.gateway.bans, 1)
    end)

    t.test("an expired reservation cannot send after a slow history read", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        f.gateway.onHistory = function() f.at(1361) end
        t.expect.equal(worker:processDue(123).state, "pending")
        t.expect.equal(#f.gateway.bans, 0)
    end)

    t.test("a pardon recorded during a history read prevents the pending platform call", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        f.gateway.onHistory = function() ledger:requestPardon(123, "during", 88) end
        t.expect.equal(worker:processDue(123).state, "pardoned")
        t.expect.equal(#f.gateway.bans, 0)
    end)

    t.test("pardon removes the selected managed restriction without resetting strikes", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        local results = admin:pardon(88, "pardon-one", {123, 123})
        t.expect.equal(#results, 1)
        t.expect.equal(results[1].status, "cleared")
        t.expect.deepEqual(f.gateway.pardons[1].UserIds, {123})
        t.expect.truthy(f.gateway.pardons[1].ApplyToUniverse)
        t.expect.equal(ledger:read(123).cases.case.state, "pardoned")
        t.expect.equal(ledger:read(123).strikes, 1)
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "cleared")
        t.expect.equal(#f.gateway.pardons, 1)
    end)

    t.test("pardon preserves a newer restriction from another administrator", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        f.gateway:push(123, true, -1, -1, "Owner restriction")
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "conflict")
        t.expect.equal(#f.gateway.pardons, 0)
        t.expect.equal(ledger:read(123).cases.case.state, "applied")
    end)

    t.test("loss of the unban response is verified without resending an unban", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        f.gateway.losePardon = true
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "uncertain")
        local _, _, replacement = f.server()
        t.expect.equal(replacement:pardon(88, "pardon-one", {123})[1].status, "cleared")
        t.expect.equal(ledger:read(123).pardonAttempt, nil)
        t.expect.equal(#f.gateway.pardons, 1)
    end)

    t.test("no confirmed unban event keeps an ambiguous pardon reserved", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        f.gateway.dropPardon = true
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "uncertain")
        f.at(1500)
        local _, _, replacement = f.server()
        t.expect.equal(replacement:pardon(88, "pardon-one", {123})[1].status, "awaiting_history")
        t.expect.equal(ledger:read(123).pardonAttempt.state, "uncertain")
        t.expect.equal(#f.gateway.pardons, 1)
    end)

    t.test("a different worker cannot send an unban while the durable claim is active", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        f.at(1301)
        ledger:requestPardon(123, "pardon-one", 88)
        local _, status = ledger:reservePardon(123, "pardon-one", 88, "first-server")
        t.expect.equal(status, "reserved")
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "pardon_in_progress")
        f.at(1362)
        t.expect.equal(admin:pardon(88, "pardon-one", {123})[1].status, "awaiting_history")
        t.expect.equal(#f.gateway.pardons, 0)
    end)

    t.test("a bulk pardon cannot remove a newer managed restriction outside its cutoff", function()
        local f = setup()
        local ledger, worker = f.server()
        confirm(ledger, "old")
        f.at(1300)
        worker:processDue(123)
        f.at(1302)
        confirm(ledger, "new")
        f.at(1602)
        worker:processDue(123)
        f.at(1603)
        t.expect.truthy(ledger:requestPardon(123, "bulk:cutoff", 88, 1301))
        t.expect.equal(worker:pardonUser(123, "bulk:cutoff", 88), "conflict")
        t.expect.equal(#f.gateway.pardons, 0)
        local record = ledger:read(123)
        t.expect.truthy(record.cases.old.pardonRequested)
        t.expect.equal(record.cases.new.pardonRequested, nil)
        t.expect.equal(record.cases.new.state, "applied")
    end)

    t.test("a completed reset leaves the platform restriction and its history intact", function()
        local f = setup()
        local ledger, worker, admin = f.server()
        confirm(ledger)
        f.at(1300)
        worker:processDue(123)
        admin:run(88, "reset", "reset-only", {123})
        t.expect.equal(ledger:read(123).cases.case.state, "applied")
        t.expect.equal(ledger:read(123).strikes, 0)
        t.expect.equal(#f.gateway.pardons, 0)
    end)

    t.test("unauthorized callers cannot reach pardon or reconciliation handlers", function()
        local f = setup()
        local _, _, admin = f.server()
        local operation, failure = admin:pardon(99, "pardon", {123})
        t.expect.equal(operation, nil)
        t.expect.equal(failure, "forbidden")
        local case, reason = admin:reconcile(99, 123, "case")
        t.expect.equal(case, nil)
        t.expect.equal(reason, "forbidden")
    end)

    t.test("truncated provider history cannot authorize a write", function()
        local f = setup()
        f.config.maxHistoryPages = 1
        f.gateway.pageSize = 1
        f.gateway:push(123, true, 54, 20, "other place")
        f.gateway:push(123, true, -1, -1, "Owner restriction")
        local ledger, worker = f.server()
        confirm(ledger)
        f.at(1300)
        t.expect.equal(worker:processDue(123).state, "pending")
        t.expect.equal(#f.gateway.bans, 0)
    end)

    t.test("native adapter is inert in Studio without a fake gateway", function()
        local f = setup()
        local adapter = Restrictions.new(f.config, nil, f.clock)
        local outcome = adapter:apply(123, {applyToken = "sample", duration = 100, dueAt = 1000}, function()
            error("native route should not reach the send callback")
        end)
        t.expect.equal(outcome, "not_sent")
    end)
end
