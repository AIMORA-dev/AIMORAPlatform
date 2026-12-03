# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingClipboardCommandTests
using AIMORAService, AIMORAProject, Test

@testset "Revision checked cross project clipboard commands" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "clipboard.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        source_path = joinpath(root, "source.aimora.yaml")
        target_path = joinpath(root, "target.aimora.yaml")
        source = AIMORAService.dispatch_request!(state, "source", "project.create",
            Dict("path" => source_path, "name" => "Clipboard source")).result
        target = AIMORAService.dispatch_request!(state, "target", "project.create",
            Dict("path" => target_path, "name" => "Clipboard target")).result
        revisions = Dict(source["project_id"] => source["revision"], target["project_id"] => target["revision"])
        serial = Ref(0)
        function edit(project, operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}(), base_revision = revisions[project["project_id"]])
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "clipboard-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project["project_id"], "base_revision" => base_revision,
                    "transaction_id" => "clipboard-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revisions[project["project_id"]] = result["revision"]
            return result
        end
        @test all(operation -> operation in source["edit_operations"], ["clipboard.copy", "clipboard.cut", "clipboard.paste"])
        original = edit(source, "draw.line", String[], [[0.1, 0.0], [3.0, 4.0]];
            attributes = Dict("exact_points" => [["0.1000000000000000000000000000000001", "0"], ["3", "4"]]))
        owner = only(original["changed_owner_ids"])
        copied = edit(source, "clipboard.copy", [owner], [[0.0, 0.0]])
        @test copied["revision"] == original["revision"]
        @test copied["drawing_scene"] == original["drawing_scene"]
        @test isempty(copied["changed_owner_ids"])
        @test isempty(copied["invalidations"])
        @test copied["can_undo"] == original["can_undo"]
        @test copied["can_redo"] == original["can_redo"]
        @test_throws ServiceError edit(source, "clipboard.copy", [owner], [[0.0, 0.0]]; base_revision = source["revision"])
        physics = project_physics_hash(open_project(target_path).value.project)
        pasted = edit(target, "clipboard.paste", String[], [[10.0, -5.0]];
            attributes = Dict("clipboard_json" => copied["clipboard_json"]))
        item = only(pasted["drawing_scene"]["items"])
        @test item["owner_id"] != owner
        @test item["points"] == [[10.1, -5.0], [13.0, -1.0]]
        @test isempty(edit(target, "edit.undo")["drawing_scene"]["items"])
        @test edit(target, "edit.redo")["drawing_scene"] == pasted["drawing_scene"]
        cut = edit(source, "clipboard.cut", [owner], [[0.0, 0.0]])
        @test isempty(cut["drawing_scene"]["items"])
        @test cut["clipboard_json"] == copied["clipboard_json"]
        @test edit(source, "edit.undo")["drawing_scene"] == original["drawing_scene"]
        @test isempty(edit(source, "edit.redo")["drawing_scene"]["items"])
        for malformed in ("{}", "not json", repeat("[", 33) * repeat("]", 33))
            @test_throws ServiceError edit(target, "clipboard.paste", String[], [[0.0, 0.0]];
                attributes = Dict("clipboard_json" => malformed))
        end
        @test_throws ServiceError edit(target, "clipboard.paste", [item["owner_id"]], [[0.0, 0.0]];
            attributes = Dict("clipboard_json" => copied["clipboard_json"]))
        described = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => target["project_id"])).result
        @test described["drawing_scene"] == pasted["drawing_scene"]
        @test described["revision"] == revisions[target["project_id"]]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => target["project_id"], "base_revision" => revisions[target["project_id"]]))
        saved = open_project(target_path).value.project
        @test project_physics_hash(saved) == physics
        @test only(saved.drawings.entities).points[1].x == parse_exact_decimal("10.1000000000000000000000000000000001")
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => target_path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == pasted["drawing_scene"]
    end
end
end
