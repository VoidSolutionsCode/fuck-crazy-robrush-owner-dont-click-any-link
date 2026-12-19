local Sessions = require(game:GetService("ServerStorage").AntiCheat.CharacterSessions)
local function setup()
    local count = 0
    return Sessions.new(function()
        count += 1
        return "session-" .. count
    end)
end

return function(t)
    t.test("rebinding the same character preserves identity", function()
        local sessions = setup()
        local player = {Character = {}}
        local first, changed = sessions:bind(player,player.Character)
        t.expect.truthy(changed)
        local second, changedAgain = sessions:bind(player,player.Character)
        t.expect.falsy(changedAgain)
        t.expect.equal(first,second)
    end)

    t.test("a respawn invalidates the previous session", function()
        local sessions = setup()
        local old = {}
        local player = {Character = old}
        local first = sessions:bind(player,old)
        player.Character = {}
        t.expect.equal(sessions:get(player),nil)
        local second = sessions:bind(player,player.Character)
        t.expect.truthy(first ~= second)
        t.expect.equal(sessions:get(player),second)
    end)

    t.test("a stale character cannot be bound", function()
        local sessions = setup()
        local player = {Character = {}}
        local id = sessions:bind(player,{})
        t.expect.equal(id,nil)
    end)

    t.test("leaving clears the session", function()
        local sessions = setup()
        local player = {Character = {}}
        sessions:bind(player,player.Character)
        sessions:forget(player)
        t.expect.equal(sessions:get(player),nil)
    end)

    t.test("the GUID resolves the current player and character independently of display names", function()
        local sessions = setup()
        local first = {Character = {}, UserId = 112, Name = "First", DisplayName = "Same"}
        local second = {Character = {}, UserId = 113, Name = "Second", DisplayName = "Same"}
        local firstId = sessions:bind(first, first.Character)
        local secondId = sessions:bind(second, second.Character)
        local owner, model = sessions:resolve(secondId)
        t.expect.equal(owner, second)
        t.expect.equal(model, second.Character)
        t.expect.equal(owner.Name, "Second")
        t.expect.equal(sessions:resolve(firstId), first)
        t.expect.equal(sessions:resolve(nil), nil)
        t.expect.equal(sessions:resolve("unknown"), nil)
    end)

    t.test("a replaced model invalidates its GUID even before the new model is bound", function()
        local sessions = setup()
        local old = {}
        local player = {Character = old}
        local oldId = sessions:bind(player, old)
        player.Character = {}
        t.expect.equal(sessions:resolve(oldId), nil)
        local newId = sessions:bind(player, player.Character)
        t.expect.truthy(newId ~= oldId)
        t.expect.equal(sessions:resolve(newId), player)
        t.expect.equal(sessions:resolve(oldId), nil)
    end)

    t.test("a delayed removal for the old model leaves the replacement registered", function()
        local sessions = setup()
        local old = {}
        local player = {Character = old}
        local oldId = sessions:bind(player, old)
        player.Character = {}
        local newId = sessions:bind(player, player.Character)
        t.expect.falsy(sessions:forget(player, old))
        t.expect.equal(sessions:resolve(newId), player)
        t.expect.equal(sessions:resolve(oldId), nil)
    end)

    t.test("leaving clears the reverse lookup even while the player still holds the model", function()
        local sessions = setup()
        local player = {Character = {}}
        local id = sessions:bind(player, player.Character)
        t.expect.truthy(sessions:forget(player))
        t.expect.equal(sessions:resolve(id), nil)
    end)

    t.test("a duplicate generated ID cannot replace the existing owner", function()
        local sessions = Sessions.new(function() return "duplicate" end)
        local first, second = {Character = {}}, {Character = {}}
        local id = sessions:bind(first, first.Character)
        t.expect.throws(function() sessions:bind(second, second.Character) end)
        t.expect.equal(sessions:resolve(id), first)
        t.expect.equal(sessions:get(second), nil)
    end)
end
