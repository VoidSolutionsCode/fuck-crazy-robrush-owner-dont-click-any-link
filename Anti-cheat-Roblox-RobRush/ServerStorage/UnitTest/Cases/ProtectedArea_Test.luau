local Root = game:GetService("ServerStorage").AntiCheat
local Area = require(Root.ProtectedArea)
local Evidence = require(Root.Evidence)

local function scenario(test)
    local folder = Instance.new("Folder")
    folder.Parent = workspace
    local events = Evidence.new(16)
    local guard = Area.new(folder, events)
    local ok, message = xpcall(function()
        test(guard, folder, events)
    end, debug.traceback)
    guard:stop()
    folder:Destroy()
    if not ok then error(message, 0) end
end

return function(t)
    t.test("strict area removes a new unregistered physical part", function()
        scenario(function(area, folder, events)
            area.enforce = true
            area:start()
            local part = Instance.new("Part")
            part.Anchored = true
            part.Parent = folder
            local deadline = os.clock() + 1
            repeat task.wait(0.05) until part.Parent == nil or os.clock() >= deadline
            t.expect.equal(part.Parent, nil)
            t.expect.equal(#events:list(), 1)
            t.expect.equal(events:list()[1].reason, "unregistered_server_part")
            t.expect.equal(events:list()[1].playerId, nil)
        end)
    end)

    t.test("strict area preserves a registered physical part", function()
        scenario(function(area, folder, events)
            area.enforce = true
            area:start()
            local part = Instance.new("Part")
            part.Anchored = true
            area:register(part)
            part.Parent = folder
            task.wait()
            t.expect.equal(part.Parent, folder)
            t.expect.equal(#events:list(), 0)
        end)
    end)

    t.test("strict quarantine does not depend on the evidence recorder", function()
        scenario(function(area, folder)
            area.enforce = true
            area.evidence = {record = function() error("fixture error") end}
            area:start()
            local object = Instance.new("Part")
            object.Parent = folder
            local deadline = os.clock() + 1
            repeat task.wait(0.05) until object.Parent == nil or os.clock() >= deadline
            t.expect.equal(object.Parent, nil)
        end)
    end)

    t.test("a server-registered model is accepted with each part", function()
        scenario(function(area, folder, events)
            local model = Instance.new("Model")
            local part = Instance.new("Part")
            part.Anchored = true
            part.Parent = model
            area:register(model)
            model.Parent = folder
            t.expect.truthy(area:inspect(part))
            t.expect.equal(#events:list(), 0)
        end)
    end)

    t.test("an unregistered replicated part produces one evidence record", function()
        scenario(function(area, folder, events)
            local part = Instance.new("Part")
            part.Anchored = true
            part.Parent = folder
            local accepted, reason = area:inspect(part)
            t.expect.falsy(accepted)
            t.expect.equal(reason, "unregistered_server_part")
            area:inspect(part)
            t.expect.equal(#events:list(), 1)
            t.expect.equal(events:list()[1].playerId, nil)
        end)
    end)

    t.test("nonpart additions are ignored", function()
        scenario(function(area, folder, events)
            local prompt = Instance.new("Folder")
            prompt.Parent = folder
            area:inspect(prompt)
            t.expect.equal(#events:list(), 0)
        end)
    end)

    t.test("existing unregistered parts are audited when the area starts", function()
        scenario(function(area, folder, events)
            local part = Instance.new("Part")
            part.Anchored = true
            part.Parent = folder
            area:start()
            area:start()
            t.expect.equal(#events:list(), 1)
        end)
    end)

    t.test("objects outside the protected area are not assigned a finding", function()
        scenario(function(area, _, events)
            local external = Instance.new("Part")
            local accepted, reason = area:inspect(external)
            external:Destroy()
            t.expect.falsy(accepted)
            t.expect.equal(reason, "outside_scope")
            t.expect.equal(#events:list(), 0)
        end)
    end)
end