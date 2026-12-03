# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingPathVertexServiceTests
using AIMORAService
using AIMORAProject
using Test

@testset "canonical path grips preserve identity, history and saved geometry" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "path.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "path.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Path Editing")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        initial_physics = project_physics_hash(open_project(path).value.project)
        function edit(operation, ids, points; attributes = Dict{String,Any}(),
                base_revision = revision[])
            serial[] += 1
            request = Dict{String,Any}("project_id" => project_id,
                "base_revision" => base_revision,
                "transaction_id" => "path-edit-$(serial[])", "operation" => operation,
                "semantic_ids" => ids, "points" => points, "attributes" => attributes)
            response = AIMORAService.dispatch_request!(state, "path-$(serial[])",
                "semantic.commit", request).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        created = edit("draw.polyline", String[], [[0.0, 0.0], [10.0, 0.0], [10.0, 10.0]])
        owner = only(created["changed_owner_ids"])
        original_scene = created["drawing_scene"]
        for destination in ([0.0, 0.0], [10.0, 10.0])
            merged = edit("modify.move", [owner], [[10.0, 0.0], destination];
                attributes = Dict{String,Any}("path_vertex_index" => "2",
                    "merge_adjacent_vertices" => true))
            @test only(merged["drawing_scene"]["items"])["points"] == [[0.0, 0.0], [10.0, 10.0]]
            @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene
            @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == merged["drawing_scene"]
            @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene
        end
        for (attribute, index, expected) in (
            ("path_vertex_index", "1", [[2.125, 3.0625], [10.0, 0.0], [10.0, 10.0]]),
            ("path_vertex_index", "2", [[0.0, 0.0], [2.125, 3.0625], [10.0, 10.0]]),
            ("path_vertex_index", "3", [[0.0, 0.0], [10.0, 0.0], [2.125, 3.0625]]),
            ("path_segment_index", "1",
                [[0.0, 0.0], [2.125, 3.0625], [10.0, 0.0], [10.0, 10.0]]))
            modified = edit("modify.move", [owner], [[0.0, 0.0], [2.125, 3.0625]];
                attributes = Dict{String,Any}(attribute => index))
            item = only(modified["drawing_scene"]["items"])
            @test item["owner_id"] == owner
            @test item["points"] == expected
            saved = AIMORAService.dispatch_request!(state, "save", "project.save",
                Dict("project_id" => project_id, "base_revision" => revision[])).result
            @test saved["saved"] && !saved["modified"]
            @test project_physics_hash(open_project(path).value.project) == initial_physics
            fresh = AIMORAService.ServiceState(configuration)
            reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
                Dict("path" => path, "mode" => "drafting")).result
            @test reopened["drawing_scene"] == modified["drawing_scene"]
            undone = edit("edit.undo", String[], Vector{Float64}[])
            @test undone["drawing_scene"] == original_scene
            redone = edit("edit.redo", String[], Vector{Float64}[])
            @test redone["drawing_scene"] == modified["drawing_scene"]
            @test !redone["modified"]
            @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene
        end
        for attributes in (
            Dict{String,Any}("path_vertex_index" => "0"),
            Dict{String,Any}("path_vertex_index" => "4"),
            Dict{String,Any}("path_vertex_index" => "invalid"),
            Dict{String,Any}("path_segment_index" => "3"),
            Dict{String,Any}("path_vertex_index" => "1", "endpoint_index" => "1"),
            Dict{String,Any}("path_vertex_index" => "1", "path_segment_index" => "1"))
            unchanged = AIMORAService.dispatch_request!(state, "before-rejection",
                "project.describe", Dict("project_id" => project_id)).result
            @test_throws ServiceError edit("modify.move", [owner],
                [[0.0, 0.0], [2.125, 3.0625]]; attributes)
            described = AIMORAService.dispatch_request!(state, "after-rejection",
                "project.describe", Dict("project_id" => project_id)).result
            for field in ("revision", "drawing_scene", "modified", "can_undo", "can_redo")
                @test described[field] == unchanged[field]
            end
        end
        @test_throws ServiceError edit("modify.move", [owner], [[0.0, 0.0], [10.0, 0.0]];
            attributes = Dict{String,Any}("path_vertex_index" => "1"))
        @test_throws ServiceError edit("modify.move", [owner], [[0.0, 0.0], [2.0, 3.0]];
            attributes = Dict{String,Any}("path_vertex_index" => "1"),
            base_revision = opened["revision"])
        recovered = edit("modify.move", [owner], [[0.0, 0.0], [2.0, 3.0]];
            attributes = Dict{String,Any}("path_vertex_index" => "1"))
        @test only(recovered["drawing_scene"]["items"])["points"][1] == [2.0, 3.0]
        for index in ("0", "1", "3", "invalid")
            @test_throws ServiceError edit("modify.move", [owner], [[0.0, 0.0], [0.0, 0.0]];
                attributes = Dict{String,Any}("path_vertex_remove_index" => index))
        end
        removed = edit("modify.move", [owner], [[0.0, 0.0], [0.0, 0.0]];
            attributes = Dict{String,Any}("path_vertex_remove_index" => "2"))
        @test only(removed["drawing_scene"]["items"])["points"] == [[2.0, 3.0], [10.0, 10.0]]
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == recovered["drawing_scene"]
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == removed["drawing_scene"]
        line = edit("draw.line", String[], [[20.0, 0.0], [30.0, 0.0]])
        line_owner = only(line["changed_owner_ids"])
        inserted = edit("modify.move", [line_owner], [[25.0, 0.0], [25.0, 4.0]];
            attributes = Dict{String,Any}("path_segment_index" => "1"))
        inserted_item = only(item for item in inserted["drawing_scene"]["items"]
            if item["owner_id"] == line_owner)
        @test inserted_item["points"] == [[20.0, 0.0], [25.0, 4.0], [30.0, 0.0]]
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == line["drawing_scene"]
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == inserted["drawing_scene"]
        closed = edit("draw.polyline", String[],
            [[40.0, 0.0], [50.0, 0.0], [50.0, 10.0], [40.0, 0.0]])
        closed_owner = only(closed["changed_owner_ids"])
        @test_throws ServiceError edit("modify.move", [closed_owner], [[0.0, 0.0], [0.0, 0.0]];
            attributes = Dict{String,Any}("path_vertex_remove_index" => "2"))
        for index in ("1", "4")
            reshaped = edit("modify.move", [closed_owner], [[40.0, 0.0], [42.0, 3.0]];
                attributes = Dict{String,Any}("path_vertex_index" => index))
            item = only(item for item in reshaped["drawing_scene"]["items"]
                if item["owner_id"] == closed_owner)
            @test item["points"] == [[42.0, 3.0], [50.0, 0.0], [50.0, 10.0], [42.0, 3.0]]
            @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == closed["drawing_scene"]
        end
        saved = AIMORAService.dispatch_request!(state, "save-all-paths", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[])).result
        @test saved["saved"]
        @test project_physics_hash(open_project(path).value.project) == initial_physics
    end
end
end
