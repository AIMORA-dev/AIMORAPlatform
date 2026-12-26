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
            bus_id = symbol(bus,s)["geometry_id"]
            bar = only(g for g in s["symbol_geometries"] if g["geometry_id"] == bus_id)
            marks = sort([m for m in bar["primitives"] if m["kind"] == "circle"];
                by = m -> first(only(m["points"])))
            @test length(marks) == 5
            for (id, mark) in zip(taps,marks)
                free = pin(id,s)["open"]
                @test (mark["fill_color"] == "#00000000") == free
                @test (mark["stroke_width"] >= 2 * only(mark["radii"])) == !free
            end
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

@testset "Explicit conversion of the LP-2 board preserves existing ways" begin
    mktempdir() do root
        path = joinpath(root,"panel.aimora.yaml")
        cp(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples",
            "core","industrial_feeder","pump_station.aimora.yaml"),path)
        chmod(path,0o600)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        open_saved() = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        stage = open_saved()
        pid = stage["project_id"]
        function edit(op, ids=String[], points=[]; attrs=Dict())
            result = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>op,"semantic_ids"=>ids,
                "points"=>points,"attributes"=>attrs))
            @test result["status"] == "accepted"
            stage = result
        end
        panel() = edit("view.switch";attrs=Dict("view_id"=>"model.panel"))
        scene() = stage["drawing_scene"]
        original = open_project(path).value.project
        overview = scene()
        panel()
        line = "line.panel.distribution"
        node = "node.distribution"
        lead = "wire.panel.Q30.outgoing"
        baseline = scene()
        taps(s=scene()) = [only(i["electrical_ports"]) for i in s["symbol_instances"]
            if get(i,"bus_section","") == line]
        @test isempty(taps())
        @test_throws ServiceError edit("busbar.convert",[line,"wire.panel.Q30.incoming"])
        @test_throws ServiceError edit("busbar.add_taps",[line],[[140,223]])
        @test edit("busbar.convert",[line,lead])["invalidations"] == ["views"]
        @test all(t -> t["id"] == node && !t["open"], taps())
        @test sort([t["point"][1] for t in taps()]) == [75,210,350,465,575]
        @test count(r -> get(r,"electrical_node","") == node, scene()["items"]) == 6
        converted = scene()
        @test edit("edit.undo")["drawing_scene"] == baseline
        @test edit("edit.redo")["drawing_scene"] == converted
        before = send("project.describe",Dict("project_id"=>pid))
        @test_throws ServiceError edit("busbar.convert",[line,lead])
        @test_throws ServiceError edit("busbar.add_taps",[line],[[140,223],[210,223]])
        @test_throws ServiceError edit("busbar.add_taps",[line],[[140,222]])
        @test_throws ServiceError edit("busbar.add_taps",[line],[[640,223]])
        @test_throws ServiceError edit("modify.erase",[line])
        @test_throws ServiceError edit("modify.move",[line],[[0,0],[0,20]])
        @test send("project.describe",Dict("project_id"=>pid)) == before
        run = Dict{String,Any}("first_x"=>"140","count"=>2,"spacing"=>"140")
        @test_throws ServiceError edit("busbar.add_taps",[line]; attrs=merge(run,Dict("spacing"=>"0")))
        edit("busbar.add_taps",[line];attrs=run)
        @test count(t -> t["open"], taps()) == 2
        @test edit("edit.undo")["drawing_scene"] == converted
        edit("edit.redo")
        breaker = "aimora://catalog/system/switching.circuit_breaker@1.0.0"
        placed = edit("equipment.place",[breaker],[[140,266]];attrs=Dict("catalog_id"=>breaker,"rotation"=>90))
        owner = placed["selected_equipment_id"]
        incoming = owner * ".incoming"
        pin = only(p for i in scene()["symbol_instances"] if i["owner_id"] == owner
            for p in i["electrical_ports"] if p["id"] == incoming)
        @test_throws ServiceError edit("conductor.connect",[node,incoming],[[141,223],pin["point"]])
        edit("conductor.connect",[node,incoming],[[140,223],pin["point"]])
        function check(s)
            @test length(taps(s)) == 7
            geometry(open) = unique(i["geometry_id"] for i in s["symbol_instances"]
                if get(i,"bus_section","") == line && only(i["electrical_ports"])["open"] == open)
            @test only(geometry(true)) != only(geometry(false))
            joined = only(geometry(false))
            dot = only(only(g for g in s["symbol_geometries"] if g["geometry_id"] == joined)["primitives"])
            @test dot["stroke_width"] >= 2 * only(dot["radii"])
            @test any(i -> get(i,"text","") == "Bus dot joined, ring free",s["items"])
            for i in s["symbol_instances"]
                get(i,"bus_section","") == line || continue
                pin = only(i["electrical_ports"])
                @test i["transform"][5:6] == pin["point"]
                @test i["transform"][1] == (pin["open"] ? 2.5 : 1.0)
            end
            @test only(t["point"] for t in taps(s) if t["open"]) == [280,223]
            @test count(r -> get(r,"electrical_node","") == node, s["items"]) == 7
            @test any(i -> get(i,"text","") == "SPARE",s["items"])
            @test any(i -> get(i,"text","") == "Q1\nOPEN",s["items"])
            @test count(i -> get(i,"text","") == "Visual-only equipment.",s["items"]) == 1
            @test !any(i -> occursin("visual only", get(i,"text","")),s["items"])
            @test any(i -> get(i,"text","") == "LP-2   /   400 V",s["items"])
        end
        check(scene())
        saved = scene()
        edit("modify.erase",["text.panel.limit2"])
        @test any(i -> get(i,"text","") == "Q1\nOPEN\nvisual only",scene()["items"])
        @test edit("edit.undo")["drawing_scene"] == saved
        replace = Dict{String,Any}("first_x"=>"260","count"=>3,"spacing"=>"20","replace_unused"=>true)
        @test_throws ServiceError edit("busbar.add_taps",[line]; attrs=merge(replace,Dict("first_x"=>"140")))
        edit("busbar.add_taps",[line];attrs=replace)
        @test sort([t["point"][1] for t in taps() if t["open"]]) == [260,280,300]
        @test count(t -> !t["open"], taps()) == 6
        @test edit("edit.undo")["drawing_scene"] == saved
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == saved
        check(scene())
        sheets = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
        @test length(sheets) == 2
        plots = [only(p["scene"]["paper"]["viewports"])["model"] for p in sheets]
        check(last(plots))
        @test all(s -> any(i -> get(i,"text","") == "85 m",s["items"]),plots)
        project = open_project(path).value.project
        @test all(c -> c in project.graphs.physical_connections,original.graphs.physical_connections)
        @test all(r -> r in project.drawings.routes,original.drawings.routes)
        @test only(c.node.value for c in project.graphs.physical_connections if c.port.value == incoming) == node
        @test !any(c -> c.port.value == owner * ".outgoing",project.graphs.physical_connections)
        board(s=scene()) = only(i for i in s["items"] if i["owner_id"] == line)
        @test board()["can_extend_board"]
        @test board()["points"] == [[57,223],[593,223]]
        extend = Dict{String,Any}("extend_board"=>true)
        function refused(points, attrs)
            old = send("project.describe",Dict("project_id"=>pid))
            @test_throws ServiceError edit("busbar.add_taps",[line],points;attrs)
            @test send("project.describe",Dict("project_id"=>pid)) == old
        end
        refused([[45,223]],Dict())
        refused([[605,223]],Dict("extend_board"=>1))
        refused([[45,224]],extend)
        refused([[633,223]],extend) # The graphic rail is not a tap.
        refused([[605,223],[140,223]],extend)
        for stroke in ([[600,223],[620,223]], [[595,223],[595,240]], [[604,215],[606,231]])
            edit("draw.line",String[],stroke)
            refused([[605,223]],extend)
            @test edit("edit.undo")["drawing_scene"] == saved
        end
        # The rail at X=633 can cross the interior without becoming a tap.
        edit("busbar.add_taps",[line],[[640,223]];attrs=extend)
        @test board()["points"] == [[57,223],[640,223]]
        @test only(i["points"] for i in scene()["items"] if i["owner_id"] == "line.panel.rail") ==
            [[633,75],[633,530]]
        @test !any(t->t["point"]==[633,223],taps())
        for flag in (false,true)
            refused([[633,223]],Dict("extend_board"=>flag))
        end
        @test edit("edit.undo")["drawing_scene"] == saved
        zero = Dict{String,Any}("first_x"=>"-0","count"=>1,"spacing"=>"0","extend_board"=>true)
        edit("busbar.add_taps",[line];attrs=zero)
        @test signbit(board()["points"][1][1])
        refused([],merge(zero,Dict("first_x"=>"0")))
        @test length(taps()) == 8
        @test edit("edit.undo")["drawing_scene"] == saved
        for (x,expected) in ((45,[[45,223],[593,223]]),(605,[[57,223],[605,223]]))
            edit("busbar.add_taps",[line],[[x,223]];attrs=extend)
            @test board()["points"] == expected
            @test edit("edit.undo")["drawing_scene"] == saved
        end
        edit("modify.reverse_path",[line])
        @test board()["points"] == [[593,223],[57,223]]
        edit("busbar.add_taps",[line],[[605,223],[45,223]];attrs=extend)
        @test board()["points"] == [[605,223],[45,223]]
        reversed = scene()
        edit("edit.undo")
        @test edit("edit.redo")["drawing_scene"] == reversed
        edit("edit.undo")
        @test board()["points"] == [[593,223],[57,223]]
        @test edit("edit.undo")["drawing_scene"] == saved
        expansion = Dict("first_x"=>"45","count"=>2,"spacing"=>"560","extend_board"=>true)
        renew = merge(extend,Dict("replace_unused"=>true))
        edit("busbar.add_taps",[line],[[45,223],[280,223],[605,223]];attrs=renew)
        @test all(t -> t in taps(), taps(saved))
        @test board()["points"] == [[45,223],[605,223]]
        @test edit("edit.undo")["drawing_scene"] == saved
        edit("busbar.add_taps",[line];attrs=merge(expansion,renew))
        @test sort([t["point"][1] for t in taps() if t["open"]]) == [45,605]
        @test all(t -> t["open"] || t in taps(), taps(saved))
        @test edit("edit.undo")["drawing_scene"] == saved
        @test edit("busbar.add_taps",[line];attrs=expansion)["invalidations"] == ["views"]
        @test board()["points"] == [[45,223],[605,223]]
        @test all(t->t in taps(),taps(saved))
        @test all(t->t["id"]==node,taps())
        @test sort([t["point"][1] for t in taps() if t["open"]]) == [45,280,605]
        extended = scene()
        @test edit("edit.undo")["drawing_scene"] == saved
        @test edit("edit.redo")["drawing_scene"] == extended
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == extended
        pages = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
        @test board(only(last(pages)["scene"]["paper"]["viewports"])["model"])["points"] == [[45,223],[605,223]]
        after = open_project(path).value.project
        @test after.graphs.physical_connections == project.graphs.physical_connections
        @test after.drawings.routes == project.drawings.routes
        @test after.drawings.labels == project.drawings.labels
        @test after.asset_library == project.asset_library
        @test all(p->p in after.drawings.projections,project.drawings.projections)

        contacts(s=scene()) = Dict(i["projection_id"] => i for i in s["symbol_instances"]
            if get(i,"bus_section","") == line)
        tap_at(x) = only(id for (id,i) in contacts() if only(i["electrical_ports"])["point"] == [x,223])
        target = tap_at(280)
        wired = tap_at(140)
        @test contacts()[target]["movable_tap_x"] == "280"
        @test !haskey(contacts()[wired],"movable_tap_x")
        function reject_move(id,x; revision=stage["revision"], extra=Dict())
            before = send("project.describe",Dict("project_id"=>pid))
            @test_throws ServiceError send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>revision,"transaction_id"=>string(gensym(:move)),
                "operation"=>"busbar.move_tap","semantic_ids"=>[line,id],"points"=>[],
                "attributes"=>merge(Dict("x"=>x),extra)))
            @test send("project.describe",Dict("project_id"=>pid)) == before
        end
        move_tap(x) = edit("busbar.move_tap",[line,target];attrs=Dict("x"=>x))
        reject_move(wired,"260")
        reject_move(lead,"260")
        for x in ("44","606","45","140","280.0","",280)
            reject_move(target,x)
        end
        reject_move(target,"260";extra=Dict("extend_board"=>true))
        for stroke in ([[250,200],[250,240]], [[245,223],[251,223]])
            edit("draw.line",String[],stroke)
            reject_move(target,"250")
            @test edit("edit.undo")["drawing_scene"] == extended
        end
        edit("draw.line",String[],[[280,200],[280,240]])
        reject_move(target,"260")
        @test edit("edit.undo")["drawing_scene"] == extended
        edit("busbar.add_taps",[line],[[640,223]];attrs=extend)
        reject_move(target,"633")
        @test edit("edit.undo")["drawing_scene"] == extended
        edit("busbar.add_taps",[line];attrs=zero)
        reject_move(target,"0")
        reject_move(target,"-0")
        reject_move(tap_at(0),"0")
        @test edit("edit.undo")["drawing_scene"] == extended
        old_revision = stage["revision"]
        @test move_tap("260.125")["invalidations"] == ["views"]
        @test tap_at(260.125) == target
        @test contacts()[target]["movable_tap_x"] == "260.125"
        @test board() == board(extended)
        @test all(id == target || contacts()[id] == i for (id,i) in contacts(extended))
        moved = scene()
        reject_move(target,"250";revision=old_revision)
        @test edit("edit.undo")["drawing_scene"] == extended
        @test edit("edit.redo")["drawing_scene"] == moved
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == moved
        final = open_project(path).value.project
        @test final.graphs == after.graphs
        @test final.drawings.routes == after.drawings.routes
        @test final.drawings.labels == after.drawings.labels
        @test final.drawings.entities == after.drawings.entities
        @test final.asset_library == after.asset_library
        prior_tap = drawing_record(after.drawings,ProjectId(target))
        new_tap = drawing_record(final.drawings,ProjectId(target))
        @test new_tap.semantic_projection == prior_tap.semantic_projection
        @test_throws SemanticValidationError AIMORAProject._apply_patch(after,ReplaceDrawingRecordPatch(new_tap))
        for (locked_id,code) in ((prior_tap.identity.id,:locked_section_tap),(prior_tap.bus_section,:locked_section))
            lock = DrawingLock(ObjectIdentity(ProjectId("user.lock")),locked_id,[DrawingPositionLock],
                prior_tap.provenance;reason="Reviewed contact position")
            locked,_ = AIMORAProject._apply_patch(after,AddDrawingRecordPatch(lock))
            validate_project(locked)
            try
                plan_bus_section_tap_move(locked,ProjectId("action.move"),prior_tap.view,
                    prior_tap.bus_section,prior_tap.identity.id,new_tap.position.x;
                    terminal_offsets=AIMORAService._drafting_projection_terminal_offsets)
                @test false
            catch e
                @test e isa SemanticValidationError && e.code == code
            end
        end
        @test new_tap.position.x == parse_exact_decimal("260.125")
        @test all(p.identity.id.value == target || p in final.drawings.projections
            for p in after.drawings.projections)

        confirmed = Dict("confirmed"=>true)
        function reject_removal(ids; attrs=confirmed, revision=stage["revision"], points=[])
            before = send("project.describe",Dict("project_id"=>pid))
            @test_throws ServiceError send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>revision,"transaction_id"=>string(gensym(:remove)),
                "operation"=>"busbar.remove_tap","semantic_ids"=>ids,"points"=>points,"attributes"=>attrs))
            @test send("project.describe",Dict("project_id"=>pid)) == before
        end
        selected = [line,target]
        @test contacts()[target]["can_remove_tap"]
        @test !haskey(contacts()[wired],"can_remove_tap")
        for attrs in (Dict(), Dict("confirmed"=>false), Dict("confirmed"=>1),
                Dict("confirmed"=>"true"), merge(confirmed,Dict("extend_board"=>true)))
            reject_removal(selected; attrs)
        end
        for ids in ([line], [line,wired], [line,lead], [line,target,wired], [target,line])
            reject_removal(ids)
        end
        reject_removal(selected;points=[[280,223]])
        prior = stage["revision"]
        edit("draw.line",String[],[[250,223],[270,223]])
        reject_removal(selected)
        @test edit("edit.undo")["drawing_scene"] == moved
        reject_removal(selected;revision=prior)
        @test edit("busbar.remove_tap",selected;attrs=confirmed)["invalidations"] == ["views"]
        removed = scene()
        @test board() == board(moved)
        @test contacts() == filter(kv -> first(kv) != target, contacts(moved))
        reject_removal(selected)
        @test edit("edit.undo")["drawing_scene"] == moved
        @test edit("edit.redo")["drawing_scene"] == removed
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == removed
        remaining = open_project(path).value.project
        @test remaining.graphs.nodes == final.graphs.nodes
        @test remaining.graphs.ports == final.graphs.ports
        @test remaining.graphs.physical_connections == final.graphs.physical_connections
        @test collect(remaining.graphs.view_projections) == [v for v in final.graphs.view_projections
            if v.identity.id != new_tap.semantic_projection]
        @test collect(remaining.drawings.projections) == [p for p in final.drawings.projections
            if p.identity.id != new_tap.identity.id]
        @test remaining.drawings.routes == final.drawings.routes
        @test remaining.drawings.labels == final.drawings.labels
        @test remaining.drawings.entities == final.drawings.entities
        @test remaining.asset_library == final.asset_library

        # A way is one edit. Only the incoming terminal joins the existing node.
        edit("busbar.add_taps",[line],[[280,223]])
        bay = tap_at(280)
        ids = [line,bay]
        @test contacts()[bay]["can_start_bay"]
        @test !haskey(contacts()[wired],"can_start_bay")
        session = state.semantic_edit_providers[pid].commit.session
        function reject_bay(selection=ids; attrs=confirmed, revision=stage["revision"], points=[])
            before = session.revision
            history = session.history
            stacks = (copy(history.undo),copy(history.redo),history.retained_bytes)
            @test_throws ServiceError send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>revision,"transaction_id"=>string(gensym(:bay)),
                "operation"=>"busbar.start_bay","semantic_ids"=>selection,"points"=>points,"attributes"=>attrs))
            @test session.revision === before
            @test (history.undo,history.redo,history.retained_bytes) == stacks
        end
        for attrs in (Dict(),Dict("confirmed"=>false),Dict("confirmed"=>1),merge(confirmed,Dict("closed"=>true)))
            reject_bay(; attrs)
        end
        for selection in ([line], [line,wired], [line,lead], [line,bay,wired], [bay,line])
            reject_bay(selection)
        end
        reject_bay(;points=[[280,223]])
        before_bay = scene()
        previous = stage["revision"]
        for y in (223,240,266,276)
            edit("draw.line",String[],[[235,y],[330,y]])
            reject_bay()
            @test edit("edit.undo")["drawing_scene"] == before_bay
        end
        reject_bay(;revision=previous)
        base = session.revision
        tap = drawing_record(base.project.drawings,ProjectId(bay))
        for id in (tap.identity.id,tap.bus_section)
            lock = DrawingLock(ObjectIdentity(ProjectId("user.lock")),id,[DrawingPositionLock],
                tap.provenance;reason="Reviewed contact position")
            locked,_ = AIMORAProject._apply_patch(base.project,AddDrawingRecordPatch(lock))
            validate_project(locked)
            session.revision = AIMORAProject.initial_revision(locked,base.source_hash,
                AIMORAProject.project_resolved_hash(locked),base.provenance)
            try
                reject_bay(;revision=drafting_revision(session))
            finally
                session.revision = base
            end
        end
        layer = drawing_record(base.project.drawings,tap.layer)
        hidden = DrawingLayer(ObjectIdentity(ProjectId("user.hidden")),layer.document,
            "Hidden notes",tap.provenance;visible=false)
        with_layer,_ = AIMORAProject._apply_patch(base.project,AddDrawingRecordPatch(hidden))
        for (layer_id,x,text) in ((hidden.identity.id,295,"Note"),(tap.layer,196,"WWWWWWWWW"))
            label = DrawingLabel(ObjectIdentity(ProjectId("user.note")),tap.view,layer_id,
                DrawingCoordinate(x//1,270//1),text,tap.provenance)
            obstructed,_ = AIMORAProject._apply_patch(with_layer,AddDrawingRecordPatch(label))
            validate_project(obstructed)
            session.revision = AIMORAProject.initial_revision(obstructed,base.source_hash,
                AIMORAProject.project_resolved_hash(obstructed),base.provenance)
            try
                reject_bay(;revision=drafting_revision(session))
            finally
                session.revision = base
            end
        end
        result = edit("busbar.start_bay",ids;attrs=confirmed)
        device = result["selected_equipment_id"]
        added = session.revision
        joined_scene = scene()
        reject_bay()
        function check_bay(s)
            symbol = only(i for i in s["symbol_instances"] if i["owner_id"] == device)
            ports = symbol["electrical_ports"]
            @test length(ports) == 2
            incoming = only(t for t in ports if t["id"] == device * ".incoming")
            outgoing = only(t for t in ports if t["id"] == device * ".outgoing")
            @test !incoming["open"] && outgoing["open"]
            @test incoming["point"] == [280,256]
            @test outgoing["point"] == [280,276]
            @test !only(contacts(s)[bay]["electrical_ports"])["open"]
            @test any(i -> get(i,"text","") == "Q2\nOPEN",s["items"])
            @test any(r -> get(r,"electrical_node","") == node &&
                r["points"] == [incoming["point"],[280,223]],s["items"])
        end
        check_bay(joined_scene)
        # Keep each attachment independently reversible, including the two
        # separate joints. The history starts before adding the breaker.
        projection(s,id) = only(i for i in s["symbol_instances"] if i["owner_id"] == id)["projection_id"]
        load_attrs = Dict{String,Any}("confirmed"=>true,"destination"=>"Lift")
        trial = edit("busbar.add_cable",[projection(joined_scene,device)];
            attrs=Dict("confirmed"=>true,"unit"=>"m","length"=>"12"))
        cabled = session.revision
        trial_scene = scene()
        edit("busbar.add_load",[projection(trial_scene,trial["selected_equipment_id"])];attrs=load_attrs)
        complete = session.revision
        complete_scene = scene()
        for (op,states) in (("edit.undo",((trial_scene,cabled),(joined_scene,added),(before_bay,base))),
                            ("edit.redo",((joined_scene,added),(trial_scene,cabled),(complete_scene,complete))))
            for (expected,revision) in states
                @test edit(op)["drawing_scene"] == expected
                @test session.revision.resolved_hash == revision.resolved_hash
            end
        end
        @test edit("edit.undo")["drawing_scene"] == trial_scene
        @test edit("edit.undo")["drawing_scene"] == joined_scene
        @test edit("edit.undo")["drawing_scene"] == before_bay
        @test session.revision.resolved_hash == base.resolved_hash
        @test edit("edit.redo")["drawing_scene"] == joined_scene
        @test session.revision.resolved_hash == added.resolved_hash
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == joined_scene
        check_bay(scene())
        persisted = open_project(path).value.project
        @test persisted.graphs.nodes == base.project.graphs.nodes
        @test all(p -> p in persisted.drawings.projections,base.project.drawings.projections)
        @test all(r -> r in persisted.drawings.routes,base.project.drawings.routes)
        @test persisted.drawings.labels == base.project.drawings.labels
        @test persisted.drawings.entities == base.project.drawings.entities
        prior_links = base.project.graphs.physical_connections
        links = persisted.graphs.physical_connections
        @test length(links) == length(prior_links)+1 && all(in(links),prior_links)
        link = only(c for c in links if !(c in prior_links))
        @test link.port == ProjectId(device * ".incoming") && link.node == ProjectId(node)
        sheets = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
        plots = [only(p["scene"]["paper"]["viewports"])["model"] for p in sheets]
        check_bay(last(plots))
        @test length(plots) == 2 && all(s -> any(i -> get(i,"text","") == "85 m",s["items"]),plots)

        # A separate installed cable leaves the open breaker electrically open.
        session = state.semantic_edit_providers[pid].commit.session
        source = only(i for i in scene()["symbol_instances"] if i["owner_id"] == device)
        @test source["bay_cable_source"] == "Q2 · outgoing"
        breaker_id = source["projection_id"]
        metres = Dict{String,Any}("confirmed"=>true,"unit"=>"m","length"=>"12")
        function refuse_extension(op="busbar.add_cable";selection=[breaker_id],attrs=metres,revision=stage["revision"],points=[])
            before = session.revision
            history = session.history
            stacks = (copy(history.undo),copy(history.redo),history.retained_bytes)
            @test_throws ServiceError send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>revision,"transaction_id"=>string(gensym(:cable)),
                "operation"=>op,"semantic_ids"=>selection,"points"=>points,"attributes"=>attrs))
            @test session.revision === before
            @test (history.undo,history.redo,history.retained_bytes) == stacks
        end
        for changes in (Dict("confirmed"=>false),Dict("unit"=>"km"),Dict("length"=>""),Dict("length"=>"0"),
            Dict("length"=>"-12"),Dict("length"=>12),Dict("length"=>"nan"),Dict("rating"=>125))
            refuse_extension(;attrs=merge(metres,changes))
        end
        refuse_extension(;attrs=confirmed)
        refuse_extension(;selection=[breaker_id,breaker_id])
        refuse_extension(;selection=[bay])
        refuse_extension(;points=[[280,276]])
        stale = stage["revision"]
        for y in (276,294,319,329)
            edit("draw.line",String[],[[260,y],[333,y]])
            refuse_extension()
            @test edit("edit.undo")["drawing_scene"] == joined_scene
        end
        refuse_extension(;revision=stale)
        before_cable = session.revision
        for id in (ProjectId(breaker_id),tap.identity.id,tap.bus_section)
            lock = DrawingLock(ObjectIdentity(ProjectId("user.lock")),id,[DrawingPositionLock],
                tap.provenance;reason="Reviewed position")
            locked,_ = AIMORAProject._apply_patch(before_cable.project,AddDrawingRecordPatch(lock))
            validate_project(locked)
            session.revision = AIMORAProject.initial_revision(locked,before_cable.source_hash,
                AIMORAProject.project_resolved_hash(locked),before_cable.provenance)
            try
                @test isnothing(AIMORAService._bay_cable_source(locked,session.view,ProjectId(breaker_id)))
                refuse_extension(;revision=drafting_revision(session))
            finally
                session.revision = before_cable
            end
        end
        cable_id = edit("busbar.add_cable",[breaker_id];attrs=metres)["selected_equipment_id"]
        wired_scene = scene()
        @test !haskey(only(i for i in wired_scene["symbol_instances"] if i["owner_id"] == device),"bay_cable_source")
        wired_hash = session.revision.resolved_hash
        refuse_extension()
        @test edit("edit.undo")["drawing_scene"] == joined_scene
        @test session.revision.resolved_hash == before_cable.resolved_hash
        @test edit("edit.redo")["drawing_scene"] == wired_scene
        @test session.revision.resolved_hash == wired_hash
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == wired_scene
        attached = open_project(path).value.project
        @test all(in(attached.drawings.routes),persisted.drawings.routes)
        @test all(in(attached.drawings.projections),persisted.drawings.projections)
        @test attached.drawings.entities == persisted.drawings.entities
        @test all(in(attached.asset_library.assets),persisted.asset_library.assets)
        @test all(in(attached.graphs.physical_connections),links)
        added_links = [c for c in attached.graphs.physical_connections if !(c in links)]
        @test length(added_links) == 2
        @test Set(c.port.value for c in added_links) == Set([device*".outgoing",cable_id*".from"])
        junction = only(setdiff(collect(attached.graphs.nodes),collect(persisted.graphs.nodes)))
        @test all(c -> c.node == junction.identity.id,added_links)
        @test junction.identity.id != ProjectId(node)
        cable = only(a for a in attached.asset_library.assets if a.identity.id.value == cable_id)
        installed = only(v for v in cable.common if string(v.path) == "electrical.length").value.quantity
        @test installed.unit == UnitId("m") && installed.value == parse_exact_decimal("12")
        @test isempty(cable.realizations)
        function check_cable(s)
            pins = only(i for i in s["symbol_instances"] if i["owner_id"] == cable_id)["electrical_ports"]
            @test only(t for t in pins if t["id"] == cable_id*".to")["open"]
            @test !only(t for t in pins if t["id"] == cable_id*".from")["open"]
            @test any(i -> get(i,"text","") == "Q2\nOPEN",s["items"])
            @test any(i -> endswith(get(i,"text",""),"\n12 m"),s["items"])
        end
        check_cable(scene())
        pages = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
        models = [only(p["scene"]["paper"]["viewports"])["model"] for p in pages]
        check_cable(last(models))
        @test length(models) == 2 && all(s -> any(i -> get(i,"text","") == "85 m",s["items"]),models)

        session = state.semantic_edit_providers[pid].commit.session
        cable_projection = projection(scene(),cable_id)
        cable_symbol = only(i for i in scene()["symbol_instances"] if i["owner_id"] == cable_id)
        @test cable_symbol["bay_load_source"] == only(t["label"] for t in
            cable_symbol["electrical_ports"] if t["id"] == cable_id*".to")
        refuse_load(;selection=[cable_projection],attrs=load_attrs,kw...) =
            refuse_extension("busbar.add_load";selection,attrs,kw...)
        for changes in (Dict("confirmed"=>false),Dict("destination"=>""),Dict("destination"=>" Lift"),
                Dict("destination"=>"Lift\nHall"),Dict("destination"=>repeat("W",65)),
                Dict("destination"=>"Static load"),Dict("destination"=>1),Dict("rating"=>125))
            refuse_load(;attrs=merge(load_attrs,changes))
        end
        refuse_load(;attrs=confirmed)
        refuse_load(;selection=[breaker_id])
        refuse_load(;selection=[cable_projection,cable_projection])
        refuse_load(;points=[[280,329]])
        stale = stage["revision"]
        for y in (329,348,365,375,394)
            edit("draw.line",String[],[[260,y],[333,y]])
            refuse_load()
            @test edit("edit.undo")["drawing_scene"] == wired_scene
        end
        refuse_load(;revision=stale)
        saved = session.revision
        # Hidden annotations still reserve space at the destination.
        with_layer,_ = AIMORAProject._apply_patch(saved.project,AddDrawingRecordPatch(hidden))
        label = DrawingLabel(ObjectIdentity(ProjectId("user.note")),tap.view,hidden.identity.id,
            DrawingCoordinate(285//1,394//1),"Note",tap.provenance)
        obstructed,_ = AIMORAProject._apply_patch(with_layer,AddDrawingRecordPatch(label))
        validate_project(obstructed)
        session.revision = AIMORAProject.initial_revision(obstructed,saved.source_hash,
            AIMORAProject.project_resolved_hash(obstructed),saved.provenance)
        try
            refuse_load(;revision=drafting_revision(session))
        finally
            session.revision = saved
        end
        upstream = only(r for r in attached.drawings.routes if r.semantic_connection == link.identity.id)
        for id in (ProjectId(cable_projection),ProjectId(breaker_id),tap.identity.id,
                tap.bus_section,upstream.identity.id)
            lock = DrawingLock(ObjectIdentity(ProjectId("user.lock")),id,[DrawingPositionLock],
                tap.provenance;reason="Reviewed position")
            locked,_ = AIMORAProject._apply_patch(saved.project,AddDrawingRecordPatch(lock))
            validate_project(locked)
            session.revision = AIMORAProject.initial_revision(locked,saved.source_hash,
                AIMORAProject.project_resolved_hash(locked),saved.provenance)
            try
                @test isnothing(AIMORAService._bay_load_source(locked,session.view,ProjectId(cable_projection)))
                refuse_load(;revision=drafting_revision(session))
            finally
                session.revision = saved
            end
        end
        load_id = edit("busbar.add_load",[cable_projection];attrs=load_attrs)["selected_equipment_id"]
        loaded = session.revision
        loaded_scene = scene()
        refuse_load()
        @test edit("edit.undo")["drawing_scene"] == wired_scene
        @test session.revision.resolved_hash == saved.resolved_hash
        @test edit("edit.redo")["drawing_scene"] == loaded_scene
        @test session.revision.resolved_hash == loaded.resolved_hash
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = open_saved()
        pid = stage["project_id"]
        @test scene() == overview
        panel()
        @test scene() == loaded_scene
        finished = open_project(path).value.project
        @test AIMORAProject.project_resolved_hash(finished) == loaded.resolved_hash
        @test all(in(finished.drawings.routes),attached.drawings.routes)
        @test all(in(finished.drawings.projections),attached.drawings.projections)
        @test all(in(finished.asset_library.assets),attached.asset_library.assets)
        @test all(in(finished.graphs.physical_connections),attached.graphs.physical_connections)
        final_links = [c for c in finished.graphs.physical_connections if !(c in attached.graphs.physical_connections)]
        @test Set(c.port.value for c in final_links) == Set([cable_id*".to",load_id*".supply"])
        destination = only(setdiff(collect(finished.graphs.nodes),collect(attached.graphs.nodes)))
        @test length(final_links) == 2 && all(c -> c.node == destination.identity.id,final_links)
        @test destination.identity.id ∉ (junction.identity.id,ProjectId(node))
        load = only(a for a in finished.asset_library.assets if a.identity.id.value == load_id)
        @test isempty(load.realizations)
        @test any(v -> string(v.path) == "model.id" && v.value == "load.static",load.common)
        @test !any(v -> startswith(string(v.path),"nameplate."),load.common)
        function check_load(s)
            termination = only(i for i in s["symbol_instances"] if i["owner_id"] == cable_id)
            @test !haskey(termination,"bay_load_source")
            @test all(t -> !t["open"],termination["electrical_ports"])
            demand = only(i for i in s["symbol_instances"] if i["owner_id"] == load_id)
            pin = only(demand["electrical_ports"])
            @test !pin["open"] && pin["point"] == [280,365] && pin["id"] == load_id*".supply"
            @test any(i -> get(i,"text","") == "Q2\nOPEN",s["items"])
            @test any(i -> endswith(get(i,"text",""),"\nLift"),s["items"])
        end
        check_load(scene())
        sheets = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))["pages"]
        plots = [only(p["scene"]["paper"]["viewports"])["model"] for p in sheets]
        check_load(last(plots))
        @test length(plots) == 2 && all(s -> any(i -> get(i,"text","") == "85 m",s["items"]),plots)
    end
end
end
