local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ModerationLedger = require(script.Parent.ModerationLedger)

local RobloxRestrictions = {}
RobloxRestrictions.__index = RobloxRestrictions

local function validPositiveInteger(value)
    return type(value) == "number" and value > 0 and value < math.huge and value % 1 == 0
end

local function validDuration(value)
    return value == -1 or validPositiveInteger(value)
end

local function validToken(value)
    return type(value) == "string" and #value <= 80 and string.match(value, "^[%w_-]+$") ~= nil
end

function RobloxRestrictions.new(config, fakeGateway, clock)
    assert(config and validPositiveInteger(config.universeId), "Expected universe ID is required")
    assert(validToken(config.namespace), "A stable restriction namespace is required")
    assert(type(config.displayReason) == "string" and #config.displayReason > 0 and #config.displayReason <= 400)
    local pages = config.maxHistoryPages or 8
    assert(validPositiveInteger(pages) and pages <= 100)
    if fakeGateway then
        assert(RunService:IsStudio(), "A simulated gateway is allowed only in Studio")
    end
    return setmetatable({
        gateway = fakeGateway or Players,
        simulated = fakeGateway ~= nil,
        universeId = config.universeId,
        prefix = config.namespace .. ":apply:",
        displayReason = config.displayReason,
        maxHistoryPages = pages,
        clock = clock or os.time,
    }, RobloxRestrictions)
end

function RobloxRestrictions:_available()
    return self.simulated or (
        RunService:IsServer() and not RunService:IsStudio()
        and self.universeId == game.GameId and Players.BanningEnabled
    )
end

local function parse(row)
    if type(row) ~= "table" or type(row.Ban) ~= "boolean" or type(row.StartTime) ~= "string"
        or type(row.PlaceId) ~= "number" or row.PlaceId % 1 ~= 0 then
        return nil
    end
    local stamp = DateTime.fromIsoDate(row.StartTime)
    if not stamp or (row.Ban and not validDuration(row.Duration)) then return nil end
    return {
        ban = row.Ban, at = stamp.UnixTimestampMillis / 1000,
        duration = row.Duration, marker = row.PrivateReason, scope = row.PlaceId,
    }
end

local function sameEvent(a, b)
    return a.ban == b.ban and a.duration == b.duration and a.marker == b.marker
end



function RobloxRestrictions:_history(userId, wanted)
    if not validPositiveInteger(userId) or not self:_available() then return nil, "unavailable" end
    local ok, history, failure = pcall(function()
        local pages = self.gateway:GetBanHistoryAsync(userId)
        local requested = if type(wanted) == "table" then wanted elseif wanted then {[wanted] = true} else {}
        local latest, latestConflict, match = nil, false, nil
        local seen = {}
        for _ = 1, self.maxHistoryPages do
            for _, row in ipairs(pages:GetCurrentPage()) do
                if type(row) ~= "table" or type(row.PlaceId) ~= "number" or row.PlaceId % 1 ~= 0 then
                    return nil, "history_invalid"
                end
                if row.PlaceId == -1 then
                    local event = parse(row)
                    if not event then return nil, "history_invalid" end
                    if not latest or event.at > latest.at then
                        latest, latestConflict = event, false
                    elseif event.at == latest.at and not sameEvent(latest, event) then
                        latestConflict = true
                    end
                    if event.ban and type(event.marker) == "string" and requested[event.marker] then
                        if seen[event.marker] then return nil, "history_ambiguous" end
                        seen[event.marker] = true
                        if not match or event.at > match.at then match = event end
                    end
                end
            end
            if pages.IsFinished then
                if latestConflict then return nil, "history_ambiguous" end
                return {latest = latest, match = match}
            end
            pages:AdvanceToNextPageAsync()
        end
        return nil, "history_limit"
    end)
    if not ok then return nil, "history_unavailable" end
    return history, failure
end

local function expiry(event)
    return if event.duration == -1 then math.huge else event.at + event.duration
end

local function active(event, now)
    return event and event.ban and expiry(event) > now
end

function RobloxRestrictions:_ownMarker(marker)
    return type(marker) == "string" and string.sub(marker, 1, #self.prefix) == self.prefix
        and validToken(string.sub(marker, #self.prefix + 1))
end

function RobloxRestrictions:_observedCase(case, history)
    local event = history.match
    if not event or event.duration ~= case.duration or event.at < case.dueAt then
        return nil
    end
    if active(history.latest, self.clock()) and history.latest.marker == event.marker then
        return "applied", event.at
    end
    return "covered"
end


function RobloxRestrictions:apply(userId, case, canSend)
    if not validPositiveInteger(userId) or type(case) ~= "table" or not validToken(case.applyToken)
        or not validDuration(case.duration) or type(case.dueAt) ~= "number" or not (self.clock() >= case.dueAt) then
        return "not_sent"
    end
    local marker = self.prefix .. case.applyToken
    local history = self:_history(userId, marker)
    if not history then return "not_sent" end
    if history.match then
        local outcome, appliedAt = self:_observedCase(case, history)
        return outcome or "uncertain", appliedAt
    end
    local now = self.clock()
    local latest = history.latest
    if active(latest, now) then
        if not self:_ownMarker(latest.marker) then return "blocked" end
        local requestedEnd = if case.duration == -1 then math.huge else now + case.duration
        if expiry(latest) >= requestedEnd then return "covered" end
    end
    if type(canSend) ~= "function" or not canSend() then return "not_sent" end
    local ok = pcall(self.gateway.BanAsync, self.gateway, {
        UserIds = {userId}, Duration = case.duration, ApplyToUniverse = true,
        ExcludeAltAccounts = true, ApplyDeviceBlock = false,
        DisplayReason = self.displayReason, PrivateReason = marker,
    })
    return if ok then "applied" else "uncertain"
end

function RobloxRestrictions:reconcile(userId, case)
    if type(case) ~= "table" or not validToken(case.applyToken) then return nil, "invalid_attempt" end
    local history, failure = self:_history(userId, self.prefix .. case.applyToken)
    if not history then return nil, failure end
    local outcome, appliedAt = self:_observedCase(case, history)
    if not outcome then return nil, "awaiting_history" end
    return outcome, appliedAt
end

local function pardonMarkers(prefix, record)
    local owned = {}
    local operationId = record.pardonAttempt and record.pardonAttempt.operationId
    if not operationId then return owned end
    for _, case in pairs(record.cases) do
        if case.state == "applied" and ModerationLedger.pardonMatches(record, case, operationId)
            and validToken(case.restrictionToken) then
            owned[prefix .. case.restrictionToken] = true
        end
    end
    return owned
end

function RobloxRestrictions:pardon(userId, record, canSend)
    local owned = pardonMarkers(self.prefix, record)
    local history = self:_history(userId, owned)
    if not history or not history.latest then return "not_sent" end
    local latest = history.latest
    if not active(latest, self.clock()) then
        if latest.ban and owned[latest.marker] then return "cleared" end


        if not latest.ban and history.match and latest.at > history.match.at then return "cleared" end
        return "not_sent"
    end
    if not owned[latest.marker] then return "conflict" end
    if type(canSend) ~= "function" or not canSend() then return "not_sent" end
    local ok = pcall(self.gateway.UnbanAsync, self.gateway, {UserIds = {userId}, ApplyToUniverse = true})
    return if ok then "cleared" else "uncertain"
end



function RobloxRestrictions:verifyPardon(userId, record)
    local attempt = record.pardonAttempt
    if not attempt then return nil, "invalid_attempt" end
    local history = self:_history(userId, pardonMarkers(self.prefix, record))
    if history and history.match and history.latest and not history.latest.ban
        and history.latest.at > history.match.at and history.latest.at >= attempt.startedAt then
        return "cleared"
    end
    return nil, "awaiting_history"
end

return RobloxRestrictions
