local Workspace = game:GetService("Workspace")
local PickupService = {}
PickupService.__index = PickupService

function PickupService.new(resolveCharacter, distance)
    assert(type(resolveCharacter) == "function", "A server character resolver is required")
    assert(type(distance) == "number" and distance > 0 and distance < math.huge, "Invalid pickup distance")
    return setmetatable({
        resolveCharacter = resolveCharacter,
        distance = distance,
        items = {},
        itemIds = {},
        collected = {},
    }, PickupService)
end

function PickupService:register(id, item)
    assert(type(id) == "string" and #id > 0 and #id <= 64, "Invalid item ID")
    assert(item:IsA("BasePart") and item:IsDescendantOf(Workspace) and item.Anchored, "Invalid pickup part")
    assert(self.items[id] == nil and self.itemIds[item] == nil, "Pickup is already registered")
    self.items[id] = item
    self.itemIds[item] = id
end


function PickupService:claim(actor, itemId)
    if type(itemId) ~= "string" or #itemId == 0 or #itemId > 64 then
        return false, "invalid_item_id"
    end
    local item = self.items[itemId]
    if not item or not item:IsDescendantOf(Workspace) or not item.Anchored then
        return false, "item_unavailable"
    end

    local character, root = self.resolveCharacter(actor)
    if not character or not root or not root:IsDescendantOf(character)
        or not character:IsDescendantOf(Workspace) then
        return false, "character_unavailable"
    end
    local delta = item.Position - root.Position
    if not (delta.Magnitude <= self.distance) then
        return false, "item_out_of_range"
    end

    local ray = RaycastParams.new()
    ray.FilterType = Enum.RaycastFilterType.Exclude
    ray.FilterDescendantsInstances = { character }
    ray.RespectCanCollide = true
    local obstruction = Workspace:Raycast(root.Position, delta, ray)
    if obstruction and obstruction.Instance ~= item then
        return false, "item_obstructed"
    end

    self.items[itemId] = nil
    self.itemIds[item] = nil
    self.collected[actor] = (self.collected[actor] or 0) + 1
    item:Destroy()
    return true, "collected"
end

function PickupService:count(actor)
    return self.collected[actor] or 0
end

function PickupService:forget(actor)
    self.collected[actor] = nil
end

return PickupService
