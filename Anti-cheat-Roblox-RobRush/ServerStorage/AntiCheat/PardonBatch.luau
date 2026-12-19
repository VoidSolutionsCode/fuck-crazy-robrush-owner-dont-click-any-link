local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")

local PardonBatch = {}
PardonBatch.__index = PardonBatch

local function integer(value, min, max)
    return type(value) == "number" and value % 1 == 0 and value >= min and value <= max
end

local function validId(value)
    return type(value) == "string" and #value <= 36 and string.match(value, "^[%w_-]+$") ~= nil
end

local function validTime(value)
    return type(value) == "number" and value >= 0 and value < math.huge
end

local function requestBudget(kind)
    local types = Enum.DataStoreRequestType
    if kind == "scan" then return DataStoreService:GetRequestBudgetForRequestType(types.StandardList) >= 1 end
    local needed = if kind == "account" then 5 else 1
    return DataStoreService:GetRequestBudgetForRequestType(types.StandardRead) >= needed
        and (kind == "read" or DataStoreService:GetRequestBudgetForRequestType(types.StandardWrite) >= needed)
end

function PardonBatch.new(jobStore, caseStore, ledger, worker, authorize, options)
    options = options or {}
    local size = options.pageSize or 8
    assert(integer(size, 1, 50) and type(authorize) == "function")
    return setmetatable({
        jobStore = jobStore, caseStore = caseStore, ledger = ledger, worker = worker,
        authorize = authorize, pageSize = size, budget = options.budget or requestBudget,
        clock = options.clock or os.time,
        makeToken = options.makeToken or function() return HttpService:GenerateGUID(false) end,
    }, PardonBatch)
end

function PardonBatch:_authorized(moderatorId, id)
    if not integer(moderatorId, 1, 9007199254740991) or not validId(id) then
        return false, "invalid_operation"
    end
    local ok, allowed = pcall(self.authorize, moderatorId, "pardon_all")
    if not ok or allowed ~= true then return false, "forbidden" end
    return true
end

local batchStates = { running = true, review = true, complete = true }

local function validJob(job, id)
    return type(job) == "table" and job.schema == 1 and job.id == id
        and integer(job.by, 1, 9007199254740991) and validTime(job.cutoff) and integer(job.pageSize, 1, 50)
        and type(job.cursor) == "string" and batchStates[job.state] == true and integer(job.pass, 1, 1000000)
        and integer(job.pages, 0, 9007199254740991) and integer(job.cleared, 0, 9007199254740991)
        and integer(job.skipped, 0, 9007199254740991) and integer(job.review, 0, 9007199254740991)
        and (job.token == nil or (type(job.token) == "string" and validTime(job.leaseUntil)))
end

function PardonBatch:_update(id, transform)
    if not self.budget("write") then return nil, "budget_unavailable" end
    local reason
    local ok, result = pcall(function()
        return self.jobStore:UpdateAsync("Pardon_" .. id, function(previous, keyInfo)
            if previous and not validJob(previous, id) then
                reason = "job_invalid"
                return nil
            end
            local nextValue
            nextValue, reason = transform(previous and table.clone(previous))
            if not nextValue then return nil end
            return nextValue, {nextValue.by}, keyInfo and keyInfo:GetMetadata() or {}
        end)
    end)
    if not ok then return nil, "job_store_unavailable" end
    return result, reason
end

local function summary(job)
    return {
        id = job.id, cutoff = job.cutoff, state = job.state, pass = job.pass, pages = job.pages,
        cleared = job.cleared, skipped = job.skipped, review = job.review,
    }
end



function PardonBatch:create(moderatorId, id)
    local allowed, failure = self:_authorized(moderatorId, id)
    if not allowed then return nil, failure end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local job, reason = self:_update(id, function(previous)
        if previous then
            if previous.by ~= moderatorId then return nil, "job_conflict" end
            return previous
        end
        return {
            schema = 1, id = id, by = moderatorId, cutoff = now, pageSize = self.pageSize,
            cursor = "", state = "running", pass = 1, pages = 0, cleared = 0, skipped = 0, review = 0,
        }
    end)
    if not job then return nil, reason end
    return summary(job)
end

function PardonBatch:status(moderatorId, id)
    local allowed, failure = self:_authorized(moderatorId, id)
    if not allowed then return nil, failure end
    if not self.budget("read") then return nil, "budget_unavailable" end
    local ok, job = pcall(function()
        local options = Instance.new("DataStoreGetOptions")
        options.UseCache = false
        return self.jobStore:GetAsync("Pardon_" .. id, options)
    end)
    if not ok then return nil, "job_store_unavailable" end
    if not job then return nil, "job_missing" end
    if not validJob(job, id) then return nil, "job_invalid" end
    if job.by ~= moderatorId then return nil, "job_conflict" end
    return summary(job)
end

function PardonBatch:retry(moderatorId, id)
    local allowed, failure = self:_authorized(moderatorId, id)
    if not allowed then return nil, failure end
    local job, reason = self:_update(id, function(previous)
        if not previous then return nil, "job_missing" end
        if previous.by ~= moderatorId then return nil, "job_conflict" end
        if previous.state ~= "review" then return nil, "job_not_in_review" end
        previous.pass += 1
        previous.cursor, previous.state = "", "running"
        previous.pages, previous.cleared, previous.skipped, previous.review = 0, 0, 0, 0
        return previous
    end)
    if not job then return nil, reason end
    return summary(job)
end

function PardonBatch:_runAccount(userId, job)
    local operationId = "bulk:" .. job.id
    local record, reason = self.ledger:requestPardon(userId, operationId, job.by, job.cutoff)
    if not record then
        return (if reason == "out_of_scope" then "skipped" else "review"), reason
    end
    local outcome, failure = self.worker:pardonUser(userId, operationId, job.by, function()
        return self.clock() < job.leaseUntil and self:_authorized(job.by, job.id)
    end)
    return (if outcome == "cleared" then "cleared" else "review"), outcome or failure
end

function PardonBatch:runPage(moderatorId, id)
    local allowed, failure = self:_authorized(moderatorId, id)
    if not allowed then return nil, failure end
    if not self.budget("scan") then return nil, "budget_unavailable" end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local token = self.makeToken()
    local job, claim = self:_update(id, function(previous)
        if not previous then return nil, "job_missing" end
        if previous.by ~= moderatorId then return nil, "job_conflict" end
        if previous.state ~= "running" then return nil, "job_not_running" end
        if previous.token and previous.leaseUntil > now then return nil, "page_in_progress" end
        previous.token, previous.leaseUntil = token, now + 180
        return previous
    end)
    if not job then return nil, claim end

    local page, pageFailure = self.caseStore:readUserPage(job.cursor, job.pageSize)
    local outcomes = {cleared = 0, skipped = 0, review = 0}
    local pageResults = {}
    if page then
        local seen = {}
        for _, userId in ipairs(page.users) do
            if not seen[userId] then
                seen[userId] = true
                if self.clock() >= job.leaseUntil then return nil, "page_lease_expired" end
                if not self:_authorized(moderatorId, id) then return nil, "forbidden" end
                if not self.budget("account") then
                    pageFailure = "budget_unavailable"
                    break
                end
                local ok, outcome, detail = pcall(self._runAccount, self, userId, job)
                local key = if ok then outcome else "review"
                outcomes[key] += 1
                table.insert(pageResults, {userId = userId, status = key, detail = if ok then detail else "account_failed"})
            end
        end
    end

    local updated, finishFailure = self:_update(id, function(previous)
        if not previous or previous.token ~= token then return nil, "page_reservation_changed" end
        previous.token, previous.leaseUntil = nil, nil
        if not pageFailure then
            previous.cursor = page.cursor
            previous.pages += 1
            for name, count in pairs(outcomes) do previous[name] += count end
            if page.finished then previous.state = if previous.review > 0 then "review" else "complete" end
        end
        return previous
    end)
    if not updated then return nil, finishFailure end
    if pageFailure then return nil, pageFailure end
    local result = summary(updated)
    result.pageResults = pageResults
    return result
end

return PardonBatch
