# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Synthetic user entries exercise storage and validation, not equipment recommendations.
@testset "Same-port changes preserve canonical ratings, routes and history" begin
    for circuit in (false,true)
        mktempdir() do root
            path = joinpath(root, "drawing.aimora.yaml")
            state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "test.sock"),
                session_token = repeat("a",64), allowed_roots = [root]))
            send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
            start() = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
            if circuit
                created = send("project.create",Dict("path"=>path,"name"=>"R test","mode"=>"circuit"))
                opened = created
                for (i,symbol) in enumerate(("passive.resistor","switching.circuit_breaker","network.cable","load.static",
                        "passive.inductor","passive.shunt_capacitor"))
                    family = "aimora://catalog/system/$symbol@1.0.0"
                    placement = send("semantic.commit",Dict("project_id"=>created["project_id"],
                        "base_revision"=>opened["revision"],"transaction_id"=>"place-device-$i",
                        "operation"=>"equipment.place","semantic_ids"=>[family],"points"=>[[100*i,20]],
                        "attributes"=>Dict("catalog_id"=>family)))
                    @test placement["status"] == "accepted"
                    opened = merge(opened,placement)
                end
                cases = [("R1","resistor.linear","resistor.rated_linear",
                    ["nameplate.dissipation"=>"2"],["rating.electrical.resistance"=>"1.5811"]),
                    ("L2","inductor.linear","inductor.rated_linear",
                        ["nameplate.current"=>"2"],["rating.electrical.inductance"=>"0.005"]),
                    ("C1","capacitor.linear","capacitor.rated_linear",
                        ["nameplate.voltage"=>"50"],["rating.electrical.capacitance"=>"0.000005"]),
                    ("Q1","breaker.dc.open","breaker.dc.rated_open",
                        ["nameplate.voltage"=>"48","nameplate.current"=>"10"],Pair{String,String}[]),
                    ("W1","cable.dc.length","cable.dc.rated",
                        ["nameplate.voltage"=>"60"],["rating.electrical.length"=>"100"]),
                    ("L1","load.dc.static","load.dc.rated_static",
                        ["nameplate.voltage"=>"48","nameplate.active_input"=>"240"],Pair{String,String}[])]
            else
                cp(example,path)
                chmod(path,0o600)
                opened = start()
                cases = [("Q01","breaker.open","breaker.rated_open",
                        ["nameplate.voltage"=>"12","nameplate.current"=>"630"],Pair{String,String}[]),
                    ("W21","cable.length","cable.rated",
                        ["nameplate.phase_earth"=>"0.6","nameplate.phase_phase"=>"1"],["rating.electrical.length"=>"85"]),
                    ("L12","load.static","load.rated_static",
                        ["nameplate.voltage"=>"11","nameplate.frequency"=>"50",
                            "nameplate.active_input"=>"125000"],Pair{String,String}[]),
                    ("M01","induction_motor.shaft","induction_motor.cage",
                        ["nameplate.voltage"=>"0.4","nameplate.frequency"=>"50"],["rating.nameplate.output"=>"30000"])]
            end
            pid = opened["project_id"]
            revision = Ref(opened["revision"])
            function inspect(tag)
                owner = only(r["owner_id"] for r in opened["equipment"] if r["name"] == tag)
                symbol = only(s for s in opened["drawing_scene"]["symbol_instances"] if s["owner_id"] == owner)
                return send("inspector.describe",Dict("project_id"=>pid,"asset_id"=>owner,
                    "projection_id"=>symbol["projection_id"],"view_id"=>opened["drawing_view_id"]))
            end
            function apply(tag, method, edits...)
                owner = only(r["owner_id"] for r in opened["equipment"] if r["name"] == tag)
                req = Dict{String,Any}("project_id"=>pid,"asset_id"=>owner,"base_revision"=>inspect(tag)["revision"])
                isempty(edits) || (req["edits"] = [Dict("path"=>k,"value"=>v) for (k,v) in edits])
                result = send("inspector." * method,req)
                @test result["status"] == "accepted"
                if tag == "W21"
                    @test Set(result["affected_view_ids"]) == Set(["model.overview","model.panel"])
                    @test any(i -> get(i,"text","") == "85 m",result["drawing_scene"]["items"])
                end
                revision[] = result["drawing_revision"]
            end
            function check(tag,id,inputs)
                doc = inspect(tag)
                @test length(doc["model_options"]) == 2
                @test doc["values"]["model.id"]["value"] == id
                @test doc["values"]["model.version"]["value"] == "1.0.0"
                @test doc["values"]["model.definition_sha256"]["value"] == AIMORAService._MODEL_SIGNATURES[id]
                for (key,value) in inputs
                    @test doc["values"][key]["value"] == value
                end
            end
            for (tag,basic,rated,extra,common) in cases
                check_editors(inspect(tag))
                check(tag,basic,common)
                before = send("project.describe",Dict("project_id"=>pid))
                @test_throws ServiceError apply(tag,"commit","model.id"=>rated)
                @test_throws ServiceError apply(tag,"commit","model.id"=>rated,first(first(extra))=>"0",extra[2:end]...)
                @test_throws ServiceError apply(tag,"commit","model.id"=>"transformer.two_winding")
                if circuit && occursin(".dc.",rated)
                    @test_throws ServiceError apply(tag,"commit","model.id"=>replace(rated,".dc."=>"."),extra...)
                    @test_throws ServiceError apply(tag,"commit","model.id"=>rated,extra...,"nameplate.frequency"=>"50")
                end
                @test send("project.describe",Dict("project_id"=>pid)) == before
                apply(tag,"commit","model.id"=>rated,extra...)
                check(tag,rated,[extra;common])
                @test_throws ServiceError apply(tag,"commit","model.id"=>basic)
                apply(tag,"undo")
                check(tag,basic,common)
                apply(tag,"redo")
                check(tag,rated,[extra;common])
                apply(tag,"commit","model.id"=>basic,(key=>"" for (key,_) in extra)...)
                check(tag,basic,common)
                apply(tag,"undo")
            end
            @test send("project.save",Dict("project_id"=>pid,"base_revision"=>revision[]))["saved"]
            send("project.close",Dict("project_id"=>pid))
            opened = start()
            pid = opened["project_id"]
            for (tag,_,rated,extra,common) in cases
                check(tag,rated,[extra;common])
            end
            send("project.close",Dict("project_id"=>pid))
            if circuit
                project = open_project(path).value.project
                for asset in project.asset_library.assets
                    props = Dict(string(item.path)=>item.value for item in asset.common)
                    props["model.id"] in ("resistor.rated_linear","inductor.rated_linear") && continue
                    voltage = props["nameplate.voltage"].quantity
                    @test voltage.orientation == AIMORAProject.OrientationScalar
                    @test voltage.unit == AIMORAProject.UnitId("V")
                    @test !haskey(props,"nameplate.frequency")
                    @test all(v == "DC" for (k,v) in props if endswith(k,".phases"))
                end
            else
                baseline = open_project(example).value.project
                final = open_project(path).value.project
                @test final.graphs.physical_connections == baseline.graphs.physical_connections
                @test final.drawings.routes == baseline.drawings.routes
                @test final.drawings.projections == baseline.drawings.projections
                @test final.drawings.labels == baseline.drawings.labels
            end
        end
    end
end

@testset "Damaged versioned data cannot be regenerated by a rating edit" begin
    mktempdir() do root
        data = copy(JSON3.read(read(example,String)))
        assets = data[:semantic_views][:assets]
        for (tag,key,replacement) in (("Q01","terminal.incoming.phases",nothing),
                ("L12","terminal.supply.catalog_role","supply"),
                ("W21","model.definition_sha256",repeat("0",64)),("M01","model.version","2.0.0"))
            asset = only(a for a in assets if a[:identity][:id] == "asset." * lowercase(tag))
            common = asset[:common]
            index = only(findall(p -> p[:path] == key,common))
            if isnothing(replacement)
                deleteat!(common,index)
            else
                common[index][:value][:value] = replacement
            end
        end
        path = joinpath(root,"damaged.aimora.yaml")
        write(path,JSON3.write(data))
        original = read(path)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root,"test.sock"),
            session_token = repeat("a",64), allowed_roots = [root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        for attempt in 1:2
            opened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
            project = Dict("project_id"=>opened["project_id"])
            before = send("project.describe",project)
            for (tag,field,value) in (("Q01","model.id","breaker.open"),
                    ("L12","model.id","load.static"),
                    ("W21","rating.electrical.length","86"),("M01","rating.nameplate.output","32000"))
                identity = merge(project,Dict("asset_id"=>"asset." * lowercase(tag)))
                doc = send("inspector.describe",merge(identity,Dict("view_id"=>"model.overview",
                    "projection_id"=>"drawing.overview.$tag")))
                @test haskey(doc["values"],"model.association_issue")
                @test !haskey(doc,"model_options")
                request = merge(identity,Dict("base_revision"=>doc["revision"],
                    "edits"=>[Dict("path"=>field,"value"=>value)]))
                @test_throws ServiceError send("inspector.commit",request)
                @test send("project.describe",project) == before
            end
            send("project.close",project)
            @test read(path) == original
        end
    end
end
