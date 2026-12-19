local ProtectedArea = {}
ProtectedArea.__index = ProtectedArea



function ProtectedArea.new(container, evidence, options)
    assert(typeof(container) == "Instance")
    assert(evidence ~= nil)
    return setmetatable({
        container = container,
        evidence = evidence,
        enforce = options ~= nil and options.enforce == true,
        registered = setmetatable({}, { __mode = "k" }),
        reported = setmetatable({}, { __mode = "k" }),
    }, ProtectedArea)
end

local function eachPart(instance, fn)
    if instance:IsA("BasePart") then
        fn(instance)
    end
    for _, child in ipairs(instance:GetDescendants()) do
        if child:IsA("BasePart") then
            fn(child)
        end
    end
end


function ProtectedArea:register(instance)
    assert(typeof(instance) == "Instance" and instance ~= self.container)
    eachPart(instance, function(part)
        self.registered[part] = true
    end)
end

function ProtectedArea:inspect(instance)
    if not instance:IsA("BasePart") or not instance:IsDescendantOf(self.container) then
        return false, "outside_scope"
    end
    if self.registered[instance] then
        return true, "registered"
    end
    if not self.reported[instance] then
        local recorded = pcall(function()
            self.evidence:record("world", "unregistered_server_part", nil, string.sub(instance.ClassName, 1, 120))
        end)
        if recorded then
            self.reported[instance] = true
        end
    end


    if self.enforce and instance:IsDescendantOf(self.container) then
        instance:Destroy()
    end
    return false, "unregistered_server_part"
end

function ProtectedArea:start()
    if self.connection then
        return
    end
    self.connection = self.container.DescendantAdded:Connect(function(instance)


        task.defer(function()
            if self.connection then self:inspect(instance) end
        end)
    end)
    for _, instance in ipairs(self.container:GetDescendants()) do
        self:inspect(instance)
    end
end

function ProtectedArea:stop()
    if self.connection then
        self.connection:Disconnect()
        self.connection = nil
    end
end

return ProtectedArea