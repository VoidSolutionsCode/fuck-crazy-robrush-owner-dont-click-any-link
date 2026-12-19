local CaseStore = {}
CaseStore.__index = CaseStore

local function validUserId(userId)
    return type(userId) == "number" and userId % 1 == 0 and userId > 0 and userId < math.huge
end


function CaseStore.new(dataStore)
    assert(dataStore ~= nil, "A case data store is required")
    return setmetatable({ dataStore = dataStore }, CaseStore)
end

function CaseStore:key(userId)
    assert(validUserId(userId), "A positive Roblox user ID is required")
    return "User_" .. tostring(userId)
end

function CaseStore:read(userId, fresh)
    local key = self:key(userId)
    local ok, result = pcall(function()
        if fresh then
            local options = Instance.new("DataStoreGetOptions")
            options.UseCache = false
            return self.dataStore:GetAsync(key, options)
        end
        return self.dataStore:GetAsync(key)
    end)
    if not ok then
        return nil, "store_unavailable"
    end
    return result, nil
end


function CaseStore:update(userId, transform)
    local key = self:key(userId)
    local ok, result = pcall(function()
        return self.dataStore:UpdateAsync(key, function(previous, keyInfo)
            local nextValue = transform(previous)
            if nextValue == nil then
                return nil
            end
            local metadata = keyInfo and keyInfo:GetMetadata() or {}
            return nextValue, { userId }, metadata
        end)
    end)
    if not ok then
        return nil, "store_unavailable"
    end
    if result == nil then
        return nil, "update_cancelled"
    end
    return result, nil
end

local function userIds(store, entries)
    local ids = {}
    for _, entry in ipairs(entries) do
        local suffix = string.match(entry.KeyName, "^User_([1-9]%d*)$")
        local userId = if suffix then tonumber(suffix) else nil
        if validUserId(userId) and store:key(userId) == entry.KeyName then table.insert(ids, userId) end
    end
    return ids
end


function CaseStore:readUserPage(cursor, pageSize)
    assert(type(cursor) == "string" and type(pageSize) == "number" and pageSize % 1 == 0 and pageSize >= 1 and pageSize <= 100)
    local ok, result = pcall(function()
        local pages = self.dataStore:ListKeysAsync("User_", pageSize, cursor, true)
        local users = userIds(self, pages:GetCurrentPage())
        if #users > pageSize then return nil end
        local nextCursor = if pages.IsFinished then "" else pages.Cursor
        if not pages.IsFinished and (type(nextCursor) ~= "string" or nextCursor == "" or nextCursor == cursor) then
            return nil
        end
        return {users = users, cursor = nextCursor, finished = pages.IsFinished}
    end)
    if not ok or not result then return nil, "scan_unavailable" end
    return result
end



function CaseStore:newRecoveryScan(pageSize)
    assert(type(pageSize) == "number" and pageSize % 1 == 0 and pageSize >= 1 and pageSize <= 100)
    local pages
    return function()
        local ok, users, finished = pcall(function()
            if pages then
                pages:AdvanceToNextPageAsync()
            else
                pages = self.dataStore:ListKeysAsync("User_", pageSize, "", true)
            end
            return userIds(self, pages:GetCurrentPage()), pages.IsFinished
        end)
        if not ok then
            pages = nil
            return nil, "scan_unavailable"
        end
        if finished then pages = nil end
        return users, finished
    end
end

return CaseStore