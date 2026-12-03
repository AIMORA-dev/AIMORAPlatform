module DraftingBlockServiceTests
using AIMORAService, AIMORAProject, Test
include("drafting_impact_bounds.jl")
@testset "Reusable blocks display and replay through service" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "blocks.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "blocks.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create", Dict("path" => path, "name" => "Blocks")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[]; attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "blocks-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "blocks-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics = project_physics_hash(open_project(path).value.project)
        line = edit("draw.line", String[], [[0.0, 0.0], [3.0, 4.0]])
        owner = only(line["changed_owner_ids"])
        created = edit("block.create", [owner], [[0.0, 0.0]]; attributes = Dict("block_name" => "Frame"))
        @test only(created["drawing_blocks"])["name"] == "Frame"
        first_instance = only(created["drawing_scene"]["items"])["owner_id"]
        @test first_instance != owner
        @test only(created["drawing_scene"]["items"])["points"] == [[0.0, 0.0], [3.0, 4.0]]
        rotated = edit("modify.rotate_quarter", [first_instance], [[0.0,0.0]])
        @test only(rotated["drawing_scene"]["items"])["points"] == [[0.0,0.0], [-4.0,3.0]]
        @test edit("edit.undo")["drawing_scene"] == created["drawing_scene"]
        scaled = edit("modify.scale", [first_instance], [[0.0,0.0]]; attributes = Dict("factor" => "2"))
        @test only(scaled["drawing_scene"]["items"])["points"] == [[0.0,0.0], [6.0,8.0]]
        @test edit("edit.undo")["drawing_scene"] == created["drawing_scene"]
        inserted = edit("block.insert", String[], [[10.0, -5.0]]; attributes = Dict("block_name" => "Frame"))
        @test length(inserted["drawing_scene"]["items"]) == 2
        second_instance = only(inserted["changed_owner_ids"])
        @test only(filter(item -> item["owner_id"] == second_instance, inserted["drawing_scene"]["items"]))["points"] == [[10.0, -5.0], [13.0, -1.0]]
        exploded = edit("block.explode", [second_instance])
        @test length(exploded["drawing_scene"]["items"]) == 2
        @test all(item -> item["owner_id"] != second_instance, exploded["drawing_scene"]["items"])
        @test edit("edit.undo")["drawing_scene"] == inserted["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == exploded["drawing_scene"]
        geometry_owner = only(filter(item -> item["owner_id"] != first_instance,
            exploded["drawing_scene"]["items"]))["owner_id"]
        mixed_selection = [first_instance, geometry_owner]
        pivot = [2.0, -3.0]
        transforms = [
            ("modify.rotate_quarter", Dict{String,Any}(), point ->
                [pivot[1] - (point[2] - pivot[2]), pivot[2] + (point[1] - pivot[1])]),
            ("modify.scale", Dict{String,Any}("factor" => "2"), point ->
                [pivot[1] + 2 * (point[1] - pivot[1]), pivot[2] + 2 * (point[2] - pivot[2])]),
            ("modify.mirror_horizontal", Dict{String,Any}(), point ->
                [point[1], 2 * pivot[2] - point[2]]),
            ("modify.mirror_vertical", Dict{String,Any}(), point ->
                [2 * pivot[1] - point[1], point[2]]),
        ]
        for (operation, attributes, transform_point) in transforms
            transformed = edit(operation, mixed_selection, [pivot]; attributes)
            @test Set(transformed["changed_owner_ids"]) == Set(mixed_selection)
            @test transformed["drawing_blocks"] == exploded["drawing_blocks"]
            for original_item in exploded["drawing_scene"]["items"]
                projected_item = only(filter(item -> item["owner_id"] == original_item["owner_id"],
                    transformed["drawing_scene"]["items"]))
                @test projected_item["points"] == map(transform_point, original_item["points"])
            end
            @test edit("edit.undo")["drawing_scene"] == exploded["drawing_scene"]
            @test edit("edit.redo")["drawing_scene"] == transformed["drawing_scene"]
            @test edit("edit.undo")["drawing_scene"] == exploded["drawing_scene"]
        end
        AIMORAService.dispatch_request!(state, "save", "project.save", Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == exploded["drawing_scene"]
        @test reopened["drawing_blocks"] == exploded["drawing_blocks"]
    end
end
end
