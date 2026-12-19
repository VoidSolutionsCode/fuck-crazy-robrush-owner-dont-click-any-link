local Policy = require(game.ServerStorage.AntiCheat.CharacterIntegrityPolicy)

local settings = {
    maxSampleGap = 0.8, inversionSeconds = 1, invertedUpDot = -0.7,
    seatRecoverySeconds = 0.5, maxJumpRise = 12, jumpObservationSeconds = 0.5,
    insideSeconds = 0.5, maxReliablePingMs = 250,
}

local function sample(at, position, mode, upDot, ping)
    return { at=at, session="character", position=position, mode=mode or "ground",
        upDot=upDot or 1, pingMs=ping, support="floor", supportFrame=CFrame.identity }
end

local function sequence(rows)
    local policy, state, findings = Policy.new(settings), nil, {}
    for _, row in ipairs(rows) do
        local emitted
        state, emitted = policy:observe(state,row[1],row[2])
        for _, finding in ipairs(emitted) do table.insert(findings,finding) end
    end
    return findings
end

return function(t)
    t.test("sustained inversion on foot survives ground to air transition",function()
        local rows = {}
        for i=0,6 do
            local mode=if i < 3 then "ground" else "air"
            rows[#rows+1]={sample(i*0.25,Vector3.new(0,3,0),mode,-1,30)}
        end
        local hits=sequence(rows)
        t.expect.equal(#hits,1)
        t.expect.equal(hits[1].reason,"character_inverted")
        t.expect.equal(hits[1].network,"normal")
    end)

    t.test("inverted seats and the immediate exit window are not findings",function()
        local rows = {}
        for i=0,8 do rows[#rows+1]={sample(i*0.25,Vector3.new(0,3,0),"seat",-1,30)} end
        rows[#rows+1]={sample(2.25,Vector3.new(0,3,0),"air",-1,30)}
        rows[#rows+1]={sample(2.5,Vector3.new(0,3,0),"ground",-1,30)}
        rows[#rows+1]={sample(2.75,Vector3.new(0,3,0),"ground",1,30)}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("authorized motion and an unclassified recovery clear orientation continuity",function()
        local rows={{sample(0,Vector3.zero,"ground",-1,30)},{sample(0.5,Vector3.zero,"ground",-1,30)},
            {sample(1,Vector3.zero,"authorized",-1,30)},{sample(1.5,Vector3.zero,"uncertain",-1,30)},
            {sample(2,Vector3.zero,"ground",1,30)}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("a prolonged inversion cannot disappear into uncertain Humanoid states",function()
        local rows = {}
        for i=0,11 do
            local mode = if i % 2 == 0 then "ground" else "uncertain"
            rows[#rows+1] = {sample(i*.25,Vector3.zero,mode,-1,35)}
        end
        local hits = sequence(rows)
        t.expect.equal(#hits,1)
        t.expect.equal(hits[1].reason,"character_unclassified_inversion")
    end)

    t.test("a brief unclassified ragdoll followed by recovery emits no inversion",function()
        local rows = {}
        for i=0,3 do rows[#rows+1]={sample(i*.25,Vector3.zero,"uncertain",-1,35)} end
        rows[#rows+1]={sample(1,Vector3.zero,"ground",1,35)}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("high server-measured latency retains the observation with degraded quality",function()
        local rows={}
        for i=0,6 do rows[#rows+1]={sample(i*0.25,Vector3.zero,"ground",-1,350)} end
        local hits=sequence(rows)
        t.expect.equal(#hits,1)
        t.expect.equal(hits[1].reason,"character_inverted")
        t.expect.equal(hits[1].network,"degraded")
        t.expect.equal(hits[1].pingMs,350)
    end)

    t.test("missing latency is recorded as unknown rather than assumed normal",function()
        local rows={}
        for i=0,6 do rows[#rows+1]={sample(i*0.25,Vector3.zero,"ground",-1,nil)} end
        local hits=sequence(rows)
        t.expect.equal(hits[1].network,"unknown")
    end)

    t.test("a jump height within the declared gameplay profile is accepted",function()
        local rows={{sample(0,Vector3.new(0,3,0))},{sample(.25,Vector3.new(0,3,0))},
            {sample(.5,Vector3.new(0,9,0),"air")},{sample(.75,Vector3.new(0,11,0),"air")},
            {sample(1,Vector3.new(0,8,0),"air")},{sample(1.25,Vector3.new(0,3,0))}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("a sustained rise above the declared jump envelope records its takeoff-relative height",function()
        local rows={{sample(0,Vector3.new(0,3,0))},{sample(.25,Vector3.new(0,3,0))},
            {sample(.5,Vector3.new(0,18,0),"air")},{sample(.75,Vector3.new(0,22,0),"air")},
            {sample(1,Vector3.new(0,24,0),"air")}}
        local hits=sequence(rows)
        t.expect.equal(#hits,1)
        t.expect.equal(hits[1].reason,"jump_height_discrepancy")
        t.expect.equal(hits[1].observed,21)
    end)

    t.test("a single high sample followed by a correction does not report high jump",function()
        local rows={{sample(0,Vector3.new(0,3,0))},{sample(.25,Vector3.new(0,3,0))},
            {sample(.5,Vector3.new(0,48,0),"air")},{sample(.75,Vector3.new(0,7,0),"air")},
            {sample(1,Vector3.new(0,3,0))}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("falling below the takeoff altitude produces no high-jump finding",function()
        local rows={{sample(0,Vector3.new(0,80,0))},{sample(.25,Vector3.new(0,80,0))},
            {sample(.5,Vector3.new(0,65,0),"air")},{sample(.75,Vector3.new(0,30,0),"air")},
            {sample(1,Vector3.new(0,-50,0),"air")}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("moving supports are not used as stable takeoff references",function()
        local a=sample(0,Vector3.new(0,3,0))
        local b=sample(.25,Vector3.new(0,6,0))
        b.supportFrame=CFrame.new(0,3,0)
        local rows={{a},{b},{sample(.5,Vector3.new(0,35,0),"air")},
            {sample(.75,Vector3.new(0,40,0),"air")},{sample(1,Vector3.new(0,42,0),"air")}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("long sample gaps cannot establish solid crossing evidence",function()
        local rows={{sample(0,Vector3.zero)},{sample(2,Vector3.new(10,0,0)),{crossed="wall"}}}
        t.expect.equal(#sequence(rows),0)
    end)

    t.test("solid crossing is retained with network context",function()
        local rows={{sample(0,Vector3.zero,"ground",1,40)},
            {sample(.25,Vector3.new(10,0,0),"air",1,400),{crossed="wall"}}}
        local hits=sequence(rows)
        t.expect.equal(hits[1].reason,"character_solid_crossing")
        t.expect.equal(hits[1].network,"degraded")
        t.expect.equal(hits[1].pingMs,400)
    end)

    t.test("repeated occupation inside a known solid produces one finding",function()
        local rows={{sample(0,Vector3.zero)}}
        for i=1,6 do rows[#rows+1]={sample(i*.25,Vector3.one),{inside="wall"}} end
        local hits=sequence(rows)
        t.expect.equal(#hits,1)
        t.expect.equal(hits[1].reason,"character_inside_solid")
    end)

    t.test("authorized transit cannot produce a crossing finding",function()
        local rows={{sample(0,Vector3.zero)},{sample(.25,Vector3.new(50,0,0),"authorized"),{crossed="wall"}},
            {sample(.5,Vector3.new(50,0,0),"ground")}}
        t.expect.equal(#sequence(rows),0)
    end)
end
