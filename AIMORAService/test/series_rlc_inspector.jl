# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Connected test. Supply AIMORA_STUDY_SOLVER_PATH in a configured engineering workspace.
module SeriesRLCInspectorTests
using AIMORAProject, AIMORAService, JSON3, Test

const example = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "AIMORACases",
    "examples", "classic_emtp", "case0001_series_rlc_step")

@testset "Editing series resistance changes calculated current and voltage" begin
    mktempdir() do root
        path = cp(joinpath(example, "project.aimora.yaml"), joinpath(root, "series.aimora.yaml"))
        chmod(path, 0o600)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "series.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        send(method, args) = AIMORAService.dispatch_request!(state, string(gensym(:req)), method, args).result
        start() = send("project.open", Dict("path" => path, "mode" => "drafting"))
        initial = start()
        pid = initial["project_id"]
        solve(revision) = send("study.run", Dict("project_id" => pid, "base_revision" => revision))
        destination = get(ENV, "AIMORA_RLC_TRACE_DIRECTORY", "")
        traces = isempty(destination) ? nothing : mktempdir(destination; prefix = "series-", cleanup = false)
        function retain(label, trace)
            if !isnothing(traces)
                output = joinpath(traces, label * ".json")
                write(output, JSON3.write(trace))
                @info "Retained time, current, voltage and revision" output
            end
            return trace
        end
        for key in ("study","scenario","representation","fidelity","initialization_fingerprint")
            err = try
                send("study.run",Dict("project_id"=>pid,"base_revision"=>initial["revision"],key=>"unsupported"))
                nothing
            catch e
                e isa ServiceError || rethrow()
                e
            end
            @test err isa ServiceError && err.code == "STUDY_REJECTED"
        end
        baseline = retain("baseline", solve(initial["revision"]))
        csv = joinpath(example, "outputs", "classic_case0001_series_rlc_step_timeseries.csv")
        reference = [parse.(Float64, split(line, ',')) for line in readlines(csv)[2:end]]
        @test length(baseline["time_s"]) == 1001 == length(reference)
        @test maximum(abs.(baseline["time_s"] - getindex.(reference, 1))) < 5e-14
        @test maximum(abs.(baseline["voltage"]["values"] - getindex.(reference, 3))) < 6e-12
        @test maximum(abs.(baseline["current"]["values"] - getindex.(reference, 5))) < 6e-12
        @test baseline["current"]["unit"] == "A"
        @test baseline["voltage"]["unit"] == "V"
        capacitor(result) = only(i for i in result["drawing_scene"]["symbol_instances"] if i["owner_id"] == "device.capacitor")
        capacitor_id = Dict("project_id" => pid, "asset_id" => "device.capacitor")
        describe() = send("inspector.describe", merge(capacitor_id, Dict(
            "projection_id" => capacitor(initial)["projection_id"], "view_id" => initial["drawing_view_id"])))
        original = describe()
        graphic(value) = send("inspector.commit", merge(capacitor_id, Dict("base_revision" => original["revision"],
            "edits" => [Dict("path" => "drawing.convention", "value" => value)])))
        @test_throws ServiceError graphic("unverified")
        @test describe() == original
        alternate = graphic("iec_sld")
        @test alternate["drawing_revision"] == baseline["revision"] == initial["revision"]
        @test alternate["can_run_transient"] && !alternate["modified"] && !alternate["can_undo"]
        @test isempty(alternate["invalidated_result_ids"]) && isempty(alternate["affected_model_paths"])
        @test capacitor(alternate)["geometry_id"] != capacitor(initial)["geometry_id"]
        @test capacitor(alternate)["electrical_ports"] == capacitor(initial)["electrical_ports"]
        @test alternate["drawing_scene"]["items"] == initial["drawing_scene"]["items"]
        @test describe()["values"]["drawing.convention"]["value"] == "iec_sld"
        @test send("project.describe", Dict("project_id" => pid))["drawing_scene"] == alternate["drawing_scene"]
        @test retain("alternate_symbol", solve(baseline["revision"])) == baseline
        @test graphic("detail")["drawing_scene"] == initial["drawing_scene"]
        @test describe() == original
        symbol = only(i for i in initial["drawing_scene"]["symbol_instances"] if i["owner_id"] == "device.series")
        identity = Dict("project_id" => pid, "asset_id" => "device.series")
        doc = send("inspector.describe", merge(identity, Dict("projection_id" => symbol["projection_id"],
            "view_id" => initial["drawing_view_id"])))
        field = "rating.electrical.resistance"
        @test doc["values"][field]["value"] == "1.5811"
        edit(value) = send("inspector.commit", merge(identity, Dict("base_revision" => doc["revision"],
            "edits" => [Dict("path" => field, "value" => value)])))
        @test_throws ServiceError edit("0")
        edited = edit("3.1622")
        @test_throws ServiceError solve(initial["revision"])
        trial = retain("resistance_doubled", solve(edited["drawing_revision"]))
        for channel in ("current", "voltage")
            previous = maximum(abs, baseline[channel]["values"])
            changed = maximum(abs, trial[channel]["values"])
            @test 0 < changed < previous
            @info "Peak after doubling series resistance" channel previous changed
        end
        @test send("project.save", Dict("project_id" => pid, "base_revision" => edited["drawing_revision"]))["saved"]
        send("project.close", Dict("project_id" => pid))
        reopened = start()
        pid = reopened["project_id"]
        @test reopened["drawing_scene"] == edited["drawing_scene"]
        result = retain("reopened", solve(reopened["revision"]))
        @test all(result[key] == trial[key] for key in ("current", "voltage", "time_s"))
        send("project.close", Dict("project_id" => pid))
    end
end

@testset "Discrete R1 retains resistance across nameplate edits in a connected circuit" begin
    mktempdir() do root
        path = joinpath(root,"discrete.aimora.yaml")
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root,"circuit.sock"),
            session_token = repeat("a",64), allowed_roots = [root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        current = send("project.create",Dict("path"=>path,"mode"=>"circuit","name"=>"Discrete series RLC"))
        pid = current["project_id"]
        view = current["drawing_view_id"]
        function edit(operation, ids, points, attributes=Dict())
            current = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>current["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>operation,"semantic_ids"=>ids,
                "points"=>points,"attributes"=>attributes))
            @test current["status"] == "accepted"
        end
        for (symbol,point) in (("power.step_voltage_source",[100,200]), ("passive.resistor",[220,100]),
                ("passive.inductor",[380,100]), ("passive.shunt_capacitor",[500,200]), ("power.ground",[300,400]))
            family = "aimora://catalog/system/$symbol@1.0.0"
            edit("equipment.place",[family],[point],Dict("catalog_id"=>family))
        end
        function pin(tag,role)
            row = only(r for r in current["equipment"] if r["name"] == tag)
            instance = only(i for i in current["drawing_scene"]["symbol_instances"] if i["owner_id"] == row["owner_id"])
            return only(t for t in instance["electrical_ports"] if endswith(t["id"], "." * role))
        end
        for (from,to) in ((("V1","positive"),("R1","in")), (("R1","out"),("L1","in")),
                (("L1","out"),("C1","bus")), (("C1","return"),("V1","negative")))
            a,b = pin(from...), pin(to...)
            vertices = [a["point"],b["point"]]
            from == ("C1","return") && insert!(vertices,2,[300,300])
            edit("conductor.connect",[a["id"],b["id"]],vertices)
        end
        tap = only(t for s in current["drawing_scene"]["symbol_instances"]
            for t in s["electrical_ports"] if get(t,"label","") == "Junction" && t["point"] == [300,300])
        ground = pin("G1","connection")
        edit("conductor.connect",[tap["id"],ground["id"]],[tap["point"],ground["point"]])
        @test current["can_run_transient"]
        function change(tag,pairs...)
            row = only(r for r in current["equipment"] if r["name"] == tag)
            identity = Dict("project_id"=>pid,"asset_id"=>row["owner_id"])
            doc = send("inspector.describe",merge(identity,Dict("view_id"=>view,
                "projection_id"=>row["projection_id"])))
            return send("inspector.commit",merge(identity,Dict("base_revision"=>doc["revision"],
                "edits"=>[Dict("path"=>k,"value"=>v) for (k,v) in pairs])))
        end
        destination = get(ENV,"AIMORA_RLC_TRACE_DIRECTORY","")
        traces = isempty(destination) ? nothing : mktempdir(destination; prefix="discrete-",cleanup=false)
        function run_case(label,revision)
            trace = send("study.run",Dict("project_id"=>pid,"base_revision"=>revision))
            isnothing(traces) || write(joinpath(traces,label * ".json"),JSON3.write(trace))
            return trace
        end
        baseline = run_case("linear",current["revision"])
        rated = change("R1","model.id"=>"resistor.rated_linear","nameplate.dissipation"=>"2")
        @test_throws ServiceError run_case("stale",current["revision"])
        same = run_case("rated",rated["drawing_revision"])
        @test all(same[k] == baseline[k] for k in ("time_s","current","voltage"))
        doubled = change("R1","rating.electrical.resistance"=>"3.1622")
        trial = run_case("doubled",doubled["drawing_revision"])
        for key in ("current","voltage")
            @test 0 < maximum(abs,trial[key]["values"]) < maximum(abs,baseline[key]["values"])
        end
        for (tag,model,rating,value) in (("L1","inductor.rated_linear","current","2"),
                ("C1","capacitor.rated_linear","voltage","50"))
            applied = change(tag,"model.id"=>model,"nameplate.$rating"=>value)
            checked = run_case(tag * "-rated",applied["drawing_revision"])
            @test all(checked[k] == trial[k] for k in ("time_s","current","voltage"))
        end
        inductive = change("L1","rating.electrical.inductance"=>"0.01")
        larger_l = run_case("larger-L",inductive["drawing_revision"])
        @test larger_l["time_s"] == trial["time_s"]
        @test maximum(abs,larger_l["current"]["values"]) < maximum(abs,trial["current"]["values"])
        capacitive = change("C1","rating.electrical.capacitance"=>"0.00001")
        larger_c = run_case("larger-C",capacitive["drawing_revision"])
        @test larger_c["time_s"] == larger_l["time_s"]
        @test maximum(abs,larger_c["current"]["values"]) > maximum(abs,larger_l["current"]["values"])
        @test_throws ServiceError change("V1","rating.electrical.step_voltage"=>"0")
        @test_throws ServiceError change("G1","nameplate.resistance"=>"1")
        source = change("V1","rating.electrical.step_voltage"=>"2")
        twice = run_case("twice-voltage",source["drawing_revision"])
        @test twice["time_s"] == larger_c["time_s"]
        for channel in ("current","voltage")
            @test twice[channel]["values"] == 2 .* larger_c[channel]["values"]
        end
        restore = change("V1","rating.electrical.step_voltage"=>"1")
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>restore["drawing_revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        opened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        pid = opened["project_id"]
        saved = run_case("reopened",opened["revision"])
        @test all(saved[k] == larger_c[k] for k in ("time_s","current","voltage"))
        send("project.close",Dict("project_id"=>pid))
        saved_project = open_project(path).value.project
        for (tag,model,roles) in (("V1","source.step_voltage",("positive","negative")),
                ("G1","reference.circuit",("connection",)))
            id = only(row["owner_id"] for row in opened["equipment"] if row["name"] == tag)
            props = Dict(string(item.path)=>item.value for item in canonical_asset(saved_project,ProjectId(id)).common)
            @test props["model.id"] == model
            @test props["model.version"] == "1.0.0"
            @test all(props["terminal.$role.phases"] == "DC" for role in roles)
            if tag == "V1"
                step = props["electrical.step_voltage"].quantity
                @test step.orientation == AIMORAProject.OrientationInstantaneous
                @test step.value == parse_exact_decimal("1")
                @test step.unit == UnitId("V")
            else
                @test props["terminal.connection.catalog_role"] == "terminal"
                @test !any(startswith("electrical."),keys(props))
            end
        end
        for (tag,key) in (("V1","terminal.positive.sequence"),("G1","terminal.connection.catalog_role"),
                ("L1","terminal.in.phases"),("C1","model.definition_sha256"))
            data = copy(JSON3.read(read(path,String)))
            id = only(row["owner_id"] for row in opened["equipment"] if row["name"] == tag)
            asset = only(a for a in data[:semantic_views][:assets] if a[:identity][:id] == id)
            common = asset[:common]
            deleteat!(common,only(findall(item -> item[:path] == key,common)))
            damaged = joinpath(root,tag * ".aimora.yaml")
            write(damaged,JSON3.write(data))
            bytes = read(damaged)
            broken = send("project.open",Dict("path"=>damaged,"mode"=>"drafting"))
            pid = broken["project_id"]
            @test !broken["can_run_transient"]
            @test_throws ServiceError run_case("damaged",broken["revision"])
            send("project.close",Dict("project_id"=>pid))
            @test read(damaged) == bytes
        end
    end
end
end
