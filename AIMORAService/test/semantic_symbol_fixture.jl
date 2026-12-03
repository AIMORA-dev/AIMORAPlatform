# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAProject
using AIMORACatalogs
using SHA

function semantic_symbol_fixture()
    example_module = Module(gensym(:SemanticSymbolExample))
    base = Base.include(example_module,
                        joinpath(pkgdir(AIMORAProject), "examples", "canonical_assets.jl"))
    provenance = base.asset.provenance
    asset = CanonicalAsset(
        base.asset.identity,
        base.asset.asset_type,
        collect(base.asset.common),
        collect(base.asset.realizations),
        provenance;
        catalog = CatalogBinding(
            ProjectReference(
                ReferenceCatalog,
                GlobalId("aimora://catalog/system/transformer.two_winding@1.0.0"),
            ),
            v"1.0.0",
            ContentDigest(bytes2hex(SHA.sha256(read(joinpath(
                dirname(pathof(AIMORACatalogs)), "..", "equipment", "system.toml"))))),
            provenance,
        ),
    )
    semantic_view_id = asset.identity.id
    semantic_projection = ViewProjection(
        ObjectIdentity(ProjectId("projection.semantic.transformer")),
        semantic_view_id,
        asset.identity.id,
        provenance,
    )
    document_id = ProjectId("drawing.document.symbols")
    drawing_view_id = ProjectId("drawing.view.symbols")
    layer_id = ProjectId("drawing.layer.symbols")
    document = DrawingDocument(
        ObjectIdentity(document_id), "Semantic symbols", [drawing_view_id], ProjectId[], provenance,
    )
    view = DrawingView(
        ObjectIdentity(drawing_view_id), document_id, "Model", DrawingModelSpace, provenance;
        semantic_view = semantic_view_id,
    )
    layer = DrawingLayer(ObjectIdentity(layer_id), document_id, "Equipment", provenance)
    projection = DrawingProjection(
        ObjectIdentity(ProjectId("drawing.projection.transformer")),
        drawing_view_id,
        semantic_projection.identity.id,
        layer_id,
        DrawingCoordinate(parse_exact_decimal("25"), parse_exact_decimal("40")),
        parse_exact_decimal("90"),
        parse_exact_decimal("1.5"),
        provenance,
    )
    workspace = DrawingWorkspace(
        documents = [document], views = [view], layers = [layer], projections = [projection],
    )
    project = CanonicalProject(
        base.project.metadata,
        base.project.registry,
        base.project.units,
        collect(base.project.records),
        SemanticGraphs(view_projections = [semantic_projection]),
        AssetLibrary(assets = [asset]),
        base.project.hierarchy,
        base.project.control_system,
        base.project.event_scenarios,
        base.project.orchestration,
        workspace,
    )
    return (; project, asset, projection, drawing_view_id)
end
