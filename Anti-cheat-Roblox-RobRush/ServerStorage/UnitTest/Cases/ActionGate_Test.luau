local Gate = require(game:GetService("ServerStorage").AntiCheat.ActionGate)

local function makeGate(globalCapacity, actionCapacity, handler)
    local now = 0
    local limits = { capacity = actionCapacity, refillPerSecond = 1 }
    local gate = Gate.new({
        Interacao = {
            Coletar = { limit = limits, handle = handler },
            Consultar = { limit = limits, handle = handler },
        },
    }, { capacity = globalCapacity, refillPerSecond = 1 }, function()
        return now
    end)
    return gate, function(time)
        now = time
    end
end

return function(t)
    t.test("the selected subaction receives the caller and payload unchanged", function()
        local player = {}
        local gate = makeGate(10, 2, function(actor, payload)
            t.expect.equal(actor, player)
            t.expect.equal(payload, "item-1")
            return true, "collected"
        end)
        local ok, reason = gate:dispatch(player, "Interacao", "Coletar", "item-1")
        t.expect.truthy(ok)
        t.expect.equal(reason, "collected")
    end)

    t.test("unknown subactions never reach an effect handler", function()
        local calls = 0
        local gate = makeGate(10, 2, function()
            calls += 1
            return true
        end)
        local ok, reason = gate:dispatch({}, "Interacao", "Desconhecida", "item-1")
        t.expect.falsy(ok)
        t.expect.equal(reason, "unknown_route")
        t.expect.equal(calls, 0)
    end)

    t.test("limiting one subaction preserves another on the shared route", function()
        local gate, advance = makeGate(10, 1, function()
            return true
        end)
        local player = {}
        t.expect.truthy(gate:dispatch(player, "Interacao", "Coletar"))
        local accepted, reason = gate:dispatch(player, "Interacao", "Coletar")
        t.expect.falsy(accepted)
        t.expect.equal(reason, "route_rate_limited")
        t.expect.truthy(gate:dispatch(player, "Interacao", "Consultar"))
        advance(1)
        t.expect.truthy(gate:dispatch(player, "Interacao", "Coletar"))
    end)

    t.test("unknown and known subactions share the global budget for one player", function()
        local gate = makeGate(1, 1, function()
            return true
        end)
        local player = {}
        t.expect.falsy(gate:dispatch(player, "Interacao", "Desconhecida"))
        local accepted, reason = gate:dispatch(player, "Interacao", "Coletar")
        t.expect.falsy(accepted)
        t.expect.equal(reason, "rate_limited")
        t.expect.truthy(gate:dispatch({}, "Interacao", "Coletar"))
    end)
end
