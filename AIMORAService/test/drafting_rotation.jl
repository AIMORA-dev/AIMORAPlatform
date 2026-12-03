module DraftingRotationServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Arbitrary rotation updates ordinary and block geometry" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "rotation.sock"),
            session_token = repeat("d", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "rotation.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Rotated drawing")).result
        @test "modify.rotate" in opened["edit_operations"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "rotate-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "rotate-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end

        physics_hash = project_physics_hash(open_project(path).value.project)
        line = edit("draw.line", String[], [[1.0, 0.0], [2.0, 0.0]])
        ordinary_id = only(line["changed_owner_ids"])
        blocked = edit("block.create", [ordinary_id], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Rotatable"))
        block_id = only(blocked["drawing_scene"]["items"])["owner_id"]
        extra = edit("draw.line", String[], [[10.0, 0.0], [11.0, 0.0]])
        extra_id = only(extra["changed_owner_ids"])
        label = edit("draw.text", String[], [[4.0, 3.0]];
            attributes = Dict("text" => "Upright label"))
        label_id = only(label["changed_owner_ids"])
        rotated = edit("modify.rotate", [block_id, extra_id, label_id], [[0.0, 0.0]];
            attributes = Dict("angle_degrees" => "45"))
        items = rotated["drawing_scene"]["items"]
        @test length(items) == 3
        block_points = only(filter(item -> item["owner_id"] == block_id, items))["points"]
        ordinary_points = only(filter(item -> item["owner_id"] == extra_id, items))["points"]
        rotated_label = only(filter(item -> item["owner_id"] == label_id, items))
        @test rotated_label["text"] == "Upright label"
        @test rotated_label["points"][1][1] ≈ inv(sqrt(2)) atol = 1e-12
        @test rotated_label["points"][1][2] ≈ 7 / sqrt(2) atol = 1e-12
        @test isapprox(block_points[2][1] - block_points[1][1],
            ordinary_points[2][1] - ordinary_points[1][1]; atol = 1e-12)
        @test isapprox(block_points[2][2] - block_points[1][2],
            ordinary_points[2][2] - ordinary_points[1][2]; atol = 1e-12)
        @test ordinary_points[2][1] > ordinary_points[1][1]
        @test ordinary_points[2][2] > ordinary_points[1][2]
        @test edit("edit.undo")["drawing_scene"] == label["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == rotated["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == rotated["drawing_scene"]
    end
end
end
