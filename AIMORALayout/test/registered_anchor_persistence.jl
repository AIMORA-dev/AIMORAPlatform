# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module RegisteredAnchorPersistenceTests
using Test
using AIMORAProject
using AIMORALayout
using AIMORASymbols

@testset "Generated registered terminal anchor persistence" begin
    revision = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    base_project = revision.project
    base_schema = first(base_project.registry.schemas)
    source = base_schema.provenance
    schema = SemanticSchema(SemanticSchemaIdentity(
        Base.UUID("a2c6e005-d980-4fd0-97b9-1d8e152d8a81"), base_schema.identity.namespace,
        ProjectId("view.registered_anchor"), v"1.0.0"),
        [SchemaField("label", SchemaString; required = true)], source)
    registry = SemanticSchemaRegistry(collect(base_project.registry.namespaces),
        [collect(base_project.registry.schemas); schema])
    semantic_view = ProjectId("view.canonical_anchor")
    record = CanonicalRecord(ObjectIdentity(semantic_view), schema.identity,
        [CanonicalField("label", "Registered anchor persistence")], source)
    document_id = ProjectId("drawing.document.anchor")
    view_id = ProjectId("drawing.view.anchor")
    layer_id = ProjectId("drawing.layer.anchor")
    workspace = DrawingWorkspace(
        documents = [DrawingDocument(ObjectIdentity(document_id), "Anchors", [view_id], ProjectId[], source)],
        views = [DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source;
            semantic_view)],
        layers = [DrawingLayer(ObjectIdentity(layer_id), document_id, "Connections", source)])
    project = CanonicalProject(base_project.metadata, registry, base_project.units,
        [collect(base_project.records); record], base_project.graphs, base_project.asset_library,
        base_project.hierarchy, base_project.control_system, base_project.event_scenarios,
        base_project.orchestration, workspace)
    physical_before = project_physics_hash(project)
    connection = only(project.graphs.physical_connections)
    port = only(project.graphs.ports)
    library = load_library(normpath(joinpath(dirname(pathof(AIMORASymbols)), "..")))
    anchor = registered_terminal_anchor(port.identity.id, library.symbols["power.busbar"], "left";
        rotation_degrees = 90, scale = parse_exact_decimal("1.25"))
    @test last(anchor).x == parse_exact_decimal("0")
    @test last(anchor).y == parse_exact_decimal("-12.5")
    request = LayoutRequest(view_id, layer_id, source; terminal_anchors = [anchor],
        options = LayoutOptions(materialize_pages = false))
    generated = generate_schematic(project, request)
    route = only(generated.project.drawings.routes)
    placement = only(filter(item -> item.semantic_owner == port.owner, generated.plan.placements))
    expected = translate_drawing_coordinate(placement.position, last(anchor))
    @test first(route.points) == expected
    @test route.semantic_connection == connection.identity.id
    @test project_physics_hash(generated.project) == physical_before
    @test collect(generated.project.graphs.ports) == collect(project.graphs.ports)
    @test collect(generated.project.graphs.physical_connections) == collect(project.graphs.physical_connections)
    mktempdir() do temporary
        root = joinpath(temporary, "RegisteredAnchors")
        save_project_directory(root, generated.project)
        reopened = open_project(joinpath(root, "project.aimora.yaml"))
        isnothing(reopened.value) && error("Canonical reopen failed: $(repr(reopened.diagnostics))")
        @test isempty(reopened.diagnostics)
        reopened_project = reopened.value.project
        @test project_physics_hash(reopened_project) == physical_before
        @test first(only(reopened_project.drawings.routes).points) == expected
        @test only(reopened_project.drawings.routes).semantic_connection == ProjectId("connection.demo")
        verifier = joinpath(temporary, "verify_registered_anchors.jl")
        expected_x = string(expected.x.coefficient, "e", expected.x.exponent)
        expected_y = string(expected.y.coefficient, "e", expected.y.exponent)
        write(verifier, """
        using AIMORAProject, Test
        opened = open_project(ARGS[1])
        isnothing(opened.value) && error("Canonical reopen failed: " * repr(opened.diagnostics))
        @test isempty(opened.diagnostics)
        project = opened.value.project
        @test project_physics_hash(project).sha256 == $(repr(physical_before.sha256))
        @test only(project.graphs.ports).identity.id == ProjectId("port.demo")
        @test only(project.graphs.physical_connections).identity.id == ProjectId("connection.demo")
        route = only(project.drawings.routes)
        @test route.semantic_connection == ProjectId("connection.demo")
        @test first(route.points) == DrawingCoordinate(parse_exact_decimal($(repr(expected_x))), parse_exact_decimal($(repr(expected_y))))
        println("REGISTERED_ANCHOR_FRESH_PROCESS_REOPEN_VERIFIED")
        """)
        julia = Base.julia_cmd()
        output = read(`$julia --startup-file=no --threads=1 --project=$(pkgdir(AIMORALayout)) $verifier $(joinpath(root, "project.aimora.yaml"))`, String)
        @test occursin("REGISTERED_ANCHOR_FRESH_PROCESS_REOPEN_VERIFIED", output)
    end
end
println("GENERATED_REGISTERED_ANCHOR_PERSISTENCE_VERIFIED")
end
