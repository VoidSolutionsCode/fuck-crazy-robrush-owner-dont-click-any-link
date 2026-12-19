local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")

local ModerationScheduler = {}
ModerationScheduler.__index = ModerationScheduler

local function validUserId(userId)
    return type(userId) == "number" and userId > 0 and userId < math.huge and userId % 1 == 0
end

local function validTime(now)
    return type(now) == "number" and now >= 0 and now < math.huge
end

local function requestBudget(operation)
    local request = Enum.DataStoreRequestType
    if operation == "scan" then
        return DataStoreService:GetRequestBudgetForRequestType(request.StandardList) >= 1
    end
    local reads = if operation == "apply" then 3 else 1
    local writes = if operation == "apply" then 2 else 1
    return DataStoreService:GetRequestBudgetForRequestType(request.StandardRead) >= reads
        and (operation == "read" or DataStoreService:GetRequestBudgetForRequestType(request.StandardWrite) >= writes)
end

local function timing(options, name, fallback)
    local value = options[name] or fallback
    assert(validTime(value) and value > 0, "Invalid " .. name)
    return value
end



function ModerationScheduler.new(ledger, worker, store, options)
    options = options or {}
    local limit = timing(options, "queueLimit", 256)
    local batch = timing(options, "batchSize", 8)
    local page = options.recoveryPageSize
    assert(limit % 1 == 0 and limit <= 10000)
    assert(batch % 1 == 0 and batch <= limit)
    assert(not page or (page <= limit and page % 1 == 0 and page >= 1 and page <= 100))
    local retry = timing(options, "retrySeconds", 5)
    local scanCycle = timing(options, "recoveryCycleSeconds", 300)
    return setmetatable({
        ledger = ledger, worker = worker, budget = options.budget or requestBudget,
        clock = options.clock or os.time,
        queue = {}, queued = 0, queueLimit = limit, batchSize = batch,
        retrySeconds = retry, retryLimit = math.max(retry, timing(options, "retryLimitSeconds", 60)),
        tickSeconds = timing(options, "tickSeconds", 5),
        scans = if page then store:newRecoveryScan(page) else nil,
        pageSize = page, recoveryCycleSeconds = scanCycle, nextScan = 0,
        stats = { checks = 0, retries = 0, applied = 0, review = 0, saturated = 0, scanPages = 0, failures = 0, deferredBudget = 0 },
    }, ModerationScheduler)
end

function ModerationScheduler:_schedule(userId, at, failures)
    local existing = self.queue[userId]
    if existing then
        if at < existing.at then existing.at = at end
        return true
    end
    if self.queued >= self.queueLimit then
        self.stats.saturated += 1
        return false
    end
    self.queue[userId] = { at = at, failures = failures or 0 }
    self.queued += 1
    return true
end

function ModerationScheduler:_retry(userId, now, failures)
    self.stats.retries += 1
    return self:_schedule(userId, now + math.min(self.retryLimit, self.retrySeconds * 2 ^ math.min(failures, 10)), failures + 1)
end



local function inspect(record, now)
    local pendingAt, leaseAt
    local restricted, review = false, false
    for _, case in pairs(record.cases) do
        if case.state == "applying" then
            leaseAt = math.min(leaseAt or math.huge, case.leaseUntil)
        elseif case.state == "uncertain" or case.state == "blocked" or (case.state == "applied" and case.pardonRequested) then
            review = true
        elseif case.state == "pending" then
            pendingAt = math.min(pendingAt or math.huge, case.dueAt)
        elseif case.state == "applied" and (case.duration == -1 or now < case.appliedAt + case.duration) then
            restricted = true
        end
    end
    if leaseAt then
        return "pending", leaseAt
    elseif review then
        return "review", nil
    elseif restricted then
        return "restricted", pendingAt
    elseif pendingAt and pendingAt <= now then
        return "pending", pendingAt
    end
    return "ready", pendingAt
end

function ModerationScheduler:confirm(userId, incident)
    if not validUserId(userId) then return nil, "invalid_user" end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    if not self.budget("confirm") then
        self.stats.deferredBudget += 1
        return nil, "budget_unavailable"
    end
    local case, failure = self.ledger:confirm(userId, incident)
    if case and case.state == "pending" then
        self:_schedule(userId, case.dueAt)
    elseif failure == "store_unavailable" then

        self:_retry(userId, now, 0)
    end
    return case, failure
end

function ModerationScheduler:queueCheck(userId)
    if not validUserId(userId) then return false, "invalid_user" end
    local now = self.clock()
    if not validTime(now) then return false, "clock_invalid" end
    if not self:_schedule(userId, now) then return false, "queue_full" end
    return true
end

function ModerationScheduler:checkAdmission(userId)
    if not validUserId(userId) then return "unavailable", "invalid_user" end
    local now = self.clock()
    if not validTime(now) then return "unavailable", "clock_invalid" end
    if not self.budget("read") then
        self.stats.deferredBudget += 1
        self:_retry(userId, now, 0)
        return "unavailable", "budget_unavailable"
    end
    local record, failure = self.ledger:read(userId, true)
    if not record then
        self:_retry(userId, now, 0)
        return "unavailable", failure
    end
    now = self.clock()
    if not validTime(now) then return "unavailable", "clock_invalid" end
    local decision, at = inspect(record, now)
    if at then self:_schedule(userId, math.max(now, at)) end
    return decision
end

function ModerationScheduler:_step(userId, now, failures)
    if not self.budget("read") then
        self.stats.deferredBudget += 1
        self:_retry(userId, now, failures)
        return
    end
    local record = self.ledger:read(userId, true)
    if not record then
        self:_retry(userId, now, failures)
        return
    end
    self.stats.checks += 1
    local current = self.clock()
    if not validTime(current) then
        self:_retry(userId, now, failures)
        return
    end
    now = current
    local decision, at = inspect(record, now)
    if decision == "review" then self.stats.review += 1 end
    if not at then return end
    if at > now then
        self:_schedule(userId, at)
        return
    end
    if not self.budget("apply") then
        self.stats.deferredBudget += 1
        self:_retry(userId, now, failures)
        return
    end
    local case, reason = self.worker:processDue(userId, record)
    if case and case.state == "applied" then
        self.stats.applied += 1
        self:_schedule(userId, now + self.retrySeconds)
    elseif case and (case.state == "uncertain" or case.state == "blocked") then
        self.stats.review += 1
    elseif case and case.state == "covered" then
        self:_schedule(userId, now + self.retrySeconds)
    elseif reason == "reconciliation_required" or reason == "pardon_pending" then
        self.stats.review += 1
    elseif reason ~= "no_due_case" then
        self:_retry(userId, now, failures)
    end
end

function ModerationScheduler:_recover(now)
    if not self.scans or now < self.nextScan or self.queued > self.queueLimit - self.pageSize then return end
    if not self.budget("scan") then
        self.stats.deferredBudget += 1
        return
    end
    local users, finished = self.scans()
    if not users then
        self.stats.failures += 1
        self.nextScan = now + self.retrySeconds
        return
    end
    self.stats.scanPages += 1
    self.nextScan = now + (if finished then self.recoveryCycleSeconds else self.tickSeconds)
    for _, userId in ipairs(users) do self:_schedule(userId, now) end
end

function ModerationScheduler:runDue()
    if self.runningBatch then return false, "batch_running" end
    local now = self.clock()
    if not validTime(now) then return false, "clock_invalid" end
    self.runningBatch = true
    local ok = pcall(function()
        self:_recover(now)


        local due = {}
        for userId, job in pairs(self.queue) do
            if job.at <= now then table.insert(due, {userId = userId, job = job}) end
        end
        table.sort(due, function(a, b)
            if a.job.at == b.job.at then return a.userId < b.userId end
            return a.job.at < b.job.at
        end)
        for index = 1, math.min(#due, self.batchSize) do
            local item = due[index]
            self.queue[item.userId] = nil
            self.queued -= 1
            if not pcall(self._step, self, item.userId, now, item.job.failures) then
                self.stats.failures += 1
                self:_retry(item.userId, now, item.job.failures)
            end
        end
    end)
    self.runningBatch = false
    if not ok then
        self.stats.failures += 1
        return false, "batch_failed"
    end
    return true
end

function ModerationScheduler:status()
    local result = table.clone(self.stats)
    result.queued = self.queued
    result.active = self.session ~= nil
    return result
end

function ModerationScheduler:start()
    if self.session then return end
    local session = {}
    self.session = session
    self.join = Players.PlayerAdded:Connect(function(player) self:queueCheck(player.UserId) end)
    for _, player in ipairs(Players:GetPlayers()) do self:queueCheck(player.UserId) end
    task.spawn(function()
        while self.session == session do
            self:runDue()
            task.wait(self.tickSeconds)
        end
    end)
end

function ModerationScheduler:stop()
    self.session = nil
    if self.join then self.join:Disconnect() self.join = nil end
end

return ModerationScheduler
