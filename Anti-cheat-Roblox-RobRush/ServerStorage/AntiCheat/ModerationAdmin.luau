local ModerationAdmin = {}
ModerationAdmin.__index = ModerationAdmin
local MAX_BATCH = 50

local function validId(value)
    return type(value) == "number" and value > 0 and value < math.huge and value % 1 == 0
end

function ModerationAdmin.new(ledger, authorize, worker)
    assert(ledger and type(authorize) == "function")
    return setmetatable({ ledger = ledger, authorize = authorize, worker = worker }, ModerationAdmin)
end



function ModerationAdmin:_validateBatch(moderatorId, action, operationId, userIds)
    if not validId(moderatorId) or (action ~= "pardon" and action ~= "reset")
        or type(operationId) ~= "string" or #operationId == 0 or #operationId > 80 then
        return nil, "invalid_operation"
    end
    local ok, allowed = pcall(self.authorize, moderatorId, action)
    if not ok or allowed ~= true then return nil, "forbidden" end
    if type(userIds) ~= "table" or #userIds == 0 or #userIds > MAX_BATCH then
        return nil, "invalid_batch"
    end
    local total = 0
    for index, id in pairs(userIds) do
        if not validId(index) or index > #userIds or not validId(id) then
            return nil, "invalid_batch"
        end
        total += 1
    end
    if total ~= #userIds then return nil, "invalid_batch" end

    return true
end

function ModerationAdmin:run(moderatorId, action, operationId, userIds)
    local valid, failure = self:_validateBatch(moderatorId, action, operationId, userIds)
    if not valid then return nil, failure end
    local results, seen = {}, {}
    for _, userId in ipairs(userIds) do
        if not seen[userId] then
            seen[userId] = true
            local saved, failure
            if action == "pardon" then
                saved, failure = self.ledger:requestPardon(userId, operationId, moderatorId)
            else
                saved, failure = self.ledger:resetCounter(userId, operationId, moderatorId)
            end
            table.insert(results, {
                userId = userId,
                status = if saved then "recorded" else failure or "unknown_failure",
            })
        end
    end
    return results
end



function ModerationAdmin:pardon(moderatorId, operationId, userIds)
    local recorded, failure = self:run(moderatorId, "pardon", operationId, userIds)
    if not recorded then return nil, failure end
    if not self.worker then return recorded end
    for _, result in ipairs(recorded) do
        if result.status == "recorded" then
            local ok, outcome, reason = pcall(self.worker.pardonUser, self.worker, result.userId, operationId, moderatorId)
            result.status = if ok then outcome or reason or "review_required" else "pardon_unavailable"
        end
    end
    return recorded
end

function ModerationAdmin:reconcile(moderatorId, userId, caseId)
    if not validId(moderatorId) or not validId(userId)
        or type(caseId) ~= "string" or #caseId == 0 or #caseId > 80 then
        return nil, "invalid_operation"
    end
    local ok, allowed = pcall(self.authorize, moderatorId, "reconcile")
    if not ok or allowed ~= true then return nil, "forbidden" end
    if not self.worker then return nil, "reconciliation_unavailable" end
    return self.worker:reconcileCase(userId, caseId)
end

return ModerationAdmin
