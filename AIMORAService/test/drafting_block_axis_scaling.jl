module DraftingBlockAxisScalingServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Axis scaling commits, replays and persists exactly" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "axis-scale.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "axis-scale.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Axis-scaled block")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "axis-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "axis-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end

        physics_hash = project_physics_hash(open_project(path).value.project)
        line = edit("draw.line", String[], [[0.0, 0.0], [3.0, 4.0]])
        created = edit("block.create", [only(line["changed_owner_ids"])], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Frame"))
        instance = only(created["drawing_scene"]["items"])["owner_id"]
        ordinary = edit("draw.line", String[], [[10.0, 10.0], [11.0, 10.0]])
        ordinary_id = only(ordinary["changed_owner_ids"])
        scaled = edit("modify.scale", [instance, ordinary_id], [[0.0, 0.0]];
            attributes = Dict("factor_x" => "2", "factor_y" => "0.5"))
        items = scaled["drawing_scene"]["items"]
        @test length(items) == 2
        @test only(filter(item -> item["owner_id"] == instance, items))["points"] == [[0.0, 0.0], [6.0, 2.0]]
        @test only(filter(item -> item["owner_id"] == ordinary_id, items))["points"] == [[20.0, 5.0], [22.0, 5.0]]
        @test edit("edit.undo")["drawing_scene"] == ordinary["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == scaled["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == scaled["drawing_scene"]
    end
end
end
