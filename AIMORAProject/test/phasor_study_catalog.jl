@testset "canonical Phasor study schemas and result contracts" begin
    schemas = phasor_study_schemas()
    contracts = phasor_result_contracts()
    @test length(schemas) == 17
    @test length(contracts) == 10
    @test length(Set(s.identity.uuid for s in schemas)) == 17
    @test length(Set(c.identity.uuid for c in contracts)) == 10
    @test isempty(intersect(Set(s.identity.uuid for s in schemas), Set(c.identity.uuid for c in contracts)))

    pf = phasor_study_schema_by_name("balanced_power_flow")
    @test pf.identity.name == ProjectId("study.balanced_power_flow")
    @test StaticPhasor in pf.representations

    hyb = phasor_study_schema_by_name("hybrid_emt_phasor")
    @test DynamicPhasorDAE in hyb.representations
    @test InstantaneousEMT in hyb.representations

    rat = phasor_study_schema_by_name("resilience_asset_twin")
    @test ReliabilityAsset in rat.representations

    cmap = Dict(string(c.identity.name) => Set(f.name for f in c.fields) for c in contracts)
    @test "all_clearing_resolved" in cmap["result.arc_flash_result"]
    @test "unresolved_clearing_buses" in cmap["result.arc_flash_result"]
    @test "base_dispatch_valid" in cmap["result.contingency_security_result"]
    @test "bare_soil_mode" in cmap["result.grounding_grid_result"]
    @test "effective_contact_rho_ohm_m" in cmap["result.grounding_grid_result"]

    @test_throws ArgumentError phasor_study_schema_by_name("nonexistent_study")
end
