# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using Test, AIMORAProject, AIMORALayout
import AIMORACatalogs, SHA

@testset "Canonical catalogue selects registered schematic symbols" begin
    @test_throws ArgumentError DrawingCoordinate(1 // 0, 0 // 1)
    @test_throws ArgumentError DrawingCoordinate(1 // 3, 0 // 1)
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

    @testset "Declared visual terminal survives split publication and regeneration" begin
        graph_module = Module(gensym(:RegisteredTerminalGraph))
        graph = Base.include(graph_module, joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl")).project
        source = fixture.asset.provenance
        document_id, view_id, layer_id =
            ProjectId.(["drawing.document.binding", "drawing.view.binding", "drawing.layer.binding"])
        workspace = DrawingWorkspace(
            documents = [DrawingDocument(ObjectIdentity(document_id), "Bindings", [view_id], ProjectId[], source)],
            views = [DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source;
                semantic_view = owner)],
            layers = [DrawingLayer(ObjectIdentity(layer_id), document_id, "Equipment", source)])
        linked = CanonicalProject(graph.metadata, graph.registry, graph.units, collect(graph.records),
            graph.graphs, project.asset_library, graph.hierarchy, graph.control_system,
            graph.event_scenarios, graph.orchestration, workspace)
        terminal = only(linked.graphs.ports).identity.id
        binding = DrawingTerminalBinding(terminal, "power.busbar", "right")
        request = LayoutRequest(view_id, layer_id, source; terminal_bindings = [binding])
        generated = generate_schematic(linked, request).project
        @test project_physics_hash(generated) == project_physics_hash(linked)
        route = only(generated.drawings.routes)
        @test route.semantic_connection == only(linked.graphs.physical_connections).identity.id
        projection = only(p for p in generated.drawings.projections if !isempty(p.terminal_bindings))
        @test only(projection.terminal_bindings) == binding
        @test first(route.points) == translate_drawing_coordinate(projection.position,
            last(registered_terminal_anchor(terminal, symbol, "right")))
        line_id = ProjectId("entity.authored.line")
        line = DrawingEntity(ObjectIdentity(line_id), view_id, layer_id, ProjectId("entity.line"),
            [DrawingCoordinate(310//1, 150//1), DrawingCoordinate(335//1, 150//1)], source)
        authored = replay_commands(generated, plan_drafting_edit(generated, ProjectId("action.line");
            additions = [line]).commands)
        authored = replay_commands(authored, plan_drafting_group_creation(authored,
            ProjectId("action.group"), view_id, [line_id], "Authored notes").commands)
        authored = replay_commands(authored, plan_drafting_selection_set_creation(authored,
            ProjectId("action.selection"), view_id, [line_id], "Authored notes").commands)
        authored = replay_commands(authored, plan_drafting_link_update(authored, ProjectId("action.link"),
            view_id, [line_id], "https://example.org/drawing").commands)
        for materialize_pages in (true, false)
            relayout = LayoutRequest(view_id, layer_id, source; mode = LayoutFull,
                options = LayoutOptions(; materialize_pages))
            result = generate_schematic(authored, relayout).project
            @test result.drawings.entities == authored.drawings.entities
            @test result.drawings.groups == authored.drawings.groups
            @test result.drawings.selection_sets == authored.drawings.selection_sets
            @test result.drawings.links == authored.drawings.links
        end
        mktempdir() do directory
            destination = joinpath(directory, "bound")
            @test !isnothing(save_project_directory(destination, generated).value)
            reopened = open_project(destination).value.project
            @test drawing_record(reopened.drawings, projection.identity.id) == projection
            revised = LayoutRequest(view_id, layer_id, source; mode = LayoutFull, origin_x = 450)
            reopened_layout = generate_schematic(reopened, revised).project
            replacement = drawing_record(reopened_layout.drawings, projection.identity.id)
            @test replacement.position != projection.position
            @test only(replacement.terminal_bindings) == binding
            @test first(only(reopened_layout.drawings.routes).points) ==
                translate_drawing_coordinate(replacement.position,
                    last(registered_terminal_anchor(terminal, symbol, "right")))
            @test project_physics_hash(reopened_layout) == project_physics_hash(linked)
        end
        conflict = LayoutRequest(view_id, layer_id, source;
            terminal_bindings = [DrawingTerminalBinding(terminal, "power.busbar", "left")])
        @test_throws ArgumentError generate_schematic(generated, conflict)
        unknown = LayoutRequest(view_id, layer_id, source;
            terminal_bindings = [DrawingTerminalBinding(terminal, "power.busbar", "no-such-port")])
        @test_throws ArgumentError generate_schematic(linked, unknown)
        wrong_symbol = LayoutRequest(view_id, layer_id, source;
            terminal_bindings = [DrawingTerminalBinding(terminal, "power.source", "right")])
        @test_throws ArgumentError generate_schematic(linked, wrong_symbol)
        numeric_conflict = LayoutRequest(view_id, layer_id, source;
            terminal_anchors = [terminal => projection.position])
        @test_throws ArgumentError generate_schematic(generated, numeric_conflict)
        node_projection = only(p for p in generated.drawings.projections if isempty(p.terminal_bindings))
        misplaced = DrawingProjection(node_projection.identity, node_projection.view,
            node_projection.semantic_projection, node_projection.layer, node_projection.position,
            node_projection.rotation_degrees, node_projection.scale, node_projection.provenance;
            terminal_bindings = [binding])
        @test_throws SemanticValidationError replay_commands(generated,
            [ProjectCommand(ProjectId("action.misplaced.anchor"), ReplaceDrawingRecordPatch(misplaced))])
    end
end
println("CANONICAL_SCHEMATIC_SYMBOL_SELECTION_VERIFIED")
