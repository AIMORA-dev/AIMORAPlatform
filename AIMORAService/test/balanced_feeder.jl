# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module BalancedFeederTests
using Test, AIMORAService, AIMORAProject
import AIMORA
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples",
    "core","balanced_feeder","build.jl"))

@testset "Balanced industrial supply and outgoing way" begin
    project = balanced_feeder()
    function verify(project)
        point(scenario) = AIMORAService._balanced_case(project,scenario,"revision")
        @test_throws ServiceError point("Unknown")
        base, peak = point("Base"), point("Peak")
        @test length(base.buses) == 6
        @test length(base.branches) == 5
        @test isempty(AIMORA.PowerFlowStudy.validate_case(base))
        @test isempty(AIMORA.PowerFlowStudy.validate_case(peak))
        @test base.revision != peak.revision
        @test base.frequency_hz == 50 && base.base_mva == 0.63
        @test only(base.grids).bus == "bus.grid"
        load(case, id) = only(l for l in case.loads if l.id == id)
        demand(case, id) = (load(case,id).p_kw, load(case,id).q_kvar)
        @test demand(base,"L21") == (90,30)
        @test demand(peak,"L21") == (125,45)
        @test demand(base,"L35") == (35,15)
        @test demand(peak,"L35") == (60,25)
        branch(id) = only(b for b in base.branches if b.id == id)
        @test (branch("T01").from,branch("T01").to) == ("bus.grid","bus.lv")
        @test branch("T01").loss_kw == 6.3
        @test branch("T01").test_temperature_c == 75
        @test branch("T01").uk_ratio == 0.04609772228646444
        @test branch("W21").length_km == 0.085 && branch("W35").length_km == 0.035
        @test branch("W21").ampacity_a == 350 && branch("W35").ampacity_a == 145
        @test branch("Q21").closed && branch("Q35").closed
        @test branch("Q21").rating_a == 400 && branch("Q35").rating_a == 160
    end
    verify(project)
    for (id,key,value) in (("W21","flow.shunt",1),("T01","nameplate.primary.tap_operating",1),
            ("T01","nameplate.frequency",nothing),("GRID01","flow.angle_degrees",false),
            ("W21","flow.circuits",true))
        asset = canonical_asset(project,ProjectId(id))
        items = [item for item in asset.common if string(item.path) != key]
        isnothing(value) || push!(items,AssetProperty(FieldPath(key),value,asset.provenance))
        rejected = AIMORAProject._replace_asset(project,AIMORAProject._asset_with(asset;common=items))
        @test_throws ServiceError AIMORAService._balanced_case(rejected,"Base","invalid")
    end
    options = AIMORAService._fixed_port_models(canonical_asset(project,ProjectId("Q21")))
    @test !any(m -> m["id"] == "breaker.rated_closed",AIMORAService._available_contact_models(options,false))
    @test any(m -> m["id"] == "breaker.rated_closed",AIMORAService._available_contact_models(options,true))
    q = canonical_asset(project,ProjectId("Q35"))
    props = [v for v in q.common if startswith(string(v.path),"nameplate.")]
    open_model = equipment_model_definitions()["breaker.rated_open"]
    digest = bytes2hex(sha256(equipment_model_signature(open_model)))
    append!(props,[AssetProperty(FieldPath(k),v,q.provenance)
        for (k,v) in AIMORACatalogs.equipment_model_binding(open_model,digest)])
    replace_q() = AIMORAProject._replace_asset(project,AIMORAProject._asset_with(q;common=props))
    disconnected = AIMORAService._balanced_case(replace_q(),"Base","open")
    @test any(d -> d.code == :unsupplied_bus,AIMORA.PowerFlowStudy.validate_case(disconnected))
    filter!(v -> string(v.path) != "nameplate.voltage",props)
    push!(props,AssetProperty(FieldPath("nameplate.voltage"),PhysicalValue(
        ScalarQuantity(parse_exact_decimal("11"),UnitId("kV"),OrientationScalar),q.provenance),q.provenance))
    @test_throws ServiceError AIMORAService._balanced_case(replace_q(),"Base","wrongVoltage")
    load = canonical_asset(project,ProjectId("L35"))
    missing = AIMORAProject._replace_asset(project,AIMORAProject._asset_with(load;
        realizations=StudyRealization[]))
    @test_throws ServiceError AIMORAService._balanced_case(missing,"Peak","incomplete")
    mktempdir() do root
        path = joinpath(root,"supply.aimora.yaml")
        saved = save_project(path,project)
        isnothing(saved.value) && error(string(saved.diagnostics))
        opened = open_project(path)
        isnothing(opened.value) && error(string(opened.diagnostics))
        verify(opened.value.project)
    end
end

@testset "Balanced load calculation uses signed demand and the connected nominal bus" begin
    mktempdir() do root
        path = joinpath(root,"loads.aimora.yaml")
        @test !isnothing(save_project(path,balanced_feeder()).value)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"load.sock"),
            session_token=repeat("l",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:request)),method,args).result
        stage = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        pid = stage["project_id"]
        original = stage["revision"]
        fields(p,q) = [Dict("field"=>"demand.active","unit"=>"kW","value"=>p),
                       Dict("field"=>"demand.reactive","unit"=>"kvar","value"=>q)]
        preview(items; scenario="Base", id="L35") = send("calculator.preview",Dict(
            "project_id"=>pid,"base_revision"=>stage["revision"],"asset"=>id,
            "scenario"=>scenario,"updates"=>items))
        function edit(attrs; operation="study.edit_demand")
            send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:load)),"operation"=>operation,"attributes"=>attrs,
                "semantic_ids"=>startswith(operation,"edit.") ? [] : ["L35"],"points"=>[]))
        end
        inductive = preview(fields("30","40"))
        @test inductive["bus"] == "bus.load35"
        @test inductive["nominal_kv_ll"] == 0.4
        @test inductive["apparent_kva"] ≈ 50.0
        @test inductive["nominal_current_a"] ≈ 50 / (sqrt(3)*0.4)
        @test inductive["power_factor"] ≈ 0.6
        @test inductive["reactive_direction"] == "inductive"
        @test length(inductive["formulas"]) == 3
        schema = send("calculator.load_draft",Dict())["fields"]
        inputs = [Dict("key"=>x["key"],"unit"=>x["unit"],"value"=>v)
            for (x,v) in zip(schema,("L35","30","40","0.4"))]
        draft = send("calculator.load_draft",Dict("inputs"=>inputs))
        @test [x["real"] for x in draft["outputs"]] ==
            [inductive[k] for k in ("apparent_kva","nominal_current_a","power_factor")]
        @test [x["formula"] for x in draft["outputs"]] == inductive["formulas"]
        @test draft["reactive_direction"] == inductive["reactive_direction"]
        @test preview(reverse(fields("30","40"))) == inductive
        capacitive = preview(fields("30","-40"))
        @test capacitive["reactive_direction"] == "capacitive"
        @test capacitive["reviewed"] != inductive["reviewed"]
        @test preview(fields("0","0"))["power_factor"] === nothing
        @test preview(fields("0","1"))["power_factor"] == 0.0
        @test preview(fields("1","0"))["power_factor"] == 1.0
        @test_throws ServiceError preview(fields("1","2");id="T01")
        @test_throws ServiceError preview(fields("-1","2"))
        @test_throws ServiceError preview(fields("1","2")[1:1])
        @test_throws ServiceError preview(repeat(fields("1","2"),2))
        bad = fields("1","2")
        bad[2]["unit"]="var"
        @test_throws ServiceError preview(bad)
        attrs = Dict("scenario"=>"Base","baseline"=>inductive["baseline"],
            "reviewed"=>inductive["reviewed"],"p_kw"=>"30","q_kvar"=>"40")
        for (k,v) in (("scenario","Peak"),("baseline",repeat("0",64)),("q_kvar","-40"),
                      ("p_kw","30.00000000000000001"),("output","50"))
            @test_throws ServiceError edit(merge(attrs,Dict(k=>v)))
        end
        @test send("project.describe",Dict("project_id"=>pid))["revision"] == original
        stage = edit(attrs)
        @test stage["revision"] != original
        @test_throws ServiceError edit(attrs)
        stage = edit(Dict();operation="edit.undo")
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        demand(scenario) = balanced_load_demand(open_project(path).value.project,ProjectId("L35"),scenario)
        @test demand("Base").p_kw == parse_exact_decimal("35")
        persisted() = AIMORAProject._declared_demand(
            canonical_asset(open_project(path).value.project,ProjectId("L35")),"Base")
        prior = persisted()
        stage = edit(Dict();operation="edit.redo")
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        @test demand("Base") == (p_kw=parse_exact_decimal("30"),q_kvar=parse_exact_decimal("40"))
        @test demand("Peak") == (p_kw=parse_exact_decimal("60"),q_kvar=parse_exact_decimal("25"))
        both = persisted()
        @test both.provenance == prior.provenance
        stage = edit(Dict("scenario"=>"Base","p_kw"=>"31","q_kvar"=>"40"))
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        one = persisted()
        @test one.provenance == prior.provenance
        for (a,b) in zip(both.parameters,one.parameters)
            if string(a.path) == "base.demand.active"
                @test a.provenance != b.provenance
                @test b.provenance == b.value.provenance
                @test b.provenance.licence.id == "LicenseRef-User"
            else
                @test a == b
            end
        end
    end
end

@testset "Industrial feeder checkout line endings preserve exact template bytes" begin
    installed = read(joinpath(@__DIR__, "..", "..", "..", "AIMORAResources",
        "AIMORACases", "examples", "core", "balanced_feeder", "feeder.aimora.yaml"), String)
    body = chomp(installed)
    @test !occursin(r"[\r\n]", body)
    lf = Vector{UInt8}(codeunits(body * "\n"))
    crlf = Vector{UInt8}(codeunits(body * "\r\n"))
    mktempdir() do root
        path = joinpath(root, "study.aimora.yaml")
        for bytes in (lf, crlf)
            AIMORAService._stage_industrial_feeder(path, bytes)
            @test read(path) == bytes
        end
        absent = joinpath(root, "absent.aimora.yaml")
        for invalid in (body, body * "\n\n", body * "\r\n\r\n", body * " \n",
                body * "\r", "{\n" * chop(body; head=1, tail=0) * "\n",
                replace(body, "Q35" => "Q36"; count=1) * "\n")
            bytes = Vector{UInt8}(codeunits(invalid))
            @test_throws ServiceError AIMORAService._stage_industrial_feeder(path, bytes)
            @test read(path) == crlf
            @test_throws ServiceError AIMORAService._stage_industrial_feeder(absent, bytes)
            @test !ispath(absent)
        end
    end
end

@testset "Training and study copies have distinct contact ownership" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"contact.sock"),
            session_token=repeat("s",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:request)),method,args).result
        pump = joinpath(root,"pump.aimora.yaml")
        examples = joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples","core")
        cp(joinpath(examples,"industrial_feeder","pump_station.aimora.yaml"),pump)
        original = read(pump)
        source = send("project.open",Dict("path"=>pump,"mode"=>"drafting"))
        @test source["training_drawing"] == "pump_station"
        @test !haskey(source,"balanced_feeder")
        create(path) = send("project.create",Dict("path"=>path,"name"=>"Feeder","mode"=>"industrial_feeder"))
        @test_throws ServiceError create(pump)
        path = joinpath(root,"balanced.aimora.yaml")
        stage = create(path)
        @test read(path) == read(joinpath(examples,"balanced_feeder","feeder.aimora.yaml"))
        @test read(pump) == original
        @test !haskey(stage,"training_drawing")
        @test stage["project_id"] != source["project_id"]
        @test all(s["valid"] for s in values(stage["balanced_feeder"]))
        @test_throws ServiceError create(path)
        pid = stage["project_id"]
        id = Dict("project_id"=>pid,"asset_id"=>"Q21")
        device = only(i for i in stage["drawing_scene"]["symbol_instances"] if i["owner_id"]=="Q21")
        inspect() = send("inspector.describe",merge(id,Dict("view_id"=>stage["drawing_view_id"],
            "projection_id"=>device["projection_id"])))
        before = inspect()
        @test before["values"]["contact.position"]["value"]=="CLOSED"
        change(model,revision) = send("inspector.commit",merge(id,Dict("base_revision"=>revision,
            "edits"=>[Dict("path"=>"model.id","value"=>model)])))
        opened = change("breaker.rated_open",before["revision"])
        @test opened["status"]=="accepted"
        for scenario in ("Base","Peak")
            point = opened["balanced_feeder"][scenario]
            @test !point["valid"]
            @test occursin("Unsupplied loads: L21, L35",point["reason"])
        end
        @test_throws ServiceError change("breaker.rated_closed",before["revision"])
        @test inspect()["values"]["contact.position"]["value"]=="OPEN"
        restored = change("breaker.rated_closed",inspect()["revision"])
        @test restored["balanced_feeder"]==stage["balanced_feeder"]
    end
end
end
