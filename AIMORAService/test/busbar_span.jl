# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module BusbarSpanTests
using AIMORAProject, AIMORAService, Test

@testset "Explicit busbar contacts on $(ac ? "LP-2" : "a blank circuit")" for ac in (false,true)
    mktempdir() do root
        path = joinpath(root,"bus.aimora.yaml")
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        if ac
            cp(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples",
                "core","industrial_feeder","pump_station.aimora.yaml"),path)
            chmod(path,0o600)
        end
        open_saved() = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        stage = ac ? open_saved() : send("project.create",Dict("path"=>path,"name"=>"Bus","mode"=>"circuit"))
        pid = stage["project_id"]
        function edit(op, ids=String[], points=[]; attrs=Dict())
            result = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>op,"semantic_ids"=>ids,
                "points"=>points,"attributes"=>attrs))
            @test result["status"] == "accepted"
            stage = result
        end
        panel() = edit("view.switch";attrs=Dict("view_id"=>"model.panel"))
        ac && panel()
        view = stage["drawing_view_id"]
        family = "aimora://catalog/system/power.busbar@1.0.0"
        models = stage["equipment_library"][family]["models"]
        mode = ac ? "ac" : "dc"
        @test [m["id"] for m in models] == ["busbar.$mode.single","busbar.$mode.span"]
        @test last(models)["snap_role"] == "tap1"
        function place(entry,point; attrs=Dict{String,Any}())
            prior = Set(row["owner_id"] for row in stage["equipment"])
            attrs["catalog_id"] = entry
            edit("equipment.place",[entry],[point];attrs)
            only(row["owner_id"] for row in stage["equipment"] if !(row["owner_id"] in prior))
        end
        bus = place(family,[200,450];attrs=Dict{String,Any}("model_id"=>last(models)["id"],
            "model_version"=>last(models)["version"],"snap_terminal"=>true))
        scene() = stage["drawing_scene"]
        symbol(owner,s=scene()) = only(i for i in s["symbol_instances"] if i["owner_id"] == owner)
        pin(id,s=scene()) = only(p for item in s["symbol_instances"] for p in item["electrical_ports"] if p["id"] == id)
        taps = [bus * ".tap$i" for i in 1:5]
        @test [pin(t)["point"] for t in taps] == [[x,450] for x in 200:50:400]
        @test all(t -> pin(t)["open"],taps)
        load(x) = place("aimora://catalog/system/load.static@1.0.0",[x,530])
        terminals = [only(symbol(load(x))["electrical_ports"])["id"] for x in (200,400)]
        wire(a,b) = edit("conductor.connect",[a,b],[pin(a)["point"],pin(b)["point"]])
        # A wire crossing the bar between contacts remains an independent net.
        crossing = [only(symbol(place("aimora://catalog/system/load.static@1.0.0",
            [275,y]))["electrical_ports"])["id"] for y in (385,535)]
        wire(crossing...)
        @test all(t -> pin(t)["open"],taps)
        wire(taps[1],terminals[1])
        before = send("project.describe",Dict("project_id"=>pid))
        @test_throws ServiceError edit("modify.erase",[bus])
        @test_throws ServiceError wire(taps[1],terminals[2])
        @test_throws ServiceError wire(taps[2],taps[4])
        @test send("project.describe",Dict("project_id"=>pid)) == before
        prior = scene()
        wire(terminals[2],taps[5])
        both = scene()
        @test edit("edit.undo")["drawing_scene"] == prior
        @test edit("edit.redo")["drawing_scene"] == both
        function check(s=scene())
            @test all(t -> pin(t,s)["open"],taps[2:4])
            nodes = String[]
            for id in (taps[1],taps[5],terminals...)
                @test !pin(id,s)["open"]
                route = only(i for i in s["items"] if haskey(i,"electrical_node") &&
                    first(i["points"]) == pin(id,s)["point"])
                push!(nodes,route["electrical_node"])
            end
            return only(unique(nodes))
        end
        node = check()
        function inspect_taps()
            doc = send("inspector.describe",Dict("project_id"=>pid,"view_id"=>view,
                "asset_id"=>bus,"projection_id"=>symbol(bus)["projection_id"]))["values"]
            @test doc["model.id"]["value"] == "busbar.$mode.span"
            @test doc["model.definition_sha256"]["value"] == last(models)["definition_sha256"]
            for i in 1:5
                @test endswith(doc["terminal.tap$i"]["value"],i in (1,5) ? node : "open")
            end
        end
        inspect_taps()
        edit("modify.move",[bus],[[0,0],[0,-10]])
        @test check() == node
        moved = scene()
        edit("modify.scale",[bus],[[300,440]];attrs=Dict("factor"=>"1.5"))
        @test pin(first(taps))["point"] == [150,440]
        @test check() == node
        scaled = scene()
        @test edit("edit.undo")["drawing_scene"] == moved
        @test edit("edit.redo")["drawing_scene"] == scaled
        edit("modify.rotate_quarter",[bus],[[300,440]])
        @test check() == node
        @test pin(first(taps))["point"][1] == 300
        @test edit("edit.undo")["drawing_scene"] == scaled
        function plot()
            model = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "plot_view"=>view))["scene"]
            @test check(model) == node
            @test symbol(bus,model) == symbol(bus)
            ac || return
            sheets = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
            @test length(sheets) == 2
            scenes = [only(p["scene"]["paper"]["viewports"])["model"] for p in sheets]
            @test all(s -> any(i -> get(i,"text","") == "85 m",s["items"]),scenes)
            @test check(last(scenes)) == node
        end
        plot()
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        ac && panel()
        view = stage["drawing_view_id"]
        @test check() == node
        @test scene() == scaled
        plot()
        inspect_taps()
        project = open_project(path).value.project
        attached = Set(c.port.value for c in project.graphs.physical_connections if c.node.value == node)
        separate = only(unique([c.node.value for c in project.graphs.physical_connections
            if c.port.value in crossing]))
        @test separate != node
        @test attached == Set([taps[1],taps[5],terminals...])
    end
end
end
