# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLayoutTests

using AIMORALayout, AIMORAProject, Test
using AIMORAService: ServiceConfiguration, ServiceError, ServiceState, dispatch_request!
include("semantic_symbol_fixture.jl")

@testset "Ordinary schematic layout uses canonical drawing history and split save" begin
    symbol = semantic_symbol_fixture()
    base = symbol.project
    graph = Base.include(Module(gensym(:LayoutGraph)),
        joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl")).project.graphs
    graphs = SemanticGraphs(nodes = collect(graph.nodes), ports = collect(graph.ports),
        physical_connections = collect(graph.physical_connections),
        view_projections = collect(base.graphs.view_projections))
    project = CanonicalProject(base.metadata, base.registry, base.units, collect(base.records),
        graphs, base.asset_library, base.hierarchy, base.control_system, base.event_scenarios,
        base.orchestration, base.verification, base.drawings)
    view = only(base.drawings.views)
    layer = only(base.drawings.layers)
    binding = DrawingTerminalBinding(only(graphs.ports).identity.id, "transformer.two_winding", "primary")
    request = LayoutRequest(view.identity.id, layer.identity.id, view.provenance;
        mode = LayoutFull, origin_x = 450, terminal_bindings = [binding])
    initial = generate_schematic(project, request).project
    mktempdir() do directory
        path = joinpath(directory, "schematic")
        @test save_project_directory(path, initial).value !== nothing
        root = joinpath(path, "project.aimora.yaml")
        root_bytes = read(root)
        models = [joinpath(path, "model", file) for file in readdir(joinpath(path, "model"))]
        model_bytes = read.(models)
        configuration = ServiceConfiguration(endpoint = joinpath(directory, "layout.sock"),
            session_token = repeat("a", 64), allowed_roots = [directory])
        service = ServiceState(configuration)
        opened = dispatch_request!(service, "open", "project.open",
            Dict("path" => root, "mode" => "drafting")).result
        @test "layout.full" in opened["edit_operations"]
        function edit(operation, revision; ids = String[])
            request_id = string(gensym(:layout))
            return dispatch_request!(service, request_id, "semantic.commit", Dict(
                "project_id" => opened["project_id"], "base_revision" => revision,
                "transaction_id" => request_id, "operation" => operation,
                "semantic_ids" => ids, "points" => [], "attributes" => Dict{String,Any}(),
            )).result
        end
        for (symbol_id, guidance) in (("power.busbar", "new compact circuit drawing"),
                ("transformer.two_winding", "three-phase AC schematic"),
                ("measurement.current_transformer", "canonical equipment"))
            catalogue_id = "aimora://catalog/system/$symbol_id@1.0.0"
            @test !opened["equipment_library"][catalogue_id]["available"]
            placement_error = try
                dispatch_request!(service, "place-$symbol_id", "semantic.commit", Dict(
                    "project_id" => opened["project_id"], "base_revision" => opened["revision"],
                    "transaction_id" => "place-$symbol_id", "operation" => "equipment.place",
                    "semantic_ids" => [catalogue_id], "points" => [[10, 10]],
                    "attributes" => Dict("catalog_id" => catalogue_id, "assembly" => false),
                ))
                nothing
            catch exception
                exception
            end
            @test placement_error isa ServiceError && placement_error.code == "SEMANTIC_EDIT_UNAVAILABLE"
            @test placement_error isa ServiceError && occursin("typed terminals", placement_error.message)
            @test placement_error isa ServiceError && occursin(guidance, placement_error.message)
            after = dispatch_request!(service, "check-$symbol_id", "project.describe",
                Dict("project_id" => opened["project_id"])).result
            @test after["revision"] == opened["revision"]
            @test after["drawing_scene"] == opened["drawing_scene"]
            @test !after["can_undo"] && !after["can_redo"] && !after["modified"]
        end
        unchanged = edit("layout.initial", opened["revision"])
        @test unchanged["revision"] == opened["revision"]
        @test !unchanged["can_undo"] && !unchanged["can_redo"]
        @test unchanged["drawing_scene"] == opened["drawing_scene"]
        arranged = edit("layout.full", opened["revision"])
        @test arranged["drawing_scene"] != opened["drawing_scene"]
        @test arranged["can_undo"] && !arranged["can_redo"]
        @test_throws ServiceError edit("layout.full", opened["revision"])
        @test_throws ServiceError edit("layout.local", arranged["revision"])
        undone = edit("edit.undo", arranged["revision"])
        @test undone["drawing_scene"] == opened["drawing_scene"]
        @test !undone["modified"] && undone["can_redo"]
        redone = edit("edit.redo", undone["revision"])
        @test redone["drawing_scene"] == arranged["drawing_scene"]
        repeated = edit("layout.incremental", redone["revision"]; ids = [symbol.asset.identity.id.value])
        @test repeated["revision"] == redone["revision"]
        dispatch_request!(service, "save", "project.save", Dict(
            "project_id" => opened["project_id"], "base_revision" => repeated["revision"]))
        @test read(root) == root_bytes
        @test read.(models) == model_bytes
        reopened = dispatch_request!(ServiceState(configuration), "reopen", "project.open",
            Dict("path" => root, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == arranged["drawing_scene"]
        @test !reopened["modified"]
        @test project_physics_hash(open_project(root).value.project) == project_physics_hash(initial)

        incomplete = joinpath(directory, "incomplete_view")
        @test save_project_directory(incomplete, project).value !== nothing
        incomplete_root = joinpath(incomplete, "project.aimora.yaml")
        opened_incomplete = dispatch_request!(service, "open-incomplete", "project.open",
            Dict("path" => incomplete_root, "mode" => "drafting")).result
        error = try
            dispatch_request!(service, "layout-incomplete", "semantic.commit", Dict(
                "project_id" => opened_incomplete["project_id"],
                "base_revision" => opened_incomplete["revision"],
                "transaction_id" => "layout-incomplete", "operation" => "layout.full",
                "semantic_ids" => String[], "points" => [], "attributes" => Dict{String,Any}(),
            ))
            nothing
        catch exception
            exception
        end
        @test error isa ServiceError && error.code == "SEMANTIC_EDIT_UNAVAILABLE"
        @test open_project(incomplete_root).value.project.graphs == project.graphs
    end
end

end
