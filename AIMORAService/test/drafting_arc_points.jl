# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingArcPointServiceTests
using AIMORAService, AIMORAProject, Test

@testset "service arc defining-point edits retain exact history and persistence" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "arc.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "arc.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Arc point editing")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points = Vector{Float64}[];
            ids = String[], attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "arc-point-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "arc-point-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids, "points" => points,
                    "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        function save_project()
            AIMORAService.dispatch_request!(state, "save", "project.save",
                Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
            return open_project(path).value.project
        end
        original_scene = edit("draw.arc", [[-4.0, 0.0], [0.0, -4.0], [4.0, 0.0]])["drawing_scene"]
        original_item = only(original_scene["items"])
        @test original_item["arc_points"] == [[-4.0, 0.0], [0.0, -4.0], [4.0, 0.0]]
        @test original_item["arc_geometry"]["center"] == [0.0, 0.0]
        @test original_item["arc_geometry"]["radius"] == 4.0
        @test original_item["arc_geometry"]["start_degrees"] == -180.0
        @test original_item["arc_geometry"]["sweep_degrees"] == 180.0
        original_project = save_project()
        arc = only(original_project.drawings.entities)
        owner = arc.identity.id.value
        destinations = ([-5.125, -1.25], [0.0625, -6.5], [6.125, 1.25])
        for (index, destination) in enumerate(destinations)
            resized = edit("modify.move", [[0.0, 0.0], destination]; ids = [owner],
                attributes = Dict("arc_point_index" => string(index)))
            accepted_scene = resized["drawing_scene"]
            @test accepted_scene != original_scene
            accepted_project = save_project()
            result = drawing_record(accepted_project.drawings, arc.identity.id)
            expected = collect(arc.points)
            expected[index] = DrawingCoordinate(parse_exact_decimal(string(destination[1])),
                parse_exact_decimal(string(destination[2])))
            @test collect(result.points) == expected
            @test result.identity == arc.identity && result.kind == arc.kind
            @test result.layer == arc.layer && result.style == arc.style
            @test result.provenance == arc.provenance
            @test project_physics_hash(accepted_project) == project_physics_hash(original_project)
            fresh = AIMORAService.ServiceState(configuration)
            reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
                Dict("path" => path, "mode" => "drafting")).result
            @test reopened["drawing_scene"] == accepted_scene
            @test edit("edit.undo")["drawing_scene"] == original_scene
            @test edit("edit.redo")["drawing_scene"] == accepted_scene
            @test edit("edit.undo")["drawing_scene"] == original_scene
        end
        for attributes in (Dict("arc_point_index" => "0"), Dict("arc_point_index" => "4"),
            Dict("arc_point_index" => "bad"), Dict("arc_point_index" => "123456789"),
            Dict("arc_point_index" => 1), Dict("arc_point_index" => true),
            Dict("arc_point_index" => "1", "endpoint_index" => "1"))
            @test_throws ServiceError edit("modify.move", [[0.0, 0.0], [-5.0, -1.0]];
                ids = [owner], attributes)
            @test save_project().drawings == original_project.drawings
        end
        @test_throws ServiceError edit("modify.move", [[0.0, 0.0], [0.0, 0.0]];
            ids = [owner], attributes = Dict("arc_point_index" => "2"))
        @test save_project().drawings == original_project.drawings
        recovered = edit("modify.move", [[0.0, 0.0], [0.0, -6.0]];
            ids = [owner], attributes = Dict("arc_point_index" => "2"))
        @test recovered["drawing_scene"] != original_scene
        @test edit("edit.undo")["drawing_scene"] == original_scene
    end
end
end
