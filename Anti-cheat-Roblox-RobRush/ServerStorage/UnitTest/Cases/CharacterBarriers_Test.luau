local Barriers = require(game.ServerStorage.AntiCheat.CharacterBarriers)

local function fixture(test)
    local folder=Instance.new("Folder")
    folder.Name="CharacterBarrierTest"
    folder.Parent=workspace
    local block=Instance.new("Part")
    block.Name="Solid"
    block.Anchored=true
    block.Size=Vector3.new(4,12,12)
    block.Position=Vector3.new(700,200,700)
    block.Parent=folder
    local probe=Barriers.new()
    probe:register(block)
    local ok, failure=pcall(test,probe,block,folder)
    folder:Destroy()
    assert(ok,failure)
end

local function terrainFixture(test)
    local terrain=workspace.Terrain
    local center=Vector3.new(2048,1024,2048)
    local region=Region3.new(center-Vector3.one*16,center+Vector3.one*16)
    local initial=terrain:ReadVoxelChannels(region,4,{"SolidMaterialIndex","SolidOccupancy","LiquidOccupancy"})


    for x=1,8 do
        for y=1,8 do
            for z=1,8 do
                assert(initial.SolidOccupancy[x][y][z]==0 and initial.LiquidOccupancy[x][y][z]==0,
                    "The Terrain test area must be empty")
            end
        end
    end
    local probe=Barriers.new()
    probe:registerTerrainRegion(region)
    local ok,failure=pcall(function()
        terrain:FillRegion(region,4,Enum.Material.Rock)
        task.wait(.1)
        test(probe,terrain,region,center)
    end)
    terrain:WriteVoxelChannels(region,4,{
        SolidMaterialIndex=initial.SolidMaterialIndex,
        SolidOccupancy=initial.SolidOccupancy,
        LiquidOccupancy=initial.LiquidOccupancy,
    })
    task.wait(.1)
    assert(ok,failure)
end

return function(t)
    t.test("solid Terrain core is detected without relying on world height",function()
        terrainFixture(function(probe,terrain,_,center)
            t.expect.equal(probe:inspect(nil,center,"Default").inside,terrain)
            t.expect.equal(probe:inspect(nil,center+Vector3.yAxis*15,"Default").inside,nil)
            t.expect.equal(probe:inspect(nil,center-Vector3.yAxis*25,"Default").inside,nil)
        end)
    end)

    t.test("a path through a thick registered Terrain solid is observed",function()
        terrainFixture(function(probe,terrain,_,center)
            local result=probe:inspect(center+Vector3.yAxis*24,center-Vector3.yAxis*24,"Default")
            t.expect.equal(result.crossed,terrain)
        end)
    end)

    t.test("an actual excavated underground tunnel and empty cave are accepted",function()
        terrainFixture(function(probe,terrain,_,center)
            local tunnel=Region3.new(center-Vector3.new(16,8,8),center+Vector3.new(16,8,8))
            terrain:FillRegion(tunnel,4,Enum.Material.Air)
            task.wait(.1)
            local result=probe:inspect(center-Vector3.xAxis*24,center+Vector3.xAxis*24,"Default")
            t.expect.equal(result.crossed,nil)
            t.expect.equal(probe:inspect(nil,center,"Default").inside,nil)
        end)
    end)

    t.test("unregistered Terrain is outside the inspection contract",function()
        terrainFixture(function(probe,_,region,center)
            probe:unregisterTerrainRegion(region)
            t.expect.equal(probe:inspect(nil,center,"Default").inside,nil)
            t.expect.equal(probe:inspect(center-Vector3.yAxis*24,center+Vector3.yAxis*24,"Default").crossed,nil)
        end)
    end)
    t.test("a full path through a registered wall intersects solid geometry",function()
        fixture(function(probe,block)
            local point=block.Position
            local result=probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default")
            t.expect.equal(result.crossed,block)
            t.expect.equal(result.inside,nil)
        end)
    end)

    t.test("an underground passage outside the registered solid remains clear",function()
        fixture(function(probe,block)
            local point=block.Position-Vector3.yAxis*9
            local result=probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default")
            t.expect.equal(result.crossed,nil)
            t.expect.equal(result.inside,nil)
        end)
    end)

    t.test("a vertical path through registered solid floor is observed",function()
        fixture(function(probe,block)
            probe:unregister(block)
            block.Size=Vector3.new(12,4,12)
            probe:register(block)
            local at=block.Position
            t.expect.equal(probe:inspect(at+Vector3.yAxis*8,at-Vector3.yAxis*8,"Default").crossed,block)
        end)
    end)

    t.test("occupying the center of a solid is distinguished from a surface contact",function()
        fixture(function(probe,block)
            local at=block.Position
            t.expect.equal(probe:inspect(nil,at,"Default").inside,block)
            t.expect.equal(probe:inspect(nil,at+Vector3.xAxis*2,"Default").inside,nil)
        end)
    end)

    t.test("a path around the edge of a wall is unobstructed",function()
        fixture(function(probe,block)
            local point=block.Position+Vector3.zAxis*7
            t.expect.equal(probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default").crossed,nil)
        end)
    end)

    t.test("a modified or noncollidable barrier cannot establish a static crossing",function()
        fixture(function(probe,block)
            local point=block.Position
            block.CanCollide=false
            t.expect.equal(probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default").crossed,nil)
            block.CanCollide=true
            block.Position+=Vector3.zAxis
            t.expect.equal(probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default").crossed,nil)
        end)
    end)

    t.test("unregistered geometry does not become a protected barrier",function()
        fixture(function(probe,block)
            local point=block.Position
            probe:unregister(block)
            t.expect.equal(probe:inspect(point-Vector3.xAxis*8,point+Vector3.xAxis*8,"Default").crossed,nil)
        end)
    end)
end
