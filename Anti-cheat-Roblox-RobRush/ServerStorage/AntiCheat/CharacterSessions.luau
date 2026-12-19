local HttpService = game:GetService("HttpService")
local CharacterSessions = {}
CharacterSessions.__index = CharacterSessions

function CharacterSessions.new(makeId)
    return setmetatable({
        makeId = makeId or function() return HttpService:GenerateGUID(false) end,
        sessions = setmetatable({}, { __mode = "k" }),
        owners = setmetatable({}, { __mode = "v" }),
    }, CharacterSessions)
end

function CharacterSessions:bind(player, character)
    if not character or player.Character ~= character then
        return nil, false
    end
    local existing = self.sessions[player]
    if existing and existing.character == character then
        return existing.id, false
    end
    local id = self.makeId()
    assert(type(id) == "string" and id ~= "", "Expected a nonempty character session ID")
    assert(self.owners[id] == nil, "Duplicate character session ID")
    self:forget(player)
    self.sessions[player] = { id = id, character = character }
    self.owners[id] = player
    return id, true
end

function CharacterSessions:get(player)
    local record = self.sessions[player]
    if not record then return nil end
    if player.Character ~= record.character then
        self:forget(player, record.character)
        return nil
    end
    return record.id, record.character
end

function CharacterSessions:resolve(id)
    if type(id) ~= "string" then return nil end
    local player = self.owners[id]
    if not player then return nil end
    local currentId, character = self:get(player)
    if currentId == id then
        return player, character
    end
    return nil
end

function CharacterSessions:forget(player, expectedCharacter)
    local record = self.sessions[player]
    if not record or (expectedCharacter and record.character ~= expectedCharacter) then
        return false
    end
    self.owners[record.id] = nil
    self.sessions[player] = nil
    return true
end

return CharacterSessions
