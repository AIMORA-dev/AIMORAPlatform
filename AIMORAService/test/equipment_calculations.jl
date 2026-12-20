# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module EquipmentCalculationTests
using Test, AIMORAProject, AIMORAService
import AIMORA
const S=AIMORAService
const E=AIMORA.PhysicalParameters
const P=AIMORA.PowerFlowStudy
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples","core","balanced_feeder","build.jl"))
function errorcode(f)
    try
        f()
        :accepted
    catch err
        err isa E.CalculationError || rethrow()
        err.code
    end
end
@testset "Revision and lock checks on cable and winding calculations" begin
    mktempdir() do root
        project=balanced_feeder(;calculations=true)
        w=canonical_asset(project,ProjectId("W21"))
        function session(project,file)
            path=joinpath(root,file*".aimora.yaml")
            @test !isnothing(save_project(path,project).value)
            opened=open_project(path).value
            S.DraftingSession(opened,ProjectId("model.overview"),ProjectId("layer.power"),
                S.ServiceLimits(),"sha256:"*opened.id.sha256;inline_updates=true)
        end
        function fixture(locked)
            prop=AssetProperty(FieldPath("policy.length_locked"),locked,w.provenance)
            edited=AIMORAProject._asset_with(w;common=[w.common... ,prop])
            AIMORAProject._replace_asset(project,edited)
        end
        updates=[:length_m=>parse_exact_decimal("95")]
        preview(s,entries=updates)=S._length_preview(s,"Base","W21",entries)
        @test errorcode(()->preview(session(project,"unknown"))) == :missing
        @test errorcode(()->preview(session(fixture(true),"locked"))) == :locked
        s=session(fixture(false),"editable")
        initial=S.drafting_revision(s)
        snapshot()=S._balanced_case(s.revision.project,"Base",S.drafting_revision(s))
        @test errorcode(()->preview(s,vcat(updates,updates))) == :duplicate
        @test S.drafting_revision(s)==initial && isempty(s.history.undo)
        tx=S._branch_preview(snapshot(),"T01",();source="source.lv400",locks=())
        @test first(tx.candidate.outputs).value ≈ .01+.045im
        @test S._winding_current(snapshot(),"T01",:primary).values.i ≈ 33.07 atol=.01
        @test S._winding_current(snapshot(),"T01",:secondary).values.i ≈ 909.33 atol=.01
        a=preview(s)
        standalone=S._branch_preview(snapshot(),"W21",updates;source=w.provenance.id.value,locks=(:ampacity_a,))
        @test standalone.candidate.signature==a.candidate.signature
        @test a.current.values.length_km==.085
        @test a.candidate.values.length_km==.095
        @test a.current.values.temperature_c==75
        @test a.current.signature != a.candidate.signature
        command(op,attrs=Dict())=S._commit_drafting!(s,Dict("base_revision"=>S.drafting_revision(s),
            "transaction_id"=>string(gensym(:edit)),"semantic_ids"=>op=="calculator.apply_length" ? ["W21"] : String[],
            "operation"=>op,"attributes"=>attrs,"points"=>[]))
        fields=Dict("length_m"=>"95","scenario"=>"Base","baseline"=>a.current.signature,"reviewed"=>a.signature)
        apply(attrs)=command("calculator.apply_length",attrs)
        @test errorcode(()->apply(merge(fields,Dict("length_m"=>"96"))))==:stale
        @test errorcode(()->apply(merge(fields,Dict("length_m"=>"95.00000000000000001"))))==:stale
        @test S.drafting_revision(s)==initial && isempty(s.history.undo)
        S._activate_drafting_study_backend!()
        point=Base.invokelatest(P.run_power_flow,snapshot())
        @test P.current_result(snapshot(),point)
        seed=S._series_seed(s,"Base",point,"W21")
        @test seed.order==(:A,:B,:C)
        @test seed.source==point.signature
        rows = S._cable_phasors(snapshot(),point)
        @test length(rows)==6
        ordered = filter(row->row["id"]=="W21",rows)
        @test [row["phase"] for row in ordered]==["A","B","C"]
        for (i,row) in pairs(ordered)
            @test complex(row["current_real_a"],row["current_imag_a"]) == seed.current_a[i]
            @test complex(row["drop_real_v"],row["drop_imag_v"]) == seed.drop_v[i]
            @test row["resistance_ohm"] == seed.rl.r_ohm && row["inductance_h"] == seed.rl.l_h
        end
        corrupt = deepcopy(point)
        index = findfirst(t->t.id=="W21.from",corrupt.terminals)
        old = corrupt.terminals[index]
        corrupt.terminals[index] = P.TerminalResult(old.id,old.bus,old.current_a+1,old.p_kw,old.q_kvar)
        @test errorcode(()->S._cable_phasors(snapshot(),corrupt))==:stale
        @test abs(seed.current_a[1]) ≈ only(t.current_a for t in point.terminals if t.id=="W21.from")
        @test errorcode(()->S._series_seed(s,"Peak",point,"W21"))==:stale
        @test errorcode(()->S._series_seed(s,"Base",point,"T01"))==:invalid_input
        @test apply(fields)["status"]=="accepted"
        @test !P.current_result(snapshot(),point)
        @test errorcode(()->S._series_seed(s,"Base",point,"W21"))==:stale
        @test length(s.history.undo)==1
        @test errorcode(()->apply(fields))==:stale
        length_now()=preview(s,()).current.values.length_km
        @test length_now()==.095
        @test command("edit.undo")["status"]=="accepted"
        @test length_now()==.085
        @test command("edit.redo")["status"]=="accepted"
        @test length_now()==.095
        reopened=session(s.revision.project,"reopened")
        @test preview(reopened,()).current.values.length_km==.095
        @test errorcode(()->S._length_preview(reopened,"Base","W21",updates;expected=a.current.signature))==:stale
    end
end

@testset "Explicit unreduced geometry, full conductance and migration" begin
    ids=[:A,:B,:C,:N]
    rows=[(;id,phase=i,resistance_ohm_m=0.00018,gmr_m=.007,diameter_m=.02,
        x_m=(i-1)*.6,height_m=10.) for (i,id) in enumerate(ids)]
    g=(order=ids,s_per_m=zeros(4,4))
    cable=[(;id,radius_m=.01,x_m=(i-1)*.15,depth_m=1.,resistivity_ohm_m=1.72e-8,
        relative_permittivity=2.3,relative_permeability=1.) for (i,id) in enumerate(ids)]
    function preview(kind,items,G;source="synthetic",rev="1")
        S._geometry_preview(:example,rev,kind,items;source,frame="surface",length_m=100.,
            frequency_hz=50.,soil_ohm_m=100.,conductance=G)
    end
    for (kind,items,G) in ((:modified_carson,rows,g),(:cable,cable,nothing))
        a=preview(kind,items,G)
        migrated=preview(kind,items,G;source="migrated")
        @test migrated.sample.z==a.sample.z && migrated.sample.y==a.sample.y
        @test migrated.signature!=a.signature && migrated.sample.signature!=a.sample.signature
        @test preview(kind,items,G;rev="2").signature!=a.signature
        @test a.order==Tuple(ids)
        @test all(m -> size(m)==(4,4),values(a.rlgc))
        @test errorcode(()->preview(kind,[items[1],items[1]],G))==:duplicate
        @test errorcode(()->preview(kind,[items[1],merge(items[2],(x_m=items[1].x_m,))],G))==:invalid_input
        @test errorcode(()->preview(kind,[merge(items[1],(x_m=true,))],G))==:invalid_input
        @test errorcode(()->preview(kind,items,G;source=""))==:invalid_input
    end
    @test errorcode(()->preview(:modified_carson,rows,nothing))==:invalid_input
    @test errorcode(()->preview(:modified_carson,rows,merge(g,(order=reverse(ids),))))==:invalid_input
    @test errorcode(()->preview(:cable,cable,g))==:invalid_input
    @test errorcode(()->preview(:cable,[(id=:A,radius_m=.01,x_m=0.,depth_m=1.)],nothing))==:invalid_input
end
end
