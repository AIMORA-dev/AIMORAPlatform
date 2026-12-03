module DraftingBlockPropertiesServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Block rename, rebase, explode and deletion persist with undo" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "block-properties.sock"),
            session_token = repeat("c", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "block-properties.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Block properties")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "block-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "block-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end

        physics_hash = project_physics_hash(open_project(path).value.project)
        line = edit("draw.line", String[], [[0.0, 0.0], [3.0, 4.0]])
        created = edit("block.create", [only(line["changed_owner_ids"])], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Frame"))
        @test only(created["drawing_blocks"])["member_count"] == 1
        @test only(created["drawing_blocks"])["member_ids"] == [only(line["changed_owner_ids"])]
        @test only(created["drawing_blocks"])["member_details"][1]["kind"] == "entity.line"
        member_layer = only(edit("layer.create";
            attributes = Dict("name" => "Block member"))["changed_owner_ids"])
        layered = edit("modify.layer", [only(line["changed_owner_ids"])];
            attributes = Dict("layer_id" => member_layer))
        @test only(only(layered["drawing_blocks"])["member_details"])["layer_id"] == member_layer
        @test only(only(edit("edit.undo")["drawing_blocks"])["member_details"])["layer_id"] != member_layer
        @test only(only(edit("edit.redo")["drawing_blocks"])["member_details"])["layer_id"] == member_layer
        instance = only(created["drawing_scene"]["items"])["owner_id"]
        renamed = edit("block.rename"; attributes = Dict("block_name" => "Frame", "new_name" => "Panel"))
        @test only(renamed["drawing_blocks"])["name"] == "Panel"
        rebased = edit("block.rebase", String[], [[10.0, 20.0]];
            attributes = Dict("block_name" => "Panel"))
        @test rebased["drawing_scene"] == renamed["drawing_scene"]
        exploded = edit("block.explode", [instance])
        @test only(exploded["drawing_scene"]["items"])["points"] == [[0.0, 0.0], [3.0, 4.0]]
        deleted = edit("block.delete"; attributes = Dict("block_name" => "Panel"))
        @test isempty(deleted["drawing_blocks"])
        @test deleted["drawing_scene"] == exploded["drawing_scene"]
        @test edit("edit.undo")["drawing_blocks"] == exploded["drawing_blocks"]
        @test edit("edit.redo")["drawing_blocks"] == deleted["drawing_blocks"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_blocks"] == deleted["drawing_blocks"]
        @test reopened["drawing_scene"] == deleted["drawing_scene"]
    end
end
end
