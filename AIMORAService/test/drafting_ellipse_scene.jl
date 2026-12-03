# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingEllipseSceneTests
using AIMORAService, AIMORAProject, Test

@testset "canonical ellipse carries checked analytic display bounds" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "ellipse.sock"),
            session_token = repeat("b", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "ellipse.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Analytic ellipse")).result
        physics = project_physics_hash(open_project(path).value.project)
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points = Vector{Float64}[])
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "ellipse-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "ellipse-$(serial[])",
                    "operation" => operation, "semantic_ids" => String[], "points" => points,
                    "attributes" => Dict{String,Any}())).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        drawn = edit("draw.ellipse", [[60.0, 80.0], [140.0, 120.0]])
        item = only(drawn["drawing_scene"]["items"])
        @test item["kind"] == "polyline"
        @test item["ellipse_bounds"] == [[60.0, 80.0], [140.0, 120.0]]
        @test length(item["points"]) > 2
        @test isempty(edit("edit.undo")["drawing_scene"]["items"])
        @test edit("edit.redo")["drawing_scene"] == drawn["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == drawn["drawing_scene"]
    end
end
end
