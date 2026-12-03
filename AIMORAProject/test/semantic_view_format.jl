@testset "catalog-backed semantic views survive project save and reopen" begin
    fixture = asset_fixture()
    original_asset = fixture.asset
    symbol_asset = original_asset
    projection = ViewProjection(
        ObjectIdentity(ProjectId("projection.catalog_symbol")),
        ProjectId("view.single_line"),
        symbol_asset.identity.id,
        fixture.provenance,
    )
    base = fixture.project
    project = CanonicalProject(
        base.metadata,
        base.registry,
        base.units,
        collect(base.records),
        SemanticGraphs(view_projections = [projection]),
        AssetLibrary(assets = [symbol_asset]),
        base.hierarchy,
        base.control_system,
        base.event_scenarios,
        base.orchestration,
        base.verification,
        base.drawings,
    )

    mktempdir() do directory
        destination = joinpath(directory, "project.aimora.yaml")
        saved = save_project(destination, project)
        @test AIMORAFormats.format_succeeded(saved)
        opened = open_project(destination)
        @test AIMORAFormats.format_succeeded(opened)
        @test collect(opened.value.project.graphs.view_projections) == [projection]
        @test collect(opened.value.project.asset_library.assets) == [symbol_asset]
    end
end
