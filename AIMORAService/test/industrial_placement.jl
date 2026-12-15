# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module IndustrialPlacementTests
using AIMORAProject, AIMORAService, Test

const example = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "AIMORACases",
    "examples", "core", "industrial_feeder", "pump_station.aimora.yaml")

@testset "Step voltage and explicit circuit reference on a compact drawing" begin
    mktempdir() do root
        @test !haskey(AIMORAService._FIXED_PORT_FAMILIES,AIMORAService._authoring_type("equipment.power.ground"))
        path = joinpath(root,"step.aimora.yaml")
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        stage = send("project.create",Dict("path"=>path,"name"=>"Source","mode"=>"circuit"))
        pid = stage["project_id"]
        library = stage["equipment_library"]
        function edit(op, ids, points; attrs=Dict())
            result = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>op,"semantic_ids"=>ids,
                "points"=>points,"attributes"=>attrs))
            @test result["status"] == "accepted"
            stage = result
        end
        owners = String[]
        for (i,(symbol,model)) in enumerate((("power.step_voltage_source","source.step_voltage"),
                ("power.ground","reference.circuit")))
            family = "aimora://catalog/system/$symbol@1.0.0"
            option = only(library[family]["models"])
            @test option["id"] == model
            fields = option["required"]
            if i == 1
                @test only(fields)["default"] == "1"
                @test only(fields)["orientation"] == "instantaneous"
            else
                @test isempty(fields)
            end
            inputs = Dict("nameplate.step_voltage"=>"0")
            attrs = Dict{String,Any}("catalog_id"=>family,"model_id"=>model,"model_inputs"=>inputs)
            before = send("project.describe",Dict("project_id"=>pid))
            @test_throws ServiceError edit("equipment.place",[family],[[100,i*100]];attrs)
            @test send("project.describe",Dict("project_id"=>pid)) == before
            empty!(inputs)
            i == 1 && (inputs["nameplate.step_voltage"] = "2.5")
            edit("equipment.place",[family],[[100,i*100]];attrs)
            push!(owners,only(row["owner_id"] for row in stage["equipment"] if !(row["owner_id"] in owners)))
        end
        source,reference = owners
        pair = [source*".negative",reference*".connection"]
        pin(id) = only(p for s in stage["drawing_scene"]["symbol_instances"]
            for p in s["electrical_ports"] if p["id"] == id)
        edit("conductor.connect",pair,[pin(id)["point"] for id in pair])
        @test all(!pin(id)["open"] for id in pair)
        @test pin(source*".positive")["open"]
        @test !stage["can_run_transient"]
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        @test all(!pin(id)["open"] for id in pair)
        @test !stage["can_run_transient"]
        send("project.close",Dict("project_id"=>stage["project_id"]))
        project = open_project(path).value.project
        asset = canonical_asset(project,ProjectId(source))
        q = only(p.value.quantity for p in asset.common if string(p.path) == "electrical.step_voltage")
        @test q.unit == UnitId("V")
        @test q.orientation == AIMORAProject.OrientationInstantaneous
        @test q.value == parse_exact_decimal("2.5")
        nodes = Dict(c.port.value=>c.node.value for c in project.graphs.physical_connections)
        @test Set(keys(nodes)) == Set(pair)
        @test nodes[first(pair)] == nodes[last(pair)]
    end
end

@testset "Compact DC ratings and explicit cable length survive wiring and reopen" begin
    mktempdir() do root
        path = joinpath(root,"compact.aimora.yaml")
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        stage = send("project.create",Dict("path"=>path,"name"=>"Compact","mode"=>"circuit"))
        pid = stage["project_id"]
        function edit(op, ids, points; attrs=Dict())
            result = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>op,"semantic_ids"=>ids,
                "points"=>points,"attributes"=>attrs))
            @test result["status"] == "accepted"
            stage = result
        end
        library = stage["equipment_library"]
        owners = String[]
        cases = (("switching.circuit_breaker","breaker.dc.rated_open","current","10"),
            ("network.cable","cable.dc.rated","length","35"),
            ("load.static","load.dc.rated_static","active_input","240"))
        for (i,(symbol,model,key,value)) in enumerate(cases)
            family = "aimora://catalog/system/$symbol@1.0.0"
            options = library[family]["models"]
            @test last(options)["id"] == model
            inputs = Dict("nameplate.voltage"=>"48","nameplate.$key"=>value)
            attrs = Dict{String,Any}("catalog_id"=>family,"model_id"=>model,
                "model_version"=>"1.0.0","model_inputs"=>inputs)
            before = send("project.describe",Dict("project_id"=>pid))
            inputs["nameplate.frequency"] = "50"
            @test_throws ServiceError edit("equipment.place",[family],[[100*i,100]];attrs)
            @test send("project.describe",Dict("project_id"=>pid)) == before
            delete!(inputs,"nameplate.frequency")
            edit("equipment.place",[family],[[100*i,100]];attrs)
            push!(owners,only(row["owner_id"] for row in stage["equipment"] if !(row["owner_id"] in owners)))
        end
        breaker,cable,load = owners
        pairs = ([breaker*".outgoing",cable*".from"],[cable*".to",load*".supply"])
        pin(id) = only(p for s in stage["drawing_scene"]["symbol_instances"]
            for p in s["electrical_ports"] if p["id"] == id)
        for pair in pairs
            edit("conductor.connect",pair,[pin(id)["point"] for id in pair])
        end
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        @test all(!pin(id)["open"] for pair in pairs for id in pair)
        @test pin(breaker*".incoming")["open"]
        send("project.close",Dict("project_id"=>stage["project_id"]))
        project = open_project(path).value.project
        nodes = Dict(c.port.value=>c.node.value for c in project.graphs.physical_connections)
        @test length(nodes) == 4
        @test all(nodes[a] == nodes[b] for (a,b) in pairs)
        @test nodes[cable*".from"] != nodes[cable*".to"]
        for (owner,(_,model,key,value),unit,roles) in zip(owners,cases,("A","m","W"),
                (("incoming","outgoing"),("from","to"),("supply",)))
            props = Dict(string(item.path)=>item.value for item in canonical_asset(project,ProjectId(owner)).common)
            @test props["model.id"] == model
            @test all(props["terminal.$role.phases"] == "DC" for role in roles)
            @test props["nameplate.voltage"].quantity.value == parse_exact_decimal("48")
            q = props[key == "length" ? "electrical.length" : "nameplate.$key"].quantity
            @test q.unit == UnitId(unit)
            @test q.value == parse_exact_decimal(value)
        end
    end
end

@testset "AC equipment family selection and rotated terminal placement on both models" begin
    mktempdir() do root
        path = cp(example, joinpath(root, "station.aimora.yaml"))
        chmod(path, 0o600)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "test.sock"),
            session_token = repeat("a",64), allowed_roots = [root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        initial = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        pid = initial["project_id"]
        revision = Ref(initial["revision"])
        function edit(op, ids=String[], points=[]; attrs=Dict())
            result = send("semantic.commit", Dict("project_id"=>pid, "base_revision"=>revision[],
                "transaction_id"=>string(gensym(:op)), "operation"=>op, "semantic_ids"=>ids,
                "points"=>points, "attributes"=>attrs))
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        catalog(symbol) = "aimora://catalog/system/$symbol@1.0.0"
        family = catalog("transformer.two_winding")
        for view in ("model.overview", "model.panel")
            opened = view == "model.overview" ? initial : edit("view.switch"; attrs=Dict("view_id"=>view))
            library = opened["equipment_library"]
            @test all(library[catalog(id)]["available"] for id in ("power.busbar","switching.circuit_breaker",
                "network.cable","transformer.two_winding","machine.induction_motor","load.static"))
            @test !library[catalog("network.overhead_line")]["available"]
            loads = library[catalog("load.static")]["models"]
            @test [m["id"] for m in loads] == ["load.static","load.rated_static"]
            @test all(m["terminals"] == ["supply"] for m in loads)
            @test Set(f["field"] for f in last(loads)["required"]) ==
                Set(["voltage","frequency","active_input"])
            models = library[family]["models"]
            @test length(models) == 3
            @test first(models)["id"] == "transformer.two_winding"
            model = only(filter(m -> "3w" in m["aliases"], models))
            @test Set(model["terminals"]) == Set(["primary","secondary","tertiary"])
            attrs = Dict{String,Any}("catalog_id"=>family, "model_id"=>model["id"],
                "model_version"=>model["version"], "rotation"=>90, "snap_terminal"=>true)
            place() = edit("equipment.place", [family], [[25,100]]; attrs)
            @test_throws ServiceError place()
            @test "nameplate.loading" in model["after_placement"]
            attrs["model_inputs"] = Dict{String,Any}("nameplate.tertiary.voltage"=>"0.23",
                "nameplate.tertiary.rating"=>"0.1", "nameplate.loading"=>[Dict("row_id"=>"load-1")])
            @test_throws ServiceError place()
            table = [Dict("row_id"=>"load-1","primary"=>"0.63","secondary"=>"0.53","tertiary"=>"0.1")]
            attrs["model_inputs"]["nameplate.loading"] = table
            placed = place()
            caption = only(get(item, "text", "") for item in placed["drawing_scene"]["items"]
                if occursin("Tertiary 0.23 kV 100 kVA", get(item,"text","")))
            @test endswith(caption, "\nvisual only")
            @test !occursin("Primary", caption) && !occursin("Secondary", caption)
            ids = Set(row["owner_id"] for row in opened["equipment"])
            row = only(filter(row -> !(row["owner_id"] in ids), placed["equipment"]))
            symbol = only(filter(item -> item["owner_id"] == row["owner_id"],
                placed["drawing_scene"]["symbol_instances"]))
            document = send("inspector.describe", Dict("project_id"=>pid, "view_id"=>view,
                "asset_id"=>row["owner_id"], "projection_id"=>symbol["projection_id"]))
            @test document["values"]["asset.display_name"]["value"] == "Power transformer"
            @test document["values"]["model.id"]["value"] == "transformer.three_winding"
            @test document["values"]["nameplate.loading"]["value"] == table
            @test document["values"]["model.definition_sha256"]["value"] == model["definition_sha256"]
            pins = symbol["electrical_ports"]
            @test length(pins) == 3
            @test all(pin["open"] for pin in pins)
            @test only(filter(pin -> endswith(pin["id"], ".primary"), pins))["point"] == [25,100]
            @test edit("edit.undo")["drawing_scene"] == opened["drawing_scene"]
            @test edit("edit.redo")["drawing_scene"] == placed["drawing_scene"]
        end
        # Reuse the outgoing terminal on spare Q35. The bus stroke itself is not a terminal.
        panel = edit("modify.erase", ["text.panel.spare"])
        function place_asset(previous, symbol, point, angle)
            family = catalog(symbol)
            response = edit("equipment.place", [family], [point];
                attrs=Dict("catalog_id"=>family, "rotation"=>angle))
            used = Set(row["owner_id"] for row in previous["equipment"])
            added = only(row for row in response["equipment"] if !(row["owner_id"] in used))
            return response, added["owner_id"]
        end
        with_motor, motor = place_asset(panel, "machine.induction_motor", [150,340], 0)
        @test any(row -> row["owner_id"] == motor, with_motor["equipment"])
        @test edit("edit.undo")["drawing_scene"] == panel["drawing_scene"]
        stage, breaker = place_asset(panel, "switching.circuit_breaker", [420,500], 180)
        stage, cable = place_asset(stage, "network.cable", [280,500], 180)
        default_stage, default_load = place_asset(stage, "load.static", [130,500], 270)
        default_symbol = only(s for s in default_stage["drawing_scene"]["symbol_instances"]
            if s["owner_id"] == default_load)
        @test only(default_symbol["electrical_ports"])["id"] == default_load * ".supply"
        @test edit("edit.undo")["drawing_scene"] == stage["drawing_scene"]
        load_family = catalog("load.static")
        input = Dict("nameplate.voltage"=>"0.4", "nameplate.frequency"=>"50")
        attrs = Dict{String,Any}("catalog_id"=>load_family,"model_id"=>"load.rated_static",
            "model_version"=>"1.0.0","rotation"=>270,"model_inputs"=>input)
        place_load() = edit("equipment.place",[load_family],[[130,500]];attrs)
        before = send("project.describe",Dict("project_id"=>pid))
        @test_throws ServiceError place_load()
        input["nameplate.active_input"] = "-1000"
        @test_throws ServiceError place_load()
        @test send("project.describe",Dict("project_id"=>pid)) == before
        input["nameplate.active_input"] = "1000"
        previous = Set(row["owner_id"] for row in stage["equipment"])
        stage = place_load()
        load = only(row["owner_id"] for row in stage["equipment"] if !(row["owner_id"] in previous))
        placed_load = only(s for s in stage["drawing_scene"]["symbol_instances"] if s["owner_id"] == load)
        doc = send("inspector.describe",Dict("project_id"=>pid,"view_id"=>"model.panel",
            "asset_id"=>load,"projection_id"=>placed_load["projection_id"]))
        @test doc["values"]["model.id"]["value"] == "load.rated_static"
        @test all(doc["values"][key]["value"] == value for (key,value) in input)
        function terminal(response, owner, role)
            item = only(s for s in response["drawing_scene"]["symbol_instances"] if s["owner_id"] == owner)
            return only(t for t in item["electrical_ports"] if t["id"] == owner * "." * role)
        end
        pairs = [(("asset.q35","outgoing"), (breaker,"incoming")),
            ((breaker,"outgoing"), (cable,"from")), ((cable,"to"), (load,"supply"))]
        for (i, pair) in enumerate(pairs)
            pins = [terminal(stage, endpoint...) for endpoint in pair]
            @test all(p -> p["open"], pins)
            points = [p["point"] for p in pins]
            i == 1 && insert!(points, 2, [575,500])
            stage = edit("conductor.connect", [p["id"] for p in pins], points)
        end
        function check_leads(response)
            nodes = String[]
            for pair in pairs
                routes = [begin
                    pin = terminal(response, endpoint...)
                    @test !pin["open"]
                    only(row for row in response["drawing_scene"]["items"] if
                        haskey(row, "electrical_node") && first(row["points"]) == pin["point"])
                end for endpoint in pair]
                @test first(routes)["electrical_node"] == last(routes)["electrical_node"]
                push!(nodes, first(routes)["electrical_node"])
            end
            @test allunique(nodes)
            return nodes
        end
        nodes = check_leads(stage)
        moved = edit("modify.move", [cable], [[280,500],[300,500]])
        @test check_leads(moved) == nodes
        rotated = edit("modify.rotate_quarter", [cable], [[300,500]])
        @test check_leads(rotated) == nodes
        @test edit("edit.undo")["drawing_scene"] == moved["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == rotated["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == moved["drawing_scene"]
        function pages()
            sheets = send("project.describe", Dict("project_id"=>pid, "base_revision"=>revision[],
                "sheet_range"=>Dict("first"=>1, "last"=>2)))["pages"]
            @test length(sheets) == 2
            scenes = [only(p["scene"]["paper"]["viewports"])["model"] for p in sheets]
            for scene in scenes
                @test count(s -> s["owner_id"] == "asset.w21", scene["symbol_instances"]) == 1
                @test any(i -> get(i,"text","") == "85 m", scene["items"])
            end
            @test check_leads(Dict("drawing_scene"=>last(scenes))) == nodes
            return scenes
        end
        issued = pages()
        @test send("project.save", Dict("project_id"=>pid, "base_revision"=>revision[]))["saved"]
        send("project.close", Dict("project_id"=>pid))
        reopened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        pid = reopened["project_id"]
        revision[] = reopened["revision"]
        @test pages() == issued
        @test check_leads(edit("view.switch"; attrs=Dict("view_id"=>"model.panel"))) == nodes
        send("project.close", Dict("project_id"=>pid))
        project = open_project(path).value.project
        connections = Dict(c.port.value=>c.node.value for c in project.graphs.physical_connections)
        for (pair, node) in zip(pairs, nodes), endpoint in pair
            @test connections[join(endpoint, ".")] == node
        end
        @test connections["asset.w21.from"] == "node.feed"
        @test connections["asset.w21.to"] == "node.panel"
        props = Dict(string(item.path)=>item.value for item in canonical_asset(project,ProjectId(load)).common)
        @test props["model.id"] == "load.rated_static"
        @test props["terminal.supply.catalog_role"] == "terminal"
        @test props["terminal.supply.phases"] == "ABC"
        for (key,unit) in (("nameplate.active_input","W"),("nameplate.frequency","Hz"),("nameplate.voltage","kV"))
            @test props[key].quantity.unit == UnitId(unit)
            @test props[key].quantity.value == parse_exact_decimal(input[key])
        end
        for (owner, metres) in (("asset.w21",85), (cable,100))
            quantity = only(item for item in canonical_asset(project, ProjectId(owner)).common if string(item.path) == "electrical.length").value.quantity
            @test quantity.unit == UnitId("m")
            @test AIMORAProject.exact_rational(quantity.value) == ExactRational(metres)
        end
        @test count(a -> any(p -> string(p.path) == "model.id" && p.value == "transformer.three_winding",
            a.common), project.asset_library.assets) == 2
    end
end
end
include("busbar_span.jl")
