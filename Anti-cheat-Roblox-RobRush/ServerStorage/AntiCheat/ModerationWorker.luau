local HttpService = game:GetService("HttpService")
local ModerationWorker = {}
ModerationWorker.__index = ModerationWorker




function ModerationWorker.new(ledger, adapter, makeToken, clock)
    assert(ledger and adapter and type(adapter.apply) == "function")
    assert(makeToken == nil or type(makeToken) == "function")
    return setmetatable({
        ledger = ledger,
        adapter = adapter,
        makeToken = makeToken or function() return HttpService:GenerateGUID(false) end,
        clock = clock or os.time,
        busy = {},
    }, ModerationWorker)
end

function ModerationWorker:_process(userId, record)
    if not record then
        local failure
        record, failure = self.ledger:read(userId, true)
        if failure then return nil, failure end
    end
    local now = self.clock()
    local hasDue = false
    local blocked, leaseExpired
    for _, case in pairs(record.cases) do
        if case.state == "applying" and case.leaseUntil <= now then
            leaseExpired = true
        elseif case.state == "uncertain" or case.state == "blocked" then
            blocked = "reconciliation_required"
        elseif case.pardonRequested and case.state ~= "pardoned" then
            blocked = blocked or "pardon_pending"
        end
        if case.state == "applying" or (case.state == "pending" and case.dueAt <= now) then
            hasDue = true
        end
    end
    if blocked and not leaseExpired then return nil, blocked end
    if not hasDue then return nil, "no_due_case" end

    local token = self.makeToken()
    local case, claimFailure = self.ledger:claimDue(userId, token, 60)
    if not case then return nil, claimFailure end
    local function canSend()
        local current = self.ledger:read(userId, true)
        local activeCase = current and current.cases[case.id]
        return activeCase ~= nil and activeCase.state == "applying" and activeCase.applyToken == token
            and activeCase.leaseUntil > self.clock() and not activeCase.pardonRequested and not current.pardonAttempt
    end
    local ok, outcome, appliedAt = pcall(self.adapter.apply, self.adapter, userId, case, canSend)
    if not ok or (outcome ~= "applied" and outcome ~= "not_sent" and outcome ~= "uncertain"
        and outcome ~= "blocked" and outcome ~= "covered") then
        outcome, appliedAt = "uncertain", nil
    end



    local completed, finishFailure = self.ledger:finishApply(userId, case.id, token, outcome, appliedAt)
    if finishFailure then return nil, finishFailure end
    return completed
end

function ModerationWorker:processDue(userId, record)
    if type(userId) ~= "number" or userId <= 0 or userId >= math.huge or userId % 1 ~= 0 then
        return nil, "invalid_user"
    end
    if self.busy[userId] then return nil, "worker_busy" end
    self.busy[userId] = true
    local ok, case, failure = pcall(self._process, self, userId, record)
    self.busy[userId] = nil
    if not ok then return nil, "worker_failed" end
    return case, failure
end

function ModerationWorker:reconcileCase(userId, caseId)
    if type(self.adapter.reconcile) ~= "function" then return nil, "reconciliation_unavailable" end
    local record, failure = self.ledger:read(userId, true)
    if not record then return nil, failure end
    local case = record.cases[caseId]
    if not case or case.state ~= "uncertain" then return nil, "no_uncertain_case" end
    local ok, outcome, detail = pcall(self.adapter.reconcile, self.adapter, userId, case)
    if not ok then return nil, "reconciliation_failed" end
    if outcome ~= "applied" and outcome ~= "covered" then return nil, detail or "awaiting_history" end


    return self.ledger:finishApply(userId, case.id, case.applyToken, outcome, detail)
end

function ModerationWorker:pardonUser(userId, operationId, moderatorId, permitted)
    if type(self.adapter.pardon) ~= "function" or type(self.adapter.verifyPardon) ~= "function" then
        return nil, "pardon_adapter_unavailable"
    end
    local token = self.makeToken()
    local record, decision = self.ledger:reservePardon(userId, operationId, moderatorId, token)
    if not record then return nil, decision end
    if decision == "cleared" then return "cleared" end
    if decision == "verify" then
        local ok, verified, failure = pcall(self.adapter.verifyPardon, self.adapter, userId, record)
        if not ok then return nil, "pardon_verification_failed" end
        if verified ~= "cleared" then return nil, failure or "awaiting_history" end
        return self.ledger:finishPardonAttempt(userId, record.pardonAttempt.token, "cleared")
    end
    local function canSend()
        local current = self.ledger:read(userId, true)
        local attempt = current and current.pardonAttempt
        return attempt ~= nil and attempt.token == token and attempt.state == "sending"
            and attempt.leaseUntil > self.clock() and (not permitted or permitted())
    end
    local ok, outcome = pcall(self.adapter.pardon, self.adapter, userId, record, canSend)
    if not ok or (outcome ~= "cleared" and outcome ~= "not_sent" and outcome ~= "uncertain" and outcome ~= "conflict") then
        outcome = "uncertain"
    end
    return self.ledger:finishPardonAttempt(userId, token, outcome)
end

return ModerationWorker
