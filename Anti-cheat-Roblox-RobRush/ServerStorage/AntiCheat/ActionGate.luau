local ActionGate = {}
ActionGate.__index = ActionGate

local function validPositive(value)
    return type(value) == "number" and value > 0 and value < math.huge
end

local function checkLimit(limit)
    assert(validPositive(limit.capacity) and limit.capacity >= 1, "Invalid rate capacity")
    assert(validPositive(limit.refillPerSecond), "Invalid refill rate")
end

local function take(bucket, limit, now)
    local elapsed = math.max(0, now - bucket.last)
    bucket.tokens = math.min(limit.capacity, bucket.tokens + elapsed * limit.refillPerSecond)
    bucket.last = math.max(now, bucket.last)
    if bucket.tokens < 1 then
        return false
    end
    bucket.tokens -= 1
    return true
end



function ActionGate.new(routes, globalLimit, clock, onRejected)
    checkLimit(globalLimit)
    for _, actions in pairs(routes) do
        for _, route in pairs(actions) do
            checkLimit(route.limit)
            assert(type(route.handle) == "function", "Invalid route handler")
        end
    end
    return setmetatable({
        routes = routes,
        globalLimit = globalLimit,
        clock = clock or os.clock,
        clients = {},
        onRejected = onRejected,
    }, ActionGate)
end

local function newBucket(limit, now)
    return { tokens = limit.capacity, last = now }
end

function ActionGate:_reject(actor, reason)
    if self.onRejected then
        pcall(self.onRejected, actor, reason)
    end
    return false, reason
end

function ActionGate:dispatch(actor, group, action, payload)
    if actor == nil then
        return self:_reject(actor, "actor_missing")
    end

    local now = self.clock()
    local client = self.clients[actor]
    if not client then
        client = { global = newBucket(self.globalLimit, now), routeBuckets = {} }
        self.clients[actor] = client
    end
    if not take(client.global, self.globalLimit, now) then
        return self:_reject(actor, "rate_limited")
    end

    if type(group) ~= "string" or type(action) ~= "string" or #group > 40 or #action > 40 then
        return self:_reject(actor, "invalid_route")
    end
    local actions = self.routes[group]
    local route = actions and actions[action]
    if not route then
        return self:_reject(actor, "unknown_route")
    end
    if client.busy then
        return self:_reject(actor, "actor_busy")
    end

    local bucket = client.routeBuckets[route]
    if not bucket then
        bucket = newBucket(route.limit, now)
        client.routeBuckets[route] = bucket
    end
    if not take(bucket, route.limit, now) then
        return self:_reject(actor, "route_rate_limited")
    end

    client.busy = true
    local ok, accepted, reason = pcall(route.handle, actor, payload)
    client.busy = false
    if not ok then
        warn("[ActionGate] Server handler failed:", accepted)
        return self:_reject(actor, "handler_failed")
    end
    if accepted ~= true then
        return self:_reject(actor, reason)
    end
    return true, reason
end

function ActionGate:forget(actor)
    self.clients[actor] = nil
end

return ActionGate
