local Workspace = game:GetService("Workspace")
local Pickup = require(game:GetService("ServerStorage").AntiCheat.PickupService)

local function withScene(test)
    local scene = Instance.new("Folder")
    scene.Parent = Workspace
    local character = Instance.new("Model")
    character.Name = "CustomRig"
    character.Parent = scene
    local root = Instance.new("Part")
    root.Name = "DifferentRootName"
    root.Anchored = true
    root.Position = Vector3.new(320, 151, 420)
    root.Parent = character
    local item = Instance.new("Part")
    item.Anchored = true
    item.Position = root.Position + Vector3.new(7, 0, 0)
    item.Parent = scene
    local actor = {}
    local pickup = Pickup.new(function(who)
        if who == actor then return character, root end
        return nil
    end, 10)
    pickup:register("case-item", item)
    local ok, reason = xpcall(function()
        test(scene, character, root, item, actor, pickup)
    end, debug.traceback)
    scene:Destroy()
    if not ok then error(reason, 0) end
end

return function(t)
    t.test("a nearby registered pickup is granted once with a custom rig", function()
        withScene(function(_, _, _, item, actor, pickup)
            t.expect.truthy(pickup:claim(actor, "case-item"))
            t.expect.equal(pickup:count(actor), 1)
            t.expect.equal(item.Parent, nil)
            t.expect.falsy(pickup:claim(actor, "case-item"))
            t.expect.equal(pickup:count(actor), 1)
        end)
    end)

    t.test("a distant pickup does not mutate inventory or world", function()
        withScene(function(_, _, root, item, actor, pickup)
            root.Position -= Vector3.new(25, 0, 0)
            local ok, reason = pickup:claim(actor, "case-item")
            t.expect.falsy(ok)
            t.expect.equal(reason, "item_out_of_range")
            t.expect.truthy(item.Parent)
            t.expect.equal(pickup:count(actor), 0)
        end)
    end)

    t.test("an opaque wall blocks pickup", function()
        withScene(function(scene, _, root, _, actor, pickup)
            local wall = Instance.new("Part")
            wall.Size = Vector3.new(1, 8, 8)
            wall.Anchored = true
            wall.Position = root.Position + Vector3.new(3, 0, 0)
            wall.Parent = scene
            local ok, reason = pickup:claim(actor, "case-item")
            t.expect.falsy(ok)
            t.expect.equal(reason, "item_obstructed")
            t.expect.equal(pickup:count(actor), 0)
        end)
    end)

    t.test("missing server character state blocks collection", function()
        withScene(function(_, character, _, _, actor, pickup)
            character:Destroy()
            local ok, reason = pickup:claim(actor, "case-item")
            t.expect.falsy(ok)
            t.expect.equal(reason, "character_unavailable")
        end)
    end)

    t.test("a client payload cannot supply its own item position", function()
        withScene(function(_, _, _, _, actor, pickup)
            local ok, reason = pickup:claim(actor, { item = "case-item", position = Vector3.zero })
            t.expect.falsy(ok)
            t.expect.equal(reason, "invalid_item_id")
            t.expect.equal(pickup:count(actor), 0)
        end)
    end)
end
