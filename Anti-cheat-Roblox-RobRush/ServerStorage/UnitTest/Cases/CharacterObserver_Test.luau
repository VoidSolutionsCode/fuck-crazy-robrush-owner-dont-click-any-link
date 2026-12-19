local root = game:GetService("ServerStorage").AntiCheat
local Observer = require(root.CharacterObserver)
local Sessions = require(root.CharacterSessions)
local Evidence = require(root.Evidence)

local config = {
    sampleInterval = 0.2, probeDistance = 6,
    profile = {
        windowSeconds = 1, speed = 10, distanceTolerance = 2,
        maxSampleGap = 0.8, requiredWindows = 2, airSeconds = 2,
        upDot = 0.5, orientationSeconds = 1,
    },
}

local function scenario(test)
    local model = Instance.new("Model")
    local part = Instance.new("Part")
    part.Parent = model
    local player = { UserId = 123, Character = model }
    local counter = 0
    local sessions = Sessions.new(function() counter += 1 return tostring(counter) end)
    sessions:bind(player, model)
    local evidence = Evidence.new(32)
    local x = 0
    local function capture(_, character)
        return {root = character:FindFirstChildOfClass("Part"), position = Vector3.new(x, 3, 0),
            mode = "ground", upDot = 1, support = "floor", supportFrame = CFrame.identity}
    end
    local observer = Observer.new(sessions, evidence, config, capture)
    local ok, failure = pcall(test, observer, player, model, sessions, evidence, function(value) x = value end)
    observer:stop()
    model:Destroy()
    assert(ok, failure)
end

return function(t)
    t.test("an observation records only server facts with the correct actor", function()
        scenario(function(observer, player, _, _, evidence, position)
            for index = 0, 8 do
                position(index * 12)
                observer:stepPlayer(player, index * 0.5)
            end
            local events = evidence:list()
            t.expect.equal(#events, 1)
            t.expect.equal(events[1].playerId, 123)
            t.expect.equal(events[1].reason, "ground_profile_discrepancy")
            t.expect.equal(observer:healthSnapshot().findings, 1)
        end)
    end)

    t.test("a legitimate server transit can rebase the current character only", function()
        scenario(function(observer, player, model, _, evidence, position)
            observer:stepPlayer(player, 0)
            position(500)
            t.expect.truthy(observer:rebase(player, model))
            t.expect.equal(observer:stepPlayer(player, 0.5), "baseline")
            t.expect.equal(#evidence:list(), 0)
            t.expect.falsy(observer:rebase(player, nil))
        end)
    end)

    t.test("a stale session cannot keep a prior character's state", function()
        scenario(function(observer, player)
            observer:stepPlayer(player, 0)
            player.Character = nil
            t.expect.equal(observer:stepPlayer(player, 0.5), "no_session")
            t.expect.equal(observer:statusFor(player), nil)
        end)
    end)

    t.test("a root from another model is refused", function()
        scenario(function(observer, player)
            local foreign = Instance.new("Part")
            observer.capture = function() return {root = foreign} end
            t.expect.equal(observer:stepPlayer(player, 0), "capture_unavailable")
            t.expect.equal(observer:statusFor(player), nil)
            foreign:Destroy()
        end)
    end)

    t.test("a failed capture increments health and can recover", function()
        scenario(function(observer, player)
            local original = observer.capture
            observer.capture = function() error("fixture capture failure") end
            t.expect.equal(observer:stepPlayer(player, 0), "capture_error")
            t.expect.equal(observer:healthSnapshot().captureErrors, 1)
            observer.capture = original
            t.expect.equal(observer:stepPlayer(player, 0.5), "baseline")
            t.expect.equal(observer:healthSnapshot().sampled, 1)
        end)
    end)

    t.test("a failed evidence recorder does not stop continued sampling", function()
        scenario(function(observer, player, _, _, _, position)
            observer.evidence = { record = function() error("fixture storage failure") end }
            for index = 0, 8 do
                position(index * 12)
                observer:stepPlayer(player, index * 0.5)
            end
            t.expect.equal(observer:healthSnapshot().auditFailures, 1)
            t.expect.equal(observer:healthSnapshot().sampled, 9)
            t.expect.equal(observer:statusFor(player).findings, 1)
        end)
    end)

    t.test("server registration, raycasts, latency and observations run through the observer",function()
        local model = Instance.new("Model")
        local part = Instance.new("Part")
        part.Parent = model
        local wall = Instance.new("Part")
        wall.Anchored = true
        wall.CanCollide = true
        wall.Size = Vector3.new(4,12,12)
        wall.Position = Vector3.new(1200,8000,1200)
        wall.Parent = workspace

        local player = { UserId = 456, Character = model }
        local sessions = Sessions.new(function() return "integration" end)
        sessions:bind(player,model)
        local evidence = Evidence.new(32)
        local settings = table.clone(config)
        settings.integrity = {
            maxSampleGap = 0.8, inversionSeconds = 1, invertedUpDot = -0.7,
            seatRecoverySeconds = 0.5, maxJumpRise = 12, jumpObservationSeconds = 0.5,
            insideSeconds = 0.5, maxReliablePingMs = 250,
        }
        local position = wall.Position - Vector3.new(6,0,0)
        local observer = Observer.new(sessions,evidence,settings,function()
            return {root = part,position = position,upDot = 1,mode = "ground",
                support = "floor",supportFrame = CFrame.identity,pingMs = 25}
        end)
        local ok, failure = pcall(function()
            observer:registerBarrier(wall)
            observer:stepPlayer(player,0)
            position = wall.Position + Vector3.new(6,0,0)
            observer:stepPlayer(player,.25)
            local records = evidence:list()
            t.expect.equal(#records,1)
            t.expect.equal(records[1].reason,"character_solid_crossing")
            t.expect.equal(records[1].playerId,456)
            t.expect.equal(observer:statusFor(player).network,"unknown")
            t.expect.equal(observer:statusFor(player).pingMs,nil)
            t.expect.equal(observer:healthSnapshot().geometryErrors,0)
            observer:unregisterBarrier(wall)
            position = wall.Position - Vector3.new(6,0,0)
            observer:stepPlayer(player,.5)
            t.expect.equal(#evidence:list(),1)
        end)
        observer:stop()
        wall:Destroy()
        model:Destroy()
        assert(ok,failure)
    end)

    t.test("stopping the observer drops transient player state", function()
        scenario(function(observer, player)
            observer:stepPlayer(player, 0)
            observer:stop()
            t.expect.equal(observer:statusFor(player), nil)
            t.expect.falsy(observer:healthSnapshot().running)
        end)
    end)
end
