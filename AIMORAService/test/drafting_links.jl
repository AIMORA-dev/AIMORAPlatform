# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLinksServiceTests
using AIMORAService, AIMORAProject, Test

@testset "external drawing links survive transactions and reopen" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "links.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "links.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Linked drawing")).result
        @test "modify.link" in opened["edit_operations"]
        @test "modify.unlink" in opened["edit_operations"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "links-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "links-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids, "points" => points,
                    "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics_hash = project_physics_hash(open_project(path).value.project)
        owner = only(edit("draw.line", String[], [[0.0, 0.0], [4.0, 0.0]])["changed_owner_ids"])
        linked = edit("modify.link", [owner];
            attributes = Dict("target" => "https://example.org/drawing/1"))
        first_link = only(linked["drawing_links"])
        @test first_link["owner_id"] == owner
        @test first_link["target"] == "https://example.org/drawing/1"
        updated = edit("modify.link", [owner];
            attributes = Dict("target" => "https://example.org/drawing/2"))
        @test only(updated["drawing_links"])["id"] == first_link["id"]
        @test only(updated["drawing_links"])["target"] == "https://example.org/drawing/2"
        @test edit("edit.undo")["drawing_links"] == linked["drawing_links"]
        @test edit("edit.redo")["drawing_links"] == updated["drawing_links"]
        copied = edit("clipboard.copy", [owner], [[0.0, 0.0]])
        @test occursin("\"version\":3", copied["clipboard_json"])
        pasted = edit("clipboard.paste", String[], [[10.0, 0.0]];
            attributes = Dict("clipboard_json" => copied["clipboard_json"]))
        @test length(pasted["drawing_links"]) == 2
        @test length(unique(link["owner_id"] for link in pasted["drawing_links"])) == 2
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_links"] == pasted["drawing_links"]
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        unlinked = edit("modify.unlink", [owner])
        @test length(unlinked["drawing_links"]) == 1
        @test edit("edit.undo")["drawing_links"] == pasted["drawing_links"]
        @test_throws ServiceError edit("modify.link", [owner];
            attributes = Dict("target" => "http://example.org/insecure"))
        member = only(edit("draw.line", String[], [[0.0, 20.0], [4.0, 20.0]])["changed_owner_ids"])
        created = edit("block.create", [member], [[0.0, 20.0]];
            attributes = Dict("block_name" => "Linked assembly"))
        shared = edit("modify.link", [member];
            attributes = Dict("target" => "https://example.org/assembly/member"))
        @test any(link -> link["owner_id"] == member &&
            link["target"] == "https://example.org/assembly/member", shared["drawing_links"])
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        @test edit("edit.undo")["drawing_links"] == created["drawing_links"]
        @test edit("edit.redo")["drawing_links"] == shared["drawing_links"]
        AIMORAService.dispatch_request!(state, "save-member", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        reopened_member = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration),
            "open-member", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test reopened_member["drawing_links"] == shared["drawing_links"]
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        moved_member = edit("modify.move", [member], [[0.0, 0.0], [3.0, 4.0]])
        @test moved_member["status"] == "accepted"
        @test any(item -> get(item, "member_id", nothing) == member &&
            first(item["points"]) == [3.0, 24.0], moved_member["drawing_scene"]["items"])
        @test project_physics_hash(open_project(path).value.project) == physics_hash
        @test edit("edit.undo")["drawing_scene"] == shared["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == moved_member["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save-moved-member", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        reopened_moved_member = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration),
            "open-moved-member", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test reopened_moved_member["drawing_scene"] == moved_member["drawing_scene"]
        rotated_member = edit("modify.rotate", [member], [[0.0, 0.0]];
            attributes = Dict("angle_degrees" => "90"))
        @test rotated_member["drawing_scene"] != moved_member["drawing_scene"]
        scaled_member = edit("modify.scale", [member], [[0.0, 0.0]];
            attributes = Dict("factor" => "2"))
        @test scaled_member["drawing_scene"] != rotated_member["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == rotated_member["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == scaled_member["drawing_scene"]
        horizontal_mirror = edit("modify.mirror_horizontal", [member], [[0.0, 0.0]])
        @test horizontal_mirror["drawing_scene"] != scaled_member["drawing_scene"]
        vertical_mirror = edit("modify.mirror_vertical", [member], [[0.0, 0.0]])
        @test vertical_mirror["drawing_scene"] != horizontal_mirror["drawing_scene"]
        quarter_member = edit("modify.rotate_quarter", [member], [[0.0, 0.0]])
        @test quarter_member["drawing_scene"] != vertical_mirror["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == vertical_mirror["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == quarter_member["drawing_scene"]
    end
end
end
