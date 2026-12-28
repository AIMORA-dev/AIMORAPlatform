# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Connected test. Supply AIMORA_STUDY_SOLVER_PATH in a configured engineering workspace.
module ConductorResultsTests
using Test, AIMORAService, JSON3
import AIMORA
const P = AIMORA.PowerFlowStudy
const L = AIMORA.LineParameters
const S = AIMORAService

@testset "Phase and neutral report from a radial workshop" begin
    labels = [:A,:B,:C,:N]
    wires = [L.overhead_wire(i; resistance_ohm_m=0.00042,gmr_m=0.004,
        diameter_m=0.011,x_m=0.45*(i-1),height_m=7.0,name=string(k))
        for (i,k) in enumerate(labels)]
    line = L.overhead_primitive(:yard,labels,wires,160.0,50.0,80.0,zeros(4,4);
        source="Synthetic workshop span")
    source = Dict{Symbol,ComplexF64}(:A=>230,:B=>230cispi(-2/3),:C=>230cispi(2/3),:N=>0)
    span = P.FourWireSpan("service","shop",line,:isolated)
    loads = [P.ConductorLoad("lights","shop",:A,:N,3600,540),
        P.ConductorLoad("machine","shop",:B,:C,5100,1900)]
    tree = P.ConductorTree("workshop-1/Base","grid","service",source,:solid,[span],loads,P.NeutralGround[])
    ratings = [P.ConductorRating(:yard,k,12) for k in (:A,:B,:C)]
    bases = [P.LegBase(:yard,:A,:N,230)]
    request = Dict("study"=>"unbalanced_power_flow","representation"=>"phase_domain",
        "fidelity"=>"conductor_tree","scenario"=>"Base","base_revision"=>"workshop-1")
    for (field,value) in ("study"=>"power_flow","representation"=>"positive_sequence",
                          "fidelity"=>"tap_control","unknown"=>"ignored")
        @test_throws S.ServiceError S._solve_conductors(tree,merge(request,Dict(field=>value)))
    end
    for key in ("scenario","base_revision")
        @test_throws S.ServiceError S._solve_conductors(tree,filter(p -> first(p) != key,request))
    end
    raw = S._solve_conductors(tree,request)
    point,report = S._conductor_report(tree,raw,ratings,bases)
    response = JSON3.read(JSON3.write(S._conductor_response(tree,raw,ratings,bases,"workshop-1","Base")))
    @test_throws S.ServiceError S._conductor_response(tree,raw,ratings,bases,"changed","Base")
    @test response.scenario == "Base" && response.signature == raw.signature
    @test isnothing(response.control_steps)
    shop = only(r for r in response.unbalance if r.bus == "shop")
    @test shop.status == "available" && shop.vuf_percent > 0
    @test shop.result_digest == point.output_digest
    rows = response.terminals
    @test length(rows) == length(point.terminals) == 16
    @test report.maximum_percent > 100 && !report.ratings_complete
    for t in point.terminals
        row = only(x for x in rows if x.id == t.id && x.conductor == string(t.conductor))
        @test row.bus == t.bus
        @test complex(row.voltage_real_v,row.voltage_imag_v) == t.voltage_v
        @test complex(row.current_real_a,row.current_imag_a) == t.current_a
        @test complex(row.p_w,row.q_var) ≈ t.voltage_v * conj(t.current_a)
        if t.conductor === :N
            @test isnothing(row.ampacity_a) && isnothing(row.loading_percent)
        end
    end
    @test isapprox(sum(x.p_w for x in rows if x.id == "machine.supply"),5100;atol=1e-4)
    @test Set(x.conductor for x in rows if x.id == "machine.supply") == Set(["B","C"])
    @test_throws S.ServiceError S._conductor_report(tree,raw,[ratings;ratings],bases)
    edited = deepcopy(tree)
    edited.loads[1] = P.ConductorLoad("lights","shop",:A,:N,4200,630)
    @test !P.current_result(edited,point)
    if isdefined(P,:current_unbalance)
        rows_vuf = P.voltage_unbalance(tree,point)
        @test P.current_unbalance(tree,point,rows_vuf)
        @test !P.current_unbalance(edited,point,rows_vuf)
        @test !P.current_unbalance(tree,point,reverse(rows_vuf))
    end
    corrupt = deepcopy(raw)
    pop!(corrupt.terminals)
    @test_throws S.ServiceError S._conductor_report(tree,corrupt,ratings,bases)
    @test_throws S.ServiceError S._conductor_rows(tree,corrupt,report)
    for wrong in ("shop","extra")
        altered = deepcopy(point)
        t = first(altered.terminals)
        altered.terminals[1] = P.ConductorTerminal(wrong == "extra" ? wrong : t.id,
            wrong,:A,t.voltage_v,t.current_a,t.power_va)
        @test_throws S.ServiceError S._conductor_rows(tree,altered,report)
    end
    taps = [P.FixedTap(k,1.0,:unity) for k in (:A,:B,:C)]
    bank = P.RegulatorBank("trim","regulated",:yard,taps)
    control(target) = P.TapControlCase(P.RegulatedTree(tree,[bank]),[
        P.TapControl("trim",:A,[0.975,1.0,1.025,1.05],2,"shop",:A,:N,target,3.0,:increase)])
    request["fidelity"] = "tap_control"
    settled = control(234.0)
    zip = P.ZIPTree(tree,P.ZIPProfile[])
    unsupported = P.TapControlCase(P.RegulatedTree(zip,[bank]),settled.controls)
    @test_throws S.ServiceError S._solve_conductors(unsupported,request)
    result = S._solve_conductors(settled,request)
    regulated,loading = S._conductor_report(settled,result,ratings,bases)
    applied = S._conductor_response(settled,result,ratings,bases,"workshop-1","Base")
    @test last(applied["control_steps"]).move == 0
    @test regulated === result.point
    @test all(c -> c.from.bus == "regulated",loading.conductors)
    blocked = control(260.0)
    failed = S._solve_conductors(blocked,request)
    @test failed.status == :tap_limit && isnothing(failed.point)
    @test_throws S.ServiceError S._conductor_report(blocked,failed,ratings,bases)
end

@testset "Fixed passive network with an explicit earth return" begin
    pins = [("in",:A),("out",:A),("out",:A),("out",:earth)]
    y = [1.0 -1 0 0; -1 1 0 0; 0 0 0.001 -0.001; 0 0 -0.001 0.001]
    device = AIMORA.PhysicalParameters.terminal_admittance("link",50,pins,y,"Synthetic series and shunt")
    load = P.ConductorLoad("lamp","out",:A,:earth,230,0)
    z = P.ZIPFractions(1,0,0)
    feeder = P.TerminalNetwork("bench/Base","grid","in",Dict{Symbol,ComplexF64}(:A=>230),
        [device],[load],[P.ZIPProfile("lamp",230,z,z)],P.VoltageBand(0.5,0.95,1.05))
    request = Dict("study"=>"unbalanced_power_flow","representation"=>"phase_domain",
        "fidelity"=>"terminal_network","scenario"=>"Base","base_revision"=>"bench")
    @test_throws S.ServiceError S._solve_conductors(feeder,merge(request,Dict("fidelity"=>"conductor_tree")))
    point = S._solve_conductors(feeder,request)
    @test point.status == :converged
    report = S._conductor_response(feeder,point,P.ConductorRating[],P.LegBase[],"bench","Base")
    @test isnothing(report["spans"]) && isnothing(report["legs"])
    @test isnothing(report["maximum_percent"]) && !report["ratings_complete"]
    @test all(r.status=="missing_phase" && isnothing(r.vuf_percent) for r in report["unbalance"])
    rows = report["terminals"]
    @test length(rows) == 8
    @test all(t["conductor"] != "N" && isnothing(t["ampacity_a"]) for t in rows)
    terminal(id) = only(t for t in rows if t["id"] == id)
    @test terminal("grid.earth.out")["conductor"] == "earth"
    @test terminal("grid.terminal")["p_w"] < 0
    @test terminal("link.2")["voltage_real_v"] ≈ 230/(1+0.001+1/230)
    @test terminal("link.2")["current_real_a"] < 0 < terminal("link.3")["current_real_a"]
    @test_throws S.ServiceError S._conductor_report(feeder,point,[P.ConductorRating(:link,:A,1)],P.LegBase[])
    altered = deepcopy(feeder)
    altered.elements[1].pins[4] = ("out",:N)
    @test_throws S.ServiceError S._conductor_response(altered,point,[],[],"bench","Base")
end
end

module WorkshopTests
using AIMORAService, Test, JSON3
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples",
    "core","workshop_feeder","build.jl"))
@testset "Four-wire feeder through ordinary project open and study run" begin
    mktempdir() do root
        path = joinpath(root,"workshop.aimora.yaml")
        project = workshop_feeder()
        saved = save_project(path,project)
        isnothing(saved.value) && error(string(saved.diagnostics))
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        opened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        @test opened["conductor_feeder"]["Base"]["valid"]
        @test !haskey(opened,"balanced_feeder")
        base = Dict("project_id"=>opened["project_id"],"base_revision"=>opened["revision"])
        pages() = send("project.describe",merge(base,Dict("sheet_range"=>Dict("first"=>1,"last"=>1))))
        settings = Dict("study"=>"unbalanced_power_flow","representation"=>"phase_domain",
            "fidelity"=>"conductor_tree")
        run(scenario,options=settings) = send("study.run",merge(base,options,Dict("scenario"=>scenario)))
        @test_throws ServiceError run("Base",Dict())
        @test_throws ServiceError run("Peak",merge(settings,Dict("study"=>"power_flow")))
        @test_throws ServiceError run("unknown")
        solved = run("Base")
        @test solved["terminal_owners"]["yard.to"] == "yard"
        @test !solved["ratings_complete"] && solved["maximum_percent"] < 100
        @test occursin("N to earth",JSON3.write(pages()))
        peak = run("Peak")
        @test peak["maximum_percent"] > 100 && peak["signature"] != solved["signature"]
        plot = JSON3.write(pages())
        @test occursin("Peak   /   Rev",plot)
        @test occursin("Overload   A",plot) && occursin("Rating unknown   N",plot)
        @test occursin("VUF   ",plot) && !occursin("unstudied_text",plot)
        labels = [i for i in peak["drawing_scene"]["items"] if haskey(i,"unstudied_text")]
        @test length(labels) == 7 && all(i -> i["unstudied_text"] == "Awaiting study",labels)
        @test_throws ServiceError run("Base",Dict("representation"=>"positive_sequence"))
        @test !occursin("N to earth",JSON3.write(pages()))
        function edit(op,targets=String[],attrs=Dict())
            stage = send("semantic.commit",merge(base,Dict("transaction_id"=>string(gensym(:op)),
                "operation"=>op,"semantic_ids"=>targets,"points"=>Any[],"attributes"=>attrs)))
            @test stage["status"] == "accepted"
            @test "study_results" in stage["invalidations"]
            base["base_revision"] = stage["revision"]
            @test !occursin("N to earth",JSON3.write(pages()))
        end
        stale = merge(base,settings,Dict("scenario"=>"Base"))
        @test_throws ServiceError edit("study.edit_demand",["lights"],Dict("scenario"=>"Base","p_kw"=>"4.2","q_kvar"=>"0.63"))
        edit("study.edit_demand",["lights"],Dict("scenario"=>"Base","p_w"=>"4200","q_var"=>"630"))
        @test_throws ServiceError send("study.run",stale)
        revised = run("Base")
        @test revised["signature"] != solved["signature"]
        @test revised["unbalance"] != solved["unbalance"]
        @test isapprox(sum(r["p_w"] for r in revised["terminals"] if r["id"]=="lights.supply"),4200;atol=1e-4)
        @test run("Peak")["terminals"] == peak["terminals"]
        edit("edit.undo")
        @test run("Base")["terminals"] == solved["terminals"]
        edit("edit.redo")
        @test send("project.save",base)["saved"]
        send("project.close",Dict("project_id"=>base["project_id"]))
        reopened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        base = Dict("project_id"=>reopened["project_id"],"base_revision"=>reopened["revision"])
        @test !occursin("N to earth",JSON3.write(pages()))
        fresh = run("Base")
        @test fresh["terminals"] == revised["terminals"]
        @test [r.vuf_percent for r in fresh["unbalance"]] == [r.vuf_percent for r in revised["unbalance"]]
        @test run("Peak")["terminals"] == peak["terminals"]

        # Reconnect one load without moving its route or modifying the other leg.
        prior = base["base_revision"]
        demand = Dict("scenario"=>"Base","p_w"=>"4200","q_var"=>"630")
        before = JSON3.write(pages())
        for fields in (Dict("phase"=>"B"), Dict("phase"=>"C","return_conductor"=>"C"),
                       Dict("phase"=>"N","return_conductor"=>"A"),
                       Dict("phase"=>"C","return_conductor"=>"earth"))
            @test_throws ServiceError edit("study.edit_demand",["lights"],merge(demand,fields))
            @test pages()["revision"] == prior
            @test JSON3.write(pages()) == before
        end
        edit("study.edit_demand",["lights"],merge(demand,Dict("phase"=>"C","return_conductor"=>"N")))
        @test occursin("lights   C–N",JSON3.write(pages()))
        function verify_leg(scenario,power)
            result = run(scenario)
            leg(tag) = [t for t in result["terminals"] if t["id"] == tag * ".supply"]
            @test Set(t["conductor"] for t in leg("lights")) == Set(["C","N"])
            @test Set(t["conductor"] for t in leg("machine")) == Set(["B","C"])
            @test all(t -> t["bus"] == "shop",leg("lights"))
            @test isapprox(sum(t["p_w"] for t in leg("lights")),power;atol=1e-4)
            return result
        end
        moved = verify_leg("Base",4200)
        verify_leg("Peak",5400)
        edit("edit.undo")
        @test occursin("lights   A–N",JSON3.write(pages()))
        @test run("Base")["terminals"] == revised["terminals"]
        edit("edit.redo")
        @test send("project.save",base)["saved"]
        send("project.close",Dict("project_id"=>base["project_id"]))
        after = open_project(path).value.project
        leg_model(doc) = only(canonical_asset(doc,ProjectId("lights")).realizations)
        leg_field(doc,key) = only(p for p in leg_model(doc).parameters if string(p.path)==key)
        @test leg_model(project).provenance == leg_model(after).provenance
        @test leg_field(project,"return") == leg_field(after,"return")
        @test leg_field(after,"phase").provenance.licence.id == "LicenseRef-User"
        watts = leg_field(after,"base.active")
        @test watts.provenance == watts.value.provenance
        @test watts.provenance.licence.id == "LicenseRef-User"
        @test watts.provenance != leg_field(after,"phase").provenance
        @test project.drawings.routes == after.drawings.routes
        @test project.drawings.projections == after.drawings.projections
        link(x) = only(c for c in x.graphs.physical_connections if c.port.value == "lights.supply")
        @test link(project).identity == link(after).identity
        @test link(project).node == link(after).node
        @test Set(m.port_carrier.name.value for m in link(after).mappings) == Set(["carrier.C","carrier.N"])
        @test all(m -> m.port_carrier == m.node_carrier,link(after).mappings)
        opened = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        base = Dict("project_id"=>opened["project_id"],"base_revision"=>opened["revision"])
        @test !occursin("N to earth",JSON3.write(pages()))
        @test verify_leg("Base",4200)["terminals"] == moved["terminals"]
        verify_leg("Peak",5400)
    end
end
end
