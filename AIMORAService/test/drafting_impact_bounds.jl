module DraftingImpactBoundsTests
using AIMORAService, AIMORAProject, Test

@testset "Oversized drafting impacts reject before revision and history mutation" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "impact.sock"),
            session_token = repeat("a", 64), allowed_roots = [root],
            limits = AIMORAService.ServiceLimits(max_semantic_ids = 2))
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "impact.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Impact bounds")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "impact-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "impact-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics = project_physics_hash(open_project(path).value.project)
        line = edit("draw.line", String[], [[0.0, 0.0], [3.0, 4.0]])
        owner = only(line["changed_owner_ids"])
        # One selected member produces three changed owners: member, definition, instance.
        # The input and display fit their budgets; only the impact response is oversized.
        @test_throws AIMORAService.ServiceError edit("block.create", [owner], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Too many impacts"))
        moved = edit("modify.move", [owner], [[0.0, 0.0], [10.0, 20.0]])
        @test isempty(moved["drawing_blocks"])
        @test only(moved["drawing_scene"]["items"])["points"] == [[10.0, 20.0], [13.0, 24.0]]
        @test edit("edit.undo")["drawing_scene"] == line["drawing_scene"]
        empty_drawing = edit("edit.undo")
        @test isempty(empty_drawing["drawing_scene"]["items"])
        @test !empty_drawing["can_undo"]
        @test edit("edit.redo")["drawing_scene"] == line["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        saved = open_project(path).value.project
        @test isempty(saved.drawings.blocks)
        @test project_physics_hash(saved) == physics
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == line["drawing_scene"]
    end
end
end
