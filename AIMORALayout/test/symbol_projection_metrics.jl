# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module SymbolProjectionMetricTests
using Test, AIMORAProject, AIMORALayout
import AIMORASymbols

@testset "Registered layout metrics preserve transformed projection envelopes" begin
    fixture = include(joinpath(pkgdir(AIMORAProject), "examples", "canonical_assets.jl"))
    base = fixture.project
    owner = fixture.asset.identity.id
    source = fixture.asset.provenance
    document_id = ProjectId("drawing.document.metrics")
    view_id = ProjectId("drawing.view.metrics")
    layer_id = ProjectId("drawing.layer.metrics")
    semantic = ViewProjection(ObjectIdentity(ProjectId("projection.semantic.metrics")), owner, owner, source)
    document = DrawingDocument(ObjectIdentity(document_id), "Projection metrics", [view_id], ProjectId[], source)
    view = DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source; semantic_view = owner)
    layer = DrawingLayer(ObjectIdentity(layer_id), document_id, "Equipment", source)
    function with_projection(rotation, scale)
        projection = DrawingProjection(ObjectIdentity(ProjectId("drawing.projection.metrics")), view_id,
            semantic.identity.id, layer_id, DrawingCoordinate(parse_exact_decimal("25"), parse_exact_decimal("40")),
            parse_exact_decimal(rotation), parse_exact_decimal(scale), source)
        workspace = DrawingWorkspace(documents = [document], views = [view], layers = [layer], projections = [projection])
        CanonicalProject(base.metadata, base.registry, base.units, collect(base.records),
            SemanticGraphs(view_projections = [semantic]), base.asset_library, base.hierarchy,
            base.control_system, base.event_scenarios, base.orchestration, workspace)
    end
    symbol = AIMORASymbols.load_library(pkgdir(AIMORASymbols)).symbols["power.busbar"]
    selected = [owner => symbol]
    request = LayoutRequest(view_id, layer_id, source)
    project = with_projection("90", "1.5")
    validate_project(project)
    physics_before = project_physics_hash(project)
    projections_before = collect(project.drawings.projections)
    metric = only(AIMORALayout._registered_symbol_layout_request(request, selected; project).node_metrics)
    @test metric.semantic_owner == owner
    @test metric.width == ceil(Int, 3 * max(abs(symbol.bounds.minimum.y.value), abs(symbol.bounds.maximum.y.value)))
    @test metric.height == ceil(Int, 3 * max(abs(symbol.bounds.minimum.x.value), abs(symbol.bounds.maximum.x.value)))
    @test project_physics_hash(project) == physics_before
    @test collect(project.drawings.projections) == projections_before
    arbitrary = with_projection("45.1", "1.25")
    conservative = only(AIMORALayout._registered_symbol_layout_request(request, selected; project = arbitrary).node_metrics)
    radius = maximum(abs(x) + abs(y) for x in (symbol.bounds.minimum.x.value, symbol.bounds.maximum.x.value),
        y in (symbol.bounds.minimum.y.value, symbol.bounds.maximum.y.value))
    @test conservative.width == ceil(Int, 5 // 2 * radius)
    @test conservative.height == conservative.width
    override = LayoutRequest(view_id, layer_id, source; node_metrics = [LayoutNodeMetric(owner, 200, 80)])
    preserved = only(AIMORALayout._registered_symbol_layout_request(override, selected; project).node_metrics)
    @test (preserved.width, preserved.height) == (200, 80)
end
println("TRANSFORMED_SYMBOL_LAYOUT_METRICS_VERIFIED")
end
