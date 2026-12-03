# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module ConductorRouteGripServiceTests
using AIMORAService, AIMORAProject, Test

@testset "generated connection bends preserve topology, history and persistence" begin
    mktempdir() do root
        workspace = normpath(joinpath(@__DIR__, "..", "..", ".."))
        model = joinpath(workspace, "AIMORAResources", "docs", "examples", "registered_bus_schematic.jl")
        output = joinpath(root, "network")
        run(`$(Base.julia_cmd()) --startup-file=no $(joinpath(workspace, "bin", "aimora.jl")) schematic $model $output`)
        path = joinpath(output, "project.aimora.yaml")
        original = open_project(path).value.project
        route = only(original.drawings.routes)
        @test !isnothing(route.semantic_connection)
        physics = project_physics_hash(original)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "route.sock"),
            session_token = repeat("c", 64), allowed_roots = [root]))
        opened = AIMORAService.dispatch_request!(state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation; attributes = Dict{String,Any}(), points = Vector{Float64}[])
            serial[] += 1
            request = Dict{String,Any}("project_id" => opened["project_id"],
                "base_revision" => revision[], "transaction_id" => "route-shape-$(serial[])",
                "operation" => operation,
                "semantic_ids" => operation == "modify.move" ? [route.identity.id.value] : String[],
                "points" => points, "attributes" => attributes)
            response = AIMORAService.dispatch_request!(state, "route-$(serial[])",
                "semantic.commit", request).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        describe() = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => opened["project_id"])).result
        before = describe()
        for (attribute, index, destination) in (
            ("path_segment_index", "1", [100.125, 80.0625]),
            ("path_vertex_index", "2", [120.125, 90.0625]),
            ("path_vertex_remove_index", "2", [0.0, 0.0]),
        )
            previous = before["drawing_scene"]
            changed = edit("modify.move"; attributes = Dict{String,Any}(attribute => index),
                points = [[0.0, 0.0], destination])
            @test changed["drawing_scene"] != previous
            @test edit("edit.undo")["drawing_scene"] == previous
            @test edit("edit.redo")["drawing_scene"] == changed["drawing_scene"]
            before = describe()
        end
        original_scene = before["drawing_scene"]
        inserted = edit("modify.move";
            attributes = Dict{String,Any}("path_segment_index" => "1"),
            points = [[0.0, 0.0], [100.125, 80.0625]])
        route_item = only(item for item in original_scene["items"]
            if item["owner_id"] == route.identity.id.value)
        destination = first(route_item["points"])
        merged = edit("modify.move";
            attributes = Dict{String,Any}("path_vertex_index" => "2", "merge_adjacent_vertices" => true),
            points = [[100.125, 80.0625], destination])
        @test merged["drawing_scene"] == original_scene
        @test edit("edit.undo")["drawing_scene"] == inserted["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == original_scene
        before = describe()
        @test_throws "Connection endpoints are attached to terminals; edit intermediate route bends instead." edit(
            "modify.move";
            attributes = Dict{String,Any}("path_vertex_index" => "1"),
            points = [[0.0, 0.0], [12.0, 12.0]])
        rejected = describe()
        @test rejected["revision"] == before["revision"]
        @test rejected["drawing_scene"] == before["drawing_scene"]
        saved = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[])).result
        @test saved["saved"]
        reopened = open_project(path).value.project
        @test project_physics_hash(reopened) == physics
        @test reopened.graphs == original.graphs
        @test reopened.asset_library == original.asset_library
        @test only(reopened.drawings.routes) == route
        verifier = raw"""
            using AIMORAProject, Test
            project = open_project(ARGS[1]).value.project
            @test project_physics_hash(project).sha256 == ARGS[2]
            @test project_view_hash(project).sha256 == ARGS[3]
            @test length(project.drawings.routes) == 1
            println("GENERATED_ROUTE_FRESH_REOPEN_PASS")
            """
        run(`$(Base.julia_cmd()) --startup-file=no --project=$(pkgdir(AIMORAProject))
            -e $verifier $path $(physics.sha256) $(project_view_hash(reopened).sha256)`)
    end
end
end
