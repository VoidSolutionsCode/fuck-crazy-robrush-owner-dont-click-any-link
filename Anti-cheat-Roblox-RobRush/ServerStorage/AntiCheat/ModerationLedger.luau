local ModerationLedger = {}
ModerationLedger.__index = ModerationLedger

local DELAY_SECONDS = 5 * 60
local DURATIONS = { 24 * 60 * 60, 7 * 24 * 60 * 60, 15 * 24 * 60 * 60, -1 }
local MAX_CASES = 128
local MAX_ADMIN_OPERATIONS = 128

local function validText(value, maximum)
    return type(value) == "string" and #value >= 1 and #value <= maximum
end

local function validTime(value)
    return type(value) == "number" and value >= 0 and value < math.huge
end

local states = { pending = true, applying = true, uncertain = true, applied = true, pardoned = true, blocked = true, covered = true }

local function validStoredCase(id, case)
    if not validText(id, 80) or type(case) ~= "table" or case.id ~= id
        or type(case.state) ~= "string" or not states[case.state]
        or not validTime(case.dueAt) or not validTime(case.confirmedAt)
        or not validTime(case.strike) or case.strike < 1 or case.strike % 1 ~= 0
        or not (case.duration == -1 or (validTime(case.duration) and case.duration > 0)) then
        return false
    end
    if case.state == "applying" then
        return validTime(case.leaseUntil) and validText(case.applyToken, 80)
    elseif case.state == "uncertain" then
        return validText(case.applyToken, 80)
    elseif case.state == "applied" then
        return validTime(case.appliedAt)
    end
    return true
end

local function copyRecord(previous)
    if previous == nil then
        return { schema = 1, strikes = 0, cases = {}, admin = {} }
    end
    if type(previous) ~= "table" or previous.schema ~= 1
        or type(previous.strikes) ~= "number" or previous.strikes < 0
        or previous.strikes % 1 ~= 0 or type(previous.cases) ~= "table"
        or type(previous.admin) ~= "table" then
        return nil
    end
    local record = table.clone(previous)
    record.cases = {}
    for id, case in pairs(previous.cases) do
        if not validStoredCase(id, case) then return nil end
        record.cases[id] = table.clone(case)
    end
    record.admin = table.clone(previous.admin)
    local attempt = previous.pardonAttempt
    if attempt ~= nil then
        if type(attempt) ~= "table" or not validText(attempt.token, 80) or not validText(attempt.operationId, 80)
            or not validTime(attempt.startedAt) or not validTime(attempt.leaseUntil)
            or (attempt.state ~= "sending" and attempt.state ~= "uncertain") then return nil end
        record.pardonAttempt = table.clone(attempt)
    end
    return record
end

local function countEntries(map)
    local count = 0
    for _ in pairs(map) do
        count += 1
    end
    return count
end

function ModerationLedger.new(store, clock)
    assert(store ~= nil)
    return setmetatable({
        store = store,
        clock = clock or os.time,
    }, ModerationLedger)
end

function ModerationLedger:read(userId, fresh)
    local value, failure = self.store:read(userId, fresh)
    if failure then
        return nil, failure
    end
    local record = copyRecord(value)
    return record, if record then nil else "schema_invalid"
end



function ModerationLedger:confirm(userId, incident)
    if type(incident) ~= "table"
        or not validText(incident.id, 80) or not validText(incident.rule, 64)
        or not validText(incident.version, 40) or not validText(incident.evidenceRef, 120)
        or not validText(incident.summary, 300) then
        return nil, "incident_invalid"
    end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end

    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        if nextValue.cases[incident.id] then return nextValue end
        if countEntries(nextValue.cases) >= MAX_CASES then return nextValue end

        nextValue.strikes += 1
        local level = math.min(nextValue.strikes, #DURATIONS)
        nextValue.cases[incident.id] = {
            id = incident.id,
            rule = incident.rule,
            version = incident.version,
            evidenceRef = incident.evidenceRef,
            summary = incident.summary,
            confirmedAt = now,
            dueAt = now + DELAY_SECONDS,
            strike = nextValue.strikes,
            duration = DURATIONS[level],
            state = "pending",
        }
        return nextValue
    end)
    if failure then return nil, failure end
    local case = record.cases[incident.id]
    if not case then return nil, "archive_required" end
    if case.rule ~= incident.rule or case.version ~= incident.version
        or case.evidenceRef ~= incident.evidenceRef
        or (case.summary ~= nil and case.summary ~= incident.summary) then
        return nil, "incident_conflict"
    end
    return case
end



function ModerationLedger:claimDue(userId, token, leaseSeconds)
    if not validText(token, 80) or not validTime(leaseSeconds) or leaseSeconds <= 0 then
        return nil, "claim_invalid"
    end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end

        for _, case in pairs(nextValue.cases) do
            if case.state == "applying" and case.leaseUntil <= now then
                case.state = "uncertain"
                case.leaseUntil = nil
            end
        end
        if nextValue.pardonAttempt then return nextValue end
        for _, case in pairs(nextValue.cases) do
            if case.state == "applying" or case.state == "uncertain" or case.state == "blocked"
                or (case.pardonRequested and case.state ~= "pardoned") then
                return nextValue
            end
        end

        local selected
        for _, case in pairs(nextValue.cases) do
            if case.state == "pending" and not case.pardonRequested and case.dueAt <= now
                and (not selected or case.dueAt < selected.dueAt
                    or (case.dueAt == selected.dueAt and case.strike < selected.strike)) then
                selected = case
            end
        end
        if selected then
            selected.state = "applying"
            selected.applyToken = token
            selected.leaseUntil = now + leaseSeconds
        end
        return nextValue
    end)
    if failure then return nil, failure end
    for _, case in pairs(record.cases) do
        if case.state == "applying" and case.applyToken == token and not case.pardonRequested then
            return case
        end
    end
    return nil, "no_claim"
end


function ModerationLedger:finishApply(userId, caseId, token, outcome, appliedAt)
    if not validText(caseId, 80) or not validText(token, 80)
        or (outcome ~= "applied" and outcome ~= "not_sent" and outcome ~= "uncertain"
            and outcome ~= "blocked" and outcome ~= "covered")
        or (appliedAt ~= nil and (outcome ~= "applied" or not validTime(appliedAt))) then
        return nil, "outcome_invalid"
    end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        local case = nextValue.cases[caseId]
        if not case or case.applyToken ~= token or (case.state ~= "applying" and case.state ~= "uncertain") then
            return nextValue
        end
        case.leaseUntil = nil
        if outcome == "applied" then
            case.state = "applied"
            case.appliedAt = appliedAt or now
            case.restrictionToken = token
            case.applyToken = nil
        elseif outcome == "not_sent" or outcome == "blocked" or outcome == "covered" then
            local state = if outcome == "not_sent" then "pending" else outcome
            case.state = if case.pardonRequested then "pardoned" else state
            if case.state == "pardoned" then case.pardonedAt = now end
            case.applyToken = nil
        else
            case.state = "uncertain"
        end
        return nextValue
    end)
    if failure then return nil, failure end
    return record.cases[caseId]
end


function ModerationLedger:reconcile(userId, caseId, verifiedOutcome)
    if not validText(caseId, 80) or (verifiedOutcome ~= "applied" and verifiedOutcome ~= "not_sent") then
        return nil, "reconciliation_invalid"
    end
    local record, failure = self:read(userId, true)
    if failure then return nil, failure end
    local case = record.cases[caseId]
    if not case or case.state ~= "uncertain" or not case.applyToken then
        return nil, "no_uncertain_case"
    end
    return self:finishApply(userId, caseId, case.applyToken, verifiedOutcome)
end

local function validAdmin(operationId, moderatorId)
    return validText(operationId, 80) and type(moderatorId) == "number"
        and moderatorId > 0 and moderatorId % 1 == 0 and moderatorId < math.huge
end

local function inPardonScope(case, cutoff)
    return case.state ~= "pardoned" and (cutoff == nil or case.confirmedAt < cutoff)
end

function ModerationLedger.pardonMatches(record, case, operationId)
    local operation = record.admin[operationId]
    return case.pardonRequested and operation and (case.pardonOperationId == operationId
        or (case.pardonOperationId == nil and operation.cutoff == nil))
end

local function pardonSelection(record, operationId, cutoff)
    local eligible = false
    for _, case in pairs(record.cases) do
        if inPardonScope(case, cutoff) then
            if case.pardonOperationId and case.pardonOperationId ~= operationId then
                return false, "scope_conflict"
            end
            eligible = true
        end
    end
    return eligible
end



function ModerationLedger:requestPardon(userId, operationId, moderatorId, cutoff)
    if not validAdmin(operationId, moderatorId) or (cutoff ~= nil and not validTime(cutoff)) then
        return nil, "admin_invalid"
    end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        if previous == nil and cutoff ~= nil then return nil end
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        if nextValue.admin[operationId] or countEntries(nextValue.admin) >= MAX_ADMIN_OPERATIONS then
            return nextValue
        end
        local eligible, conflict = pardonSelection(nextValue, operationId, cutoff)
        if conflict or (cutoff ~= nil and not eligible) then return nextValue end
        nextValue.admin[operationId] = { action = "pardon", by = moderatorId, time = now, cutoff = cutoff }
        for _, case in pairs(nextValue.cases) do
            if inPardonScope(case, cutoff) then
                case.pardonRequested = true
                case.pardonOperationId = operationId
                if case.state == "pending" or case.state == "blocked" or case.state == "covered" then
                    case.state = "pardoned"
                    case.pardonedAt = now
                end
            end
        end
        return nextValue
    end)
    if failure then return nil, failure end
    local operation = record.admin[operationId]
    if not operation then
        local eligible, conflict = pardonSelection(record, operationId, cutoff)
        return nil, conflict or (if cutoff ~= nil and not eligible then "out_of_scope" else "archive_required")
    end
    if operation.action ~= "pardon" or operation.by ~= moderatorId or operation.cutoff ~= cutoff then
        return nil, "operation_conflict"
    end
    return record
end



function ModerationLedger:finishPardon(userId, caseId)
    if not validText(caseId, 80) then return nil, "case_invalid" end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        local case = nextValue.cases[caseId]
        if not nextValue.pardonAttempt and case and case.pardonRequested and case.state == "applied" then
            case.state = "pardoned"
            case.pardonedAt = now
        end
        return nextValue
    end)
    if failure then return nil, failure end
    return record.cases[caseId]
end

local function pardonWork(record, operationId)
    local applied, waiting, unrelatedInFlight = false, false, false
    for _, case in pairs(record.cases) do
        local relevant = ModerationLedger.pardonMatches(record, case, operationId)
        if case.state == "applied" and relevant then
            applied = true
        elseif case.state == "applying" or case.state == "uncertain" then
            if relevant then waiting = true else unrelatedInFlight = true end
        end
    end
    return applied, waiting or (applied and unrelatedInFlight)
end



function ModerationLedger:reservePardon(userId, operationId, moderatorId, token)
    if not validAdmin(operationId, moderatorId) or not validText(token, 80) then return nil, "invalid_operation" end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        local operation = nextValue.admin[operationId]
        if not operation or operation.action ~= "pardon" or operation.by ~= moderatorId
            or nextValue.pardonAttempt then return nextValue end
        local applied, waiting = pardonWork(nextValue, operationId)
        if applied and not waiting then
            nextValue.pardonAttempt = { token = token, operationId = operationId,
                startedAt = now, leaseUntil = now + 60, state = "sending" }
        end
        return nextValue
    end)
    if failure then return nil, failure end
    local operation = record.admin[operationId]
    if not operation or operation.action ~= "pardon" or operation.by ~= moderatorId then
        return nil, "operation_not_verified"
    end
    local applied, waiting = pardonWork(record, operationId)
    if not applied and not waiting then return record, "cleared" end
    if record.pardonAttempt then
        local reserved = record.pardonAttempt
        if reserved.operationId ~= operationId then return nil, "pardon_in_progress" end
        if reserved.token == token then return record, "reserved" end
        if reserved.state == "uncertain" or reserved.leaseUntil <= now then return record, "verify" end
        return nil, "pardon_in_progress"
    end
    return nil, "restriction_in_progress"
end

function ModerationLedger:finishPardonAttempt(userId, token, outcome)
    if not validText(token, 80) or (outcome ~= "cleared" and outcome ~= "uncertain" and outcome ~= "not_sent" and outcome ~= "conflict") then
        return nil, "outcome_invalid"
    end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        local attempt = nextValue.pardonAttempt
        if not attempt or attempt.token ~= token then return nextValue end
        if outcome == "uncertain" then
            attempt.state = "uncertain"
        elseif outcome == "cleared" then
            for _, case in pairs(nextValue.cases) do
                if case.state == "applied" and ModerationLedger.pardonMatches(nextValue, case, attempt.operationId) then
                    case.state = "pardoned"
                    case.pardonedAt = now
                end
            end
            nextValue.pardonAttempt = nil
        else
            nextValue.pardonAttempt = nil
        end
        return nextValue
    end)
    if failure then return nil, failure end
    if record.pardonAttempt and record.pardonAttempt.token ~= token then return nil, "pardon_changed" end
    return outcome
end


function ModerationLedger:resetCounter(userId, operationId, moderatorId)
    if not validAdmin(operationId, moderatorId) then return nil, "admin_invalid" end
    local now = self.clock()
    if not validTime(now) then return nil, "clock_invalid" end
    local record, failure = self.store:update(userId, function(previous)
        local nextValue = copyRecord(previous)
        if not nextValue then return nil end
        if nextValue.admin[operationId] or countEntries(nextValue.admin) >= MAX_ADMIN_OPERATIONS then
            return nextValue
        end
        nextValue.admin[operationId] = { action = "reset", by = moderatorId, time = now,
            previousStrikes = nextValue.strikes }
        nextValue.strikes = 0
        return nextValue
    end)
    if failure then return nil, failure end
    local operation = record.admin[operationId]
    if not operation then return nil, "archive_required" end
    if operation.action ~= "reset" or operation.by ~= moderatorId then return nil, "operation_conflict" end
    return record
end

return ModerationLedger