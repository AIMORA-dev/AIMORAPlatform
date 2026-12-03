# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingEllipseAxisServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Service ellipse axis edits retain exact history and persistence" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "ellipse.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "ellipse.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Ellipse axis editing")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points = Vector{Float64}[];
            ids = String[], attributes = Dict{String,Any}())
            serial[] += 1
            transaction = "ellipse-axis-$(serial[])"
            result = AIMORAService.dispatch_request!(state, transaction, "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => transaction,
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
        edit("draw.ellipse", [[6.0, 18.0], [14.0, 22.0]])
        original_project = save_project()
        ellipse = only(original_project.drawings.entities)
        owner = ellipse.identity.id.value
        for (index, destination, endpoint) in (
            (1, [16.125, 24.25], [16.125, 24.25]),
            (2, [7.5, 25.125], [7.5, 25.125]),
            (-1, [3.875, 15.75], [16.125, 24.25]),
            (-2, [12.5, 14.875], [7.5, 25.125]))
            accepted = edit("modify.move", [[10.0, 20.0], destination]; ids = [owner],
                attributes = Dict("ellipse_axis_index" => string(index)))
            persisted = save_project()
            expected = [DrawingCoordinate(parse_exact_decimal("10"), parse_exact_decimal("20")),
                DrawingCoordinate(parse_exact_decimal("14"), parse_exact_decimal("20")),
                DrawingCoordinate(parse_exact_decimal("10"), parse_exact_decimal("22"))]
            expected[abs(index) + 1] = DrawingCoordinate(parse_exact_decimal(string(endpoint[1])),
                parse_exact_decimal(string(endpoint[2])))
            result = drawing_record(persisted.drawings, ellipse.identity.id)
            @test collect(result.points) == expected
            @test result.identity == ellipse.identity && result.style == ellipse.style
            @test project_physics_hash(persisted) == project_physics_hash(original_project)
            fresh = AIMORAService.ServiceState(configuration)
            reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
                Dict("path" => path, "mode" => "drafting")).result
            @test reopened["drawing_scene"] == accepted["drawing_scene"]
            edit("edit.undo")
            @test save_project().drawings == original_project.drawings
            @test edit("edit.redo")["drawing_scene"] == accepted["drawing_scene"]
            edit("edit.undo")
        end
        for attributes in (Dict("ellipse_axis_index" => "0"), Dict("ellipse_axis_index" => "3"),
            Dict("ellipse_axis_index" => "bad"), Dict("ellipse_axis_index" => 1),
            Dict("ellipse_axis_index" => "1", "endpoint_index" => "1"))
            @test_throws ServiceError edit("modify.move", [[10.0, 20.0], [16.0, 24.0]];
                ids = [owner], attributes)
            @test save_project().drawings == original_project.drawings
        end
        @test_throws ServiceError edit("modify.move", [[10.0, 20.0], [10.0, 20.0]];
            ids = [owner], attributes = Dict("ellipse_axis_index" => "1"))
        @test save_project().drawings == original_project.drawings
        edit("modify.move", [[10.0, 20.0], [16.0, 24.0]];
            ids = [owner], attributes = Dict("ellipse_axis_index" => "1"))
        @test save_project().drawings != original_project.drawings
    end
end
end
