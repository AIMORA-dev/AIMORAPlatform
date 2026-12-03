# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLineTrimServiceTests
using AIMORAService, AIMORAProject, Test

@testset "canonical line trim survives history and save reopen" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "trim.sock"),
            session_token = repeat("e", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "trim.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Trim drawing")).result
        @test "modify.trim" in opened["edit_operations"]
        @test length(opened["edit_operations"]) == length(unique(opened["edit_operations"]))
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[])
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "trim-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "trim-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids, "points" => points,
                    "attributes" => Dict{String,Any}())).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics_hash = project_physics_hash(open_project(path).value.project)
        first_line = edit("draw.line", String[], [[0.0, 0.0], [10.0, 10.0]])
        boundary_line = edit("draw.line", String[], [[5.0, 0.0], [5.0, 10.0]])
        target_id = only(first_line["changed_owner_ids"])
        boundary_id = only(boundary_line["changed_owner_ids"])
        original_scene = boundary_line["drawing_scene"]
        trimmed = edit("modify.trim", [boundary_id, target_id], [[5.0, 5.0], [1.0, 1.0]])
        @test trimmed["changed_owner_ids"] == [target_id]
        items = trimmed["drawing_scene"]["items"]
        @test only(filter(item -> item["owner_id"] == target_id, items))["points"] ==
            [[0.0, 0.0], [5.0, 5.0]]
        @test only(filter(item -> item["owner_id"] == boundary_id, items))["points"] ==
            [[5.0, 0.0], [5.0, 10.0]]
        @test edit("edit.undo")["drawing_scene"] == original_scene
        @test edit("edit.redo")["drawing_scene"] == trimmed["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == trimmed["drawing_scene"]
    end
end

@testset "line extension and through-point offset remain view only" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "extend.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "extend.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Line modification")).result
        @test "modify.extend" in opened["edit_operations"]
        @test "modify.offset_through" in opened["edit_operations"]
        @test length(opened["edit_operations"]) == length(unique(opened["edit_operations"]))
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[])
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "line-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "line-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids, "points" => points,
                    "attributes" => Dict{String,Any}())).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics_hash = project_physics_hash(open_project(path).value.project)
        target_id = only(edit("draw.line", String[], [[0.0, 0.0], [10.0, 10.0]])["changed_owner_ids"])
        boundary_id = only(edit("draw.line", String[], [[15.0, 0.0], [15.0, 20.0]])["changed_owner_ids"])
        original_scene = edit("modify.offset_through", [target_id], [[20.0, 0.0]])["drawing_scene"]
        offset_id = only(filter(id -> id != target_id && id != boundary_id,
            [item["owner_id"] for item in original_scene["items"]]))
        @test only(filter(item -> item["owner_id"] == offset_id,
            original_scene["items"]))["points"] == [[20.0, 0.0], [30.0, 10.0]]
        extended = edit("modify.extend", [boundary_id, target_id], [[15.0, 15.0], [1.0, 1.0]])
        @test extended["changed_owner_ids"] == [target_id]
        @test only(filter(item -> item["owner_id"] == target_id,
            extended["drawing_scene"]["items"]))["points"] == [[0.0, 0.0], [15.0, 15.0]]
        @test edit("edit.undo")["drawing_scene"] == original_scene
        @test edit("edit.redo")["drawing_scene"] == extended["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == extended["drawing_scene"]
    end
end
end
