# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using Test, AIMORAProject, AIMORALayout
import AIMORACatalogs, SHA

@testset "Canonical catalogue selects registered schematic symbols" begin
    fixture = include(joinpath(pkgdir(AIMORAProject), "examples", "canonical_assets.jl"))
    base = fixture.project
    hash = bytes2hex(SHA.sha256(read(joinpath(pkgdir(AIMORACatalogs), "equipment", "system.toml"))))
    function with_binding(uri, digest = hash, version = v"1.0.0")
        original = fixture.asset
        asset = CanonicalAsset(original.identity, original.asset_type, collect(original.common),
            collect(original.realizations), original.provenance; catalog = CatalogBinding(
                ProjectReference(ReferenceCatalog, GlobalId(uri)), version, ContentDigest(digest), original.provenance))
        CanonicalProject(base.metadata, base.registry, base.units, collect(base.records), base.graphs,
            AssetLibrary(assets = [asset]))
    end
    project = with_binding("aimora://catalog/system/power.busbar@1.0.0")
    physics_before = project_physics_hash(project)
    resolved = resolve_schematic_symbols(project)
    @test isempty(resolved.diagnostics)
    owner, symbol = only(resolved.symbols)
    @test owner == fixture.asset.identity.id
    @test symbol.id == "power.busbar"
    request = LayoutRequest(ProjectId("drawing.view.symbols"), ProjectId("drawing.layer.symbols"),
        fixture.asset.provenance; origin_x = 17, origin_y = -23,
        terminal_anchors = [ProjectId("port.bus") => DrawingCoordinate(parse_exact_decimal("0.25"), parse_exact_decimal("0.5"))])
    adapted = AIMORALayout._registered_symbol_layout_request(request, resolved.symbols)
    @test adapted.view == request.view
    @test adapted.layer == request.layer
    @test adapted.provenance == request.provenance
    @test (adapted.origin_x, adapted.origin_y) == (17, -23)
    @test adapted.terminal_anchors == request.terminal_anchors
    @test only(adapted.node_metrics).semantic_owner == owner
    @test only(adapted.node_metrics).width > 0
    @test only(adapted.node_metrics).height > 0
    overridden = LayoutRequest(request.view, request.layer, request.provenance;
        node_metrics = [LayoutNodeMetric(owner, 200, 80)])
    preserved = AIMORALayout._registered_symbol_layout_request(overridden, resolved.symbols)
    @test only(preserved.node_metrics).width == 200
    @test only(preserved.node_metrics).height == 80
    @test only(schematic_representation_diagnostics(project)).code == :unverified_terminal_mapping
    @test project_physics_hash(project) == physics_before
    @test first.(resolve_schematic_symbols(project).symbols) == first.(resolved.symbols)
    stale = resolve_schematic_symbols(with_binding("aimora://catalog/system/power.busbar@1.0.0", repeat("0", 64)))
    @test isempty(stale.symbols)
    @test only(stale.diagnostics).code == :catalogue_content_mismatch
    missing = resolve_schematic_symbols(with_binding("aimora://catalog/system/absent@1.0.0"))
    @test isempty(missing.symbols)
    @test only(missing.diagnostics).code == :missing_catalogue_entry
    unsupported = resolve_schematic_symbols(with_binding("aimora://catalog/system/power.busbar@2.0.0", hash, v"2.0.0"))
    @test only(unsupported.diagnostics).code == :unsupported_catalogue_version
    @test only(schematic_representation_diagnostics(with_binding("aimora://catalog/system/absent@1.0.0"))).owner == owner
end
println("CANONICAL_SCHEMATIC_SYMBOL_SELECTION_VERIFIED")
