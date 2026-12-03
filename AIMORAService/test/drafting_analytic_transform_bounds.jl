# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingAnalyticTransformServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Analytic transform rejection and affine rotation persist exactly" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "analytic.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "analytic.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Analytic transform bounds")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points; ids = String[], attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "analytic-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "analytic-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        line = edit("draw.line", [[10.0, 0.0], [20.0, 0.0]])
        circle = edit("draw.circle", [[0.0, 0.0], [4.0, 0.0]])
        ellipse = edit("draw.ellipse", [[-4.0, -2.0], [4.0, 2.0]])
        line_id = only(line["changed_owner_ids"])
        circle_id = only(circle["changed_owner_ids"])
        ellipse_id = only(ellipse["changed_owner_ids"])
        scene = ellipse["drawing_scene"]
        for (operation, owner, attributes) in (
            ("modify.scale", circle_id, Dict("factor_x" => "2", "factor_y" => "1")),
            ("modify.rotate", ellipse_id, Dict("angle_degrees" => "invalid")),
        )
            before = revision[]
            @test_throws ServiceError edit(operation, [[0.0, 0.0]];
                ids = [line_id, owner], attributes)
            described = AIMORAService.dispatch_request!(state, "describe-$(serial[])",
                "project.describe", Dict("project_id" => opened["project_id"])).result
            @test described["revision"] == before
            @test described["drawing_scene"] == scene
        end
        corrected = edit("modify.rotate", [[0.0, 0.0]]; ids = [ellipse_id],
            attributes = Dict("angle_degrees" => "45"))
        item = only(filter(item -> item["owner_id"] == ellipse_id,
            corrected["drawing_scene"]["items"]))
        @test length(item["ellipse_bounds"]) == 3
        @test item["ellipse_bounds"][2] ≈ [4 / sqrt(2), 4 / sqrt(2)]
        @test item["ellipse_bounds"][3] ≈ [-2 / sqrt(2), 2 / sqrt(2)]
        @test edit("edit.undo", Vector{Float64}[])["drawing_scene"] == scene
        @test edit("edit.redo", Vector{Float64}[])["drawing_scene"] == corrected["drawing_scene"]
        saved = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[])).result
        @test saved["saved"]
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == corrected["drawing_scene"]
    end
end
end
