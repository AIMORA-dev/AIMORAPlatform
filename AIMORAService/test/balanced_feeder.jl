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
end
