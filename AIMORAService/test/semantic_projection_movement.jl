# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module SemanticProjectionMovementTests
using AIMORAProject, Test
using AIMORAService: ServiceState, ServiceConfiguration, dispatch_request!
using AIMORAService: ServiceError
include("semantic_symbol_fixture.jl")

@testset "Semantic symbol body movement is view-only and recoverable" begin
    fixture = semantic_symbol_fixture()
    mktempdir() do root
        path = joinpath(root, "symbol.aimora.yaml")
        @test save_project(path, fixture.project).value !== nothing
        state = ServiceState(ServiceConfiguration(endpoint = joinpath(root, "symbol.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        opened = dispatch_request!(state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, owners = String[], points = Vector{Float64}[])
            serial[] += 1
            result = dispatch_request!(state, string(serial[]), "semantic.commit", Dict(
                "project_id" => opened["project_id"], "base_revision" => revision[],
                "transaction_id" => "projection-edit-$(serial[])", "operation" => operation,
                "semantic_ids" => owners, "points" => points, "attributes" => Dict{String,Any}(),
            )).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            result
        end
        before = opened["drawing_scene"]
        original = only(before["symbol_instances"])
        moved = edit("modify.move", [fixture.asset.identity.id.value], [[0.0, 0.0], [10.0, -5.0]])
        symbol = only(moved["drawing_scene"]["symbol_instances"])
        @test symbol["owner_id"] == original["owner_id"]
        @test symbol["projection_id"] == original["projection_id"]
        @test symbol["transform"][1:4] == original["transform"][1:4]
        @test symbol["transform"][5:6] == original["transform"][5:6] + [10.0, -5.0]
        @test edit("edit.undo")["drawing_scene"] == before
        @test edit("edit.redo")["drawing_scene"] == moved["drawing_scene"]
        dispatch_request!(state, "save", "project.save", Dict(
            "project_id" => opened["project_id"], "base_revision" => revision[],
        ))
        reopened = open_project(path)
        @test reopened.value !== nothing
        @test project_physics_hash(reopened.value.project) == project_physics_hash(fixture.project)
        @test reopened.value.project.asset_library == fixture.project.asset_library
        @test reopened.value.project.graphs == fixture.project.graphs
        projection = only(reopened.value.project.drawings.projections)
        @test projection.identity == fixture.projection.identity
        @test projection.position == DrawingCoordinate(parse_exact_decimal("35"), parse_exact_decimal("35"))
    end
end

@testset "Projection movement preserves a nonempty split-directory electrical graph" begin
    fixture = semantic_symbol_fixture()
    graph_revision = Base.include(Module(gensym(:ConnectedProjectionExample)),
        joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    graph = graph_revision.project.graphs
    base = fixture.project
    graphs = SemanticGraphs(nodes = collect(graph.nodes), ports = collect(graph.ports),
        physical_connections = collect(graph.physical_connections),
        view_projections = collect(base.graphs.view_projections))
    connection = only(graphs.physical_connections)
    original_projection = fixture.projection
    projection = DrawingProjection(original_projection.identity, original_projection.view,
        original_projection.semantic_projection, original_projection.layer, original_projection.position,
        original_projection.rotation_degrees, original_projection.scale, original_projection.provenance;
        terminal_bindings = [DrawingTerminalBinding(connection.port, "transformer.two_winding", "primary")])
    coordinate(x, y) = DrawingCoordinate(ExactDecimal(x, 0), ExactDecimal(y, 0))
    route = DrawingRoute(ObjectIdentity(ProjectId("route.transformer.primary")), projection.view,
        projection.layer, [coordinate(25, 25), coordinate(25, 90), coordinate(80, 90), coordinate(80, 110)],
        projection.provenance; semantic_connection = connection.identity.id)
    workspace = DrawingWorkspace(documents = collect(base.drawings.documents),
        views = collect(base.drawings.views), layers = collect(base.drawings.layers),
        projections = [projection], routes = [route])
    project = CanonicalProject(base.metadata, base.registry, base.units, collect(base.records),
        graphs, base.asset_library, base.hierarchy, base.control_system, base.event_scenarios,
        base.orchestration, workspace)
    validate_project(project)
    @test length(project.graphs.physical_connections) == 1
    mktempdir() do root
        directory = joinpath(root, "ConnectedSymbols")
        @test save_project_directory(directory, project).value !== nothing
        path = joinpath(directory, "project.aimora.yaml")
        state = ServiceState(ServiceConfiguration(endpoint = joinpath(root, "connected.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        opened = dispatch_request!(state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        move_request = Dict{String,Any}(
            "project_id" => opened["project_id"], "base_revision" => opened["revision"],
            "transaction_id" => "collapse-connected-route", "operation" => "modify.move",
            "semantic_ids" => [fixture.asset.identity.id.value],
            "points" => [[0, 0], [0, 65]], "attributes" => Dict{String,Any}())
        files = [joinpath(directory, "views", "drawings.yaml"), joinpath(directory, "model", "ports.yaml"),
            joinpath(directory, "model", "connections.yaml"), joinpath(directory, "model", "assets.yaml")]
        original_bytes = read.(files)
        rejection = try
            dispatch_request!(state, "collapse", "semantic.commit", move_request)
            nothing
        catch error
            error
        end
        @test rejection isa ServiceError
        @test rejection isa ServiceError && rejection.code == "SEMANTIC_EDIT_REJECTED"
        @test rejection isa ServiceError &&
              only(rejection.details["issues"])["code"] == "degenerate_conductor_route"
        @test dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => opened["project_id"])).result == opened
        @test read.(files) == original_bytes
        move_request["transaction_id"] = "connected-symbol-move"
        move_request["points"] = [[0.0, 0.0], [10.0, -5.0]]
        moved = dispatch_request!(state, "move", "semantic.commit", move_request).result
        @test moved["status"] == "accepted"
        function replay(operation, previous)
            dispatch_request!(state, operation, "semantic.commit", Dict{String,Any}(
                "project_id" => opened["project_id"], "base_revision" => previous["revision"],
                "transaction_id" => operation, "operation" => operation, "semantic_ids" => String[],
                "points" => [], "attributes" => Dict{String,Any}())).result
        end
        undone = replay("edit.undo", moved)
        @test undone["drawing_scene"] == opened["drawing_scene"]
        redone = replay("edit.redo", undone)
        @test redone["drawing_scene"] == moved["drawing_scene"]
        dispatch_request!(state, "save", "project.save", Dict(
            "project_id" => opened["project_id"], "base_revision" => redone["revision"],
        ))
        @test read.(files[2:end]) == original_bytes[2:end]
        reopened = open_project(path)
        @test reopened.value !== nothing
        isnothing(reopened.value) && error("Saved split project failed canonical reopen: $(reopened.diagnostics)")
        saved_project = reopened.value.project
        fresh_script = """
            using AIMORAProject
            loaded = open_project(ARGS[1])
            @assert !isnothing(loaded.value) loaded.diagnostics
            project = loaded.value.project
            @assert project_physics_hash(project).sha256 == ARGS[2]
            @assert project_resolved_hash(project).sha256 == ARGS[3]
            @assert length(project.graphs.physical_connections) == 1
            println("SPLIT_PROJECT_FRESH_PROCESS_REOPEN_VERIFIED")
            """
        fresh_process = run(`$(Base.julia_cmd()) --startup-file=no --threads=1 --project=$(pkgdir(AIMORAProject)) -e $fresh_script $path $(project_physics_hash(project).sha256) $(project_resolved_hash(saved_project).sha256)`)
        @test success(fresh_process)
        @test project_physics_hash(saved_project) == project_physics_hash(project)
        @test saved_project.graphs.ports == project.graphs.ports
        @test saved_project.graphs.physical_connections == project.graphs.physical_connections
        @test saved_project.asset_library == project.asset_library
        @test only(saved_project.drawings.projections).position == coordinate(35, 35)
        @test only(saved_project.drawings.projections).terminal_bindings == projection.terminal_bindings
        saved_route = only(saved_project.drawings.routes)
        @test saved_route.identity == route.identity
        @test saved_route.semantic_connection == route.semantic_connection
        # Approaching through (35, 90) would retrace the authored horizontal segment.
        authored_tail = collect(route.points)[2:end]
        @test saved_route.automatic_elbow
        @test collect(saved_route.points) == [coordinate(35, 20), coordinate(25, 20), authored_tail...]
        fresh_state = ServiceState(ServiceConfiguration(endpoint = joinpath(root, "fresh.sock"),
            session_token = repeat("b", 64), allowed_roots = [root]))
        fresh = dispatch_request!(fresh_state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test fresh["drawing_scene"] == moved["drawing_scene"]
        root_before_external_edit = read(path)
        external = dispatch_request!(fresh_state, "external-move", "semantic.commit", Dict(
            "project_id" => fresh["project_id"], "base_revision" => fresh["revision"],
            "transaction_id" => "external-symbol-move", "operation" => "modify.move",
            "semantic_ids" => [fixture.asset.identity.id.value],
            "points" => [[0.0, 0.0], [5.0, 0.0]], "attributes" => Dict{String,Any}())).result
        @test external["status"] == "accepted"
        dispatch_request!(fresh_state, "external-save", "project.save", Dict(
            "project_id" => fresh["project_id"], "base_revision" => external["revision"]))
        @test read(path) == root_before_external_edit
        external_revision = open_project(path)
        @test external_revision.value !== nothing
        isnothing(external_revision.value) && error("External saved project failed reopen")
        external_route = only(external_revision.value.project.drawings.routes)
        @test external_route.identity == route.identity
        @test external_route.semantic_connection == route.semantic_connection
        @test external_route.automatic_elbow
        @test collect(external_route.points) == [coordinate(40, 20), coordinate(25, 20), authored_tail...]
        external_hash = project_resolved_hash(external_revision.value.project)
        drawing_section = joinpath(directory, "views", "drawings.yaml")
        section_before_rejected_publication = read(drawing_section)
        section_directory_entries = sort(readdir(dirname(drawing_section)))
        @test_throws AIMORAProject.SemanticValidationError AIMORAProject._write_project_bytes(
            drawing_section, Vector{UInt8}(codeunits("invalid replacement must not be published"));
            overwrite = true, expected_source = ContentDigest(repeat("0", 64)))
        @test read(drawing_section) == section_before_rejected_publication
        @test read(path) == root_before_external_edit
        @test sort(readdir(dirname(drawing_section))) == section_directory_entries
        @test project_resolved_hash(open_project(path).value.project) == external_hash
        cache_directory = joinpath(directory, ".aimora-cache")
        mkpath(cache_directory)
        write(joinpath(cache_directory, "display.bin"), "disposable display fixture")
        @test project_resolved_hash(open_project(path).value.project) == external_hash
        # This directory is created exclusively inside this test's temporary project.
        @assert dirname(abspath(cache_directory)) == abspath(directory)
        rm(cache_directory; recursive = true)
        @test !ispath(cache_directory)
        @test project_resolved_hash(open_project(path).value.project) == external_hash
        @test_throws ServiceError dispatch_request!(state, "stale-include-save", "project.save", Dict(
            "project_id" => opened["project_id"], "base_revision" => redone["revision"]))
        @test project_resolved_hash(open_project(path).value.project) == external_hash
        relocated_directory = joinpath(root, "RelocatedSymbols")
        cp(directory, relocated_directory)
        relocated_path = joinpath(relocated_directory, "project.aimora.yaml")
        relocated = open_project(relocated_path)
        @test relocated.value !== nothing
        isnothing(relocated.value) && error("Relocated split project failed reopen")
        @test project_resolved_hash(relocated.value.project) == external_hash
        @test project_physics_hash(relocated.value.project) == project_physics_hash(project)
        relocated_process = run(`$(Base.julia_cmd()) --startup-file=no --threads=1 --project=$(pkgdir(AIMORAProject)) -e $fresh_script $relocated_path $(project_physics_hash(project).sha256) $(external_hash.sha256)`)
        @test success(relocated_process)
    end
end
end
