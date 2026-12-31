@testset "canonical Phasor study schemas and result contracts" begin
    schemas = phasor_study_schemas()
    contracts = phasor_result_contracts()
    @test length(schemas) == 16
    @test length(contracts) == 7
    @test length(Set(s.identity.uuid for s in schemas)) == 16
    @test length(Set(c.identity.uuid for c in contracts)) == 7
    @test isempty(intersect(Set(s.identity.uuid for s in schemas), Set(c.identity.uuid for c in contracts)))

    pf = phasor_study_schema_by_name("balanced_power_flow")
    @test pf.identity.name == ProjectId("study.balanced_power_flow")
    @test StaticPhasor in pf.representations

    hyb = phasor_study_schema_by_name("hybrid_emt_phasor")
    @test DynamicPhasorDAE in hyb.representations
    @test InstantaneousEMT in hyb.representations

    @test_throws ArgumentError phasor_study_schema_by_name("nonexistent_study")
end
