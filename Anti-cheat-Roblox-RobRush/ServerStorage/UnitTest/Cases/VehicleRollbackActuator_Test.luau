local AntiCheat = game:GetService("ServerStorage").AntiCheat
local Workspace = game:GetService("Workspace")
local Actuator = require(AntiCheat.VehicleRollbackActuator)
local Policy = require(AntiCheat.VehicleRollbackPolicy)

local function box(parent, name, size, position, anchored)
    local part = Instance.new("Part")
    part.Name = name
    part.Size = size
    part.Position = position
    part.Anchored = anchored
    part.Parent = parent
    return part
end

local function withCourse(test)
    local course = Instance.new("Folder")
    course.Name = "RollbackActuatorTest"
    course.Parent = Workspace
    local floor = box(course, "Floor", Vector3.new(70, 2, 50), Vector3.new(320, 149, 420), true)
    local car = Instance.new("Model")
    car.Parent = course
    car.PrimaryPart = box(car, "VehicleBody", Vector3.new(6, 2, 9), Vector3.new(333, 151, 420), false)
    car.PrimaryPart:SetNetworkOwner(nil)
    local checkpoint = {
        id = "grounded",
        safe = true,
        time = 0.9,
        vehicleSession = "driver-1",
        pivot = CFrame.new(309, 151, 420),
    }
    local profile = {
        speedLimit = 100, speedTolerance = 5, gravity = 196.2,
        minimumGravityFraction = 0.5, minimumWindow = 0.25,
        maximumSampleGap = 0.2, checkpointMaxAge = 2,
    }
    local samples = {}
    for index = 1, 4 do
        samples[index] = {
            trusted = true, vehicleSession = "driver-1", time = 1 + (index - 1) * 0.1,
            planarSpeed = 150, verticalSpeed = 0, grounded = true,
        }
    end
    local decision = Policy.evaluate(profile, samples, checkpoint)
    local ok, failure = xpcall(function()
        test(course, floor, car, decision, checkpoint, profile, samples)
    end, debug.traceback)
    course:Destroy()
    if not ok then error(failure, 0) end
end

return function(t)

    t.test("verified rollback moves the chassis and clears unsafe velocity", function()
        withCourse(function(_, _, car, decision, checkpoint)
            car.PrimaryPart.AssemblyLinearVelocity = Vector3.new(25, 0, 0)
            car.PrimaryPart.AssemblyAngularVelocity = Vector3.yAxis
            t.expect.truthy(Actuator.apply(car, decision, checkpoint, "driver-1", 1))
            t.expect.near((car:GetPivot().Position - checkpoint.pivot.Position).Magnitude, 0, 0.001)
            t.expect.near(car.PrimaryPart.AssemblyLinearVelocity.Magnitude, 0, 0.001)
            t.expect.near(car.PrimaryPart.AssemblyAngularVelocity.Magnitude, 0, 0.001)
        end)
    end)


    t.test("a new obstruction keeps the chassis at its current position", function()
        withCourse(function(course, _, car, decision, checkpoint)
            box(course, "Block", Vector3.new(4, 4, 4), checkpoint.pivot.Position, true)
            local before = car:GetPivot()
            local moved, reason = Actuator.apply(car, decision, checkpoint, "driver-1", 1)
            t.expect.falsy(moved)
            t.expect.equal(reason, "target_occupied")
            t.expect.equal(car:GetPivot(), before)
        end)
    end)


    t.test("a missing floor prevents correction", function()
        withCourse(function(_, floor, car, decision, checkpoint)
            floor:Destroy()
            local moved, reason = Actuator.apply(car, decision, checkpoint, "driver-1", 1)
            t.expect.falsy(moved)
            t.expect.equal(reason, "target_unsupported")
        end)
    end)

    t.test("the candidate destination is checked before recording it", function()
        withCourse(function(course, _, car, _, checkpoint)
            t.expect.truthy(Actuator.checkpointSafe(car, checkpoint.pivot))
            box(course, "Obstructed", Vector3.new(4,4,4), checkpoint.pivot.Position, true)
            local safe, reason = Actuator.checkpointSafe(car, checkpoint.pivot)
            t.expect.falsy(safe)
            t.expect.equal(reason, "target_occupied")
        end)
    end)

    t.test("a narrow support beneath the center is insufficient for a chassis checkpoint", function()
        withCourse(function(course, floor, car, _, checkpoint)
            floor:Destroy()
            box(course, "NarrowSupport", Vector3.new(1,2,1), checkpoint.pivot.Position - Vector3.new(0,2,0), true)
            local safe, reason = Actuator.checkpointSafe(car, checkpoint.pivot)
            t.expect.falsy(safe)
            t.expect.equal(reason, "target_unsupported")
        end)
    end)

    t.test("a multi-assembly vehicle requires a chassis-specific actuator", function()
        withCourse(function(_, _, car, decision, checkpoint)
            box(car, "IndependentPart", Vector3.new(1,1,1), car.PrimaryPart.Position + Vector3.new(5,0,0), false)
            local safe, reason = Actuator.checkpointSafe(car, checkpoint.pivot)
            t.expect.falsy(safe)
            t.expect.equal(reason, "multi_assembly_unverified")
            t.expect.falsy(Actuator.apply(car, decision, checkpoint, "driver-1", 1))
        end)
    end)

    t.test("an unregistered attached assembly blocks physical correction", function()
        withCourse(function(course, _, car, decision, checkpoint)
            local other = box(course, "Attached", Vector3.new(1,1,1), car.PrimaryPart.Position + Vector3.new(4,0,0), false)
            local weld = Instance.new("WeldConstraint")
            weld.Part0 = car.PrimaryPart
            weld.Part1 = other
            weld.Parent = car.PrimaryPart
            car.PrimaryPart.RootPriority = 127
            car.PrimaryPart:SetNetworkOwner(nil)
            local safe, reason = Actuator.checkpointSafe(car, checkpoint.pivot)
            t.expect.falsy(safe)
            t.expect.equal(reason, "assembly_unverified")
            t.expect.falsy(Actuator.apply(car, decision, checkpoint, "driver-1", 1))
        end)
    end)


    t.test("a replayed incident leaves the car untouched", function()
        withCourse(function(_, _, car, decision, checkpoint)
            t.expect.truthy(Actuator.apply(car, decision, checkpoint, "driver-1", 1))
            car:PivotTo(CFrame.new(332, 151, 420))
            local before = car:GetPivot()
            local moved, reason = Actuator.apply(car, decision, checkpoint, "driver-1", 1)
            t.expect.falsy(moved)
            t.expect.equal(reason, "incident_already_applied")
            t.expect.equal(car:GetPivot(), before)
        end)
    end)


    t.test("a different session prevents correction", function()
        withCourse(function(_, _, car, decision, checkpoint)
            local moved, reason = Actuator.apply(car, decision, checkpoint, "driver-2", 1)
            t.expect.falsy(moved)
            t.expect.equal(reason, "checkpoint_mismatch")
        end)
    end)


    t.test("authorized terrain recovery keeps its current position", function()
        withCourse(function(_, _, car, _, checkpoint, profile, samples)
            samples[2].authorizedMotion = true
            local decision = Policy.evaluate(profile, samples, checkpoint)
            local before = car:GetPivot()
            local moved, reason = Actuator.apply(car, decision, checkpoint, "driver-1", 1)
            t.expect.falsy(moved)
            t.expect.equal(reason, "no_rollback_requested")
            t.expect.equal(car:GetPivot(), before)
        end)
    end)
end
