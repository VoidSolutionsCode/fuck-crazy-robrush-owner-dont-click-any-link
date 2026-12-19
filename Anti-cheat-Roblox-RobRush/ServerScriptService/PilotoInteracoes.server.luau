local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

if not RunService:IsStudio() then
    return
end

local AntiCheat = game:GetService("ServerStorage").AntiCheat
local Runtime = require(AntiCheat.PilotRuntime)
local PickupService = require(AntiCheat.PickupService)
local pickupDistance = 10
local function resolveCharacter(player)
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return nil
    end
    local root = humanoid.RootPart
    return character, root
end

local pickups = PickupService.new(resolveCharacter, pickupDistance)
local gate = Runtime.createActionGate({
    Interacao = {
        Coletar = {
            limit = { capacity = 3, refillPerSecond = 2 },
            handle = function(player, itemId)
                return pickups:claim(player, itemId)
            end,
        },
    },
}, { capacity = 10, refillPerSecond = 6 })

local itemId = "piloto-item-1"
local item = Instance.new("Part")
item.Name = "Item do piloto"
item.Color = Color3.fromRGB(95, 220, 150)
item.Size = Vector3.new(2, 2, 2)
item.Position = Vector3.new(-22, 1, 2)
item.Anchored = true
item.Parent = Workspace
pickups:register(itemId, item)

local prompt = Instance.new("ProximityPrompt")
prompt.Name = "Coletar"
prompt.ActionText = "Coletar"
prompt.ObjectText = "Item de teste"
prompt.MaxActivationDistance = pickupDistance
prompt.Parent = item
prompt.Triggered:Connect(function(player)
    local accepted = gate:dispatch(player, "Interacao", "Coletar", itemId)
    if accepted then
        player:SetAttribute("PilotItemsCollected", pickups:count(player))
    end
end)

Players.PlayerRemoving:Connect(function(player)
    gate:forget(player)
    pickups:forget(player)
end)
