local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

if not RunService:IsStudio() then return end
local player = Players.LocalPlayer
local gui = Instance.new("ScreenGui")
gui.Name, gui.ResetOnSpawn = "ArenaVerificationView", false
gui.Parent = player:WaitForChild("PlayerGui")
local banner = Instance.new("Frame")
banner.Size = UDim2.fromOffset(540, 230)
banner.Position = UDim2.fromOffset(24, 68)
banner.BackgroundColor3 = Color3.fromRGB(20,31,42)
banner.BorderSizePixel = 0
banner.Parent = gui
local edge = Instance.new("UICorner")
edge.CornerRadius = UDim.new(0,10)
edge.Parent = banner
local function label(y, h, size, color)
    local line = Instance.new("TextLabel")
    line.Size = UDim2.new(1,-44,0,h)
    line.Position = UDim2.fromOffset(22,y)
    line.BackgroundTransparency = 1
    line.Font = Enum.Font.GothamMedium
    line.TextSize, line.TextColor3 = size,color
    line.TextXAlignment, line.TextYAlignment = Enum.TextXAlignment.Left,Enum.TextYAlignment.Top
    line.TextWrapped = true
    line.Parent = banner
    return line
end
local title = label(16,28,20,Color3.fromRGB(233,246,255))
title.Text = "Arena de validação · " .. player.Name
local content = label(55,165,16,Color3.fromRGB(192,218,233))
content.Text = "Aguardando o servidor e o segundo cliente."
local folder = ReplicatedStorage:WaitForChild("ArenaVerification", 20)
if not folder then
    content.Text = "O servidor não publicou o resultado do ensaio."
    return
end
local sawItem = false
local names = {AntiCheat=true,CombatService=true,PickupService=true,ModerationLedger=true,PardonBatch=true}
local function privateAbsent()
    for _, object in game:GetDescendants() do if names[object.Name] then return false end end
    return true
end
local function observedHealth()
    local targetName = folder:GetAttribute("Target")
    local target = targetName and Players:FindFirstChild(targetName)
    local humanoid = target and target.Character and target.Character:FindFirstChildOfClass("Humanoid")
    return humanoid and humanoid.Health
end
local function value(key)
    return if folder:GetAttribute(key) then "OK" else "FALHOU"
end
repeat
    local stage = folder:GetAttribute("Stage")
    local arena = workspace:FindFirstChild("ArenaLocal")

    local item = arena and arena:FindFirstChild("Item de disputa")
    sawItem = sawItem or item ~= nil
    if stage == "Done" then
        local health = observedHealth()
        local removed = sawItem and not item
        local private = privateAbsent()
        local deadline = os.clock()+2
        repeat
            if health == folder:GetAttribute("Health") and removed then break end
            task.wait(0.1)
            health = observedHealth()
            removed = sawItem and arena and arena:FindFirstChild("Item de disputa") == nil
        until os.clock() >= deadline
        local replica = if health == folder:GetAttribute("Health") and removed and private then "OK" else "FALHOU"
        content.Text = string.format("PvP %s   •   Aliado %s   •   Parede %s   •   Cadência %s\nColeta %s   •   %d tentativas / %d item concedido\nVida replicada: %s   •   Munição do servidor: %d\nItem removido: %s   •   Módulos privados: %s\nVerificação deste cliente: %s",
            value("EnemyPassed"),value("AllyPassed"),value("WallPassed"),value("CadencePassed"),
            value("PickupPassed"),folder:GetAttribute("Claims") or 0,folder:GetAttribute("Awards") or 0,
            tostring(health),folder:GetAttribute("Ammo") or -1,
            if removed then "sim" else "não",if private then "ausentes" else "visíveis",replica)
        print(string.format("ARENA CLIENTE | %s | vida=%s | viu_item=%s | removido=%s | privado=%s | replicação=%s",
            player.Name,tostring(health),tostring(sawItem),tostring(removed),tostring(private),replica))

        return
    elseif stage == "Error" then
        content.Text = "Ensaio interrompido. O console do servidor contém a causa."
        return
    elseif stage == "Combat" then content.Text = "Validando os disparos no servidor…"
    elseif stage == "Damage" then content.Text = "Conferindo a vida replicada…"
    elseif stage == "Pickup" then content.Text = "Dois jogadores disputarão o mesmo item…"
    end
    task.wait(0.1)
until false
