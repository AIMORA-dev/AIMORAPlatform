module SharedBlockMembershipServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Shared membership edits update every instance and persist atomically" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "membership.sock"),
            session_token = repeat("b", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "membership.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Shared membership")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[]; attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "membership-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "membership-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        physics = project_physics_hash(open_project(path).value.project)
        seed = edit("draw.line", String[], [[0.0, 0.0], [3.0, 4.0]])
        created = edit("block.create", [only(seed["changed_owner_ids"])], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Shared"))
        first_instance = only(created["drawing_scene"]["items"])["owner_id"]
        inserted = edit("block.insert", String[], [[100.0, 200.0]]; attributes = Dict("block_name" => "Shared"))
        instances = Set(item["owner_id"] for item in inserted["drawing_scene"]["items"])
        line = edit("draw.line", String[], [[10.0, 10.0], [11.0, 10.0]])
        label = edit("draw.text", String[], [[10.0, 11.0]]; attributes = Dict("text" => "Added"))
        member_id = only(line["changed_owner_ids"])
        changed = edit("block.add", [only(line["changed_owner_ids"]), only(label["changed_owner_ids"])],
            [[10.0, 10.0]]; attributes = Dict("block_name" => "Shared"))
        @test only(changed["drawing_blocks"])["member_count"] == 3
        @test length(only(changed["drawing_blocks"])["member_ids"]) == 3
        @test length(changed["drawing_scene"]["items"]) == 6
        @test Set(item["owner_id"] for item in changed["drawing_scene"]["items"]) == instances
        labels = filter(item -> item["kind"] == "text", changed["drawing_scene"]["items"])
        @test length(labels) == 2
        @test all(item -> item["text"] == "Added", labels)
        @test only(filter(item -> item["owner_id"] == first_instance, labels))["points"] == [[0.0, 1.0]]
        label_id = only(label["changed_owner_ids"])
        styled = edit("modify.appearance", [label_id]; attributes = Dict(
            "font_family" => "Noto Sans", "font_point_size" => "14.5", "font_italic" => true))
        @test styled["drawing_blocks"] == changed["drawing_blocks"]
        @test Set(item["owner_id"] for item in styled["drawing_scene"]["items"]) == instances
        for previous in changed["drawing_scene"]["items"]
            current = only(item for item in styled["drawing_scene"]["items"] if
                item["owner_id"] == previous["owner_id"] && item["points"] == previous["points"] &&
                item["kind"] == previous["kind"])
            if previous["kind"] == "text"
                @test current["text"] == previous["text"]
                @test current["font_family"] == "Noto Sans"
                @test current["font_point_size"] == 14.5
                @test current["font_italic"] === true
            else
                @test current == previous
            end
        end
        rejected_revision = revision[]
        @test_throws ServiceError edit("modify.appearance", [label_id, member_id];
            attributes = Dict("font_italic" => false))
        unchanged = AIMORAService.dispatch_request!(state, "shared-appearance-rejection", "project.describe",
            Dict("project_id" => opened["project_id"])).result
        @test unchanged["revision"] == rejected_revision
        @test unchanged["drawing_scene"] == styled["drawing_scene"]
        AIMORAService.dispatch_request!(state, "save-shared-appearance", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics
        appearance_reopened = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration),
            "open-shared-appearance", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test appearance_reopened["drawing_scene"] == styled["drawing_scene"]
        @test appearance_reopened["drawing_blocks"] == styled["drawing_blocks"]
        before_stroke = open_project(path).value.project
        shared_members = [only(seed["changed_owner_ids"]), member_id, label_id]
        stroked = edit("modify.appearance", shared_members; attributes = Dict(
            "stroke_color" => "#274653", "stroke_width" => "0.45", "stroke_pattern" => "dash"))
        @test stroked["drawing_blocks"] == styled["drawing_blocks"]
        @test length(stroked["drawing_scene"]["items"]) == 6
        AIMORAService.dispatch_request!(state, "save-shared-stroke", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        after_stroke = open_project(path).value.project
        @test project_physics_hash(after_stroke) == physics
        @test after_stroke.drawings.blocks == before_stroke.drawings.blocks
        for id in ProjectId.(shared_members)
            previous = drawing_record(before_stroke.drawings, id)
            current = drawing_record(after_stroke.drawings, id)
            @test current.identity == previous.identity
            @test current.layer == previous.layer
            if current isa DrawingLabel
                @test current.anchor == previous.anchor
                @test current.text == previous.text
                @test current.view == previous.view
            else
                @test current.points == previous.points
                @test current.container == previous.container
                @test current.kind == previous.kind
            end
            properties = Dict(property.name.value => property.value for property in
                drawing_record(after_stroke.drawings, current.style).properties)
            @test properties["property.color"] == "#274653"
            @test properties["property.stroke_width"] == parse_exact_decimal("0.45")
            @test properties["property.line_pattern"] == "dash"
            if id == ProjectId(label_id)
                @test properties["property.font_point_size"] == parse_exact_decimal("14.5")
                @test properties["property.font_italic"] === true
            end
        end
        stroke_reopened = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration),
            "open-shared-stroke", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test stroke_reopened["drawing_scene"] == stroked["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == styled["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == stroked["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == styled["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == changed["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == styled["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == changed["drawing_scene"]
        @test_throws AIMORAService.ServiceError edit("block.add", [first_instance], [[0.0, 0.0]];
            attributes = Dict("block_name" => "Shared"))
        @test edit("edit.undo")["drawing_scene"] == label["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == changed["drawing_scene"]
        detached = edit("block.remove", [member_id]; attributes = Dict(
            "block_name" => "Shared", "block_instance_id" => first_instance))
        @test length(detached["drawing_scene"]["items"]) == 5
        @test length(filter(item -> item["kind"] == "line", detached["drawing_scene"]["items"])) == 3
        @test edit("edit.undo")["drawing_scene"] == changed["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == detached["drawing_scene"]
        grouped = edit("group.create", [member_id]; attributes = Dict("group_name" => "Panel"))
        @test length(grouped["drawing_groups"]) == 1
        @test only(grouped["drawing_groups"])["name"] == "Panel"
        renamed_group = edit("group.rename"; attributes = Dict(
            "group_name" => "Panel", "new_name" => "Panel Review"))
        @test only(renamed_group["drawing_groups"])["name"] == "Panel Review"
        @test only(renamed_group["drawing_groups"])["id"] == only(grouped["drawing_groups"])["id"]
        @test edit("edit.undo")["drawing_groups"] == grouped["drawing_groups"]
        @test edit("edit.redo")["drawing_groups"] == renamed_group["drawing_groups"]
        @test edit("edit.undo")["drawing_groups"] == grouped["drawing_groups"]
        ungrouped = edit("group.ungroup"; attributes = Dict("group_name" => "Panel"))
        @test isempty(ungrouped["drawing_groups"])
        @test edit("edit.undo")["drawing_groups"] == grouped["drawing_groups"]
        @test edit("edit.redo")["drawing_groups"] == ungrouped["drawing_groups"]
        saved_set = edit("selection_set.create", [member_id]; attributes = Dict(
            "selection_set_name" => "Panel members"))
        @test length(saved_set["drawing_selection_sets"]) == 1
        @test only(saved_set["drawing_selection_sets"])["name"] == "Panel members"
        renamed_set = edit("selection_set.rename"; attributes = Dict(
            "selection_set_name" => "Panel members", "new_name" => "Review members"))
        @test only(renamed_set["drawing_selection_sets"])["name"] == "Review members"
        @test only(renamed_set["drawing_selection_sets"])["id"] ==
            only(saved_set["drawing_selection_sets"])["id"]
        @test edit("edit.undo")["drawing_selection_sets"] == saved_set["drawing_selection_sets"]
        @test edit("edit.redo")["drawing_selection_sets"] == renamed_set["drawing_selection_sets"]
        @test edit("edit.undo")["drawing_selection_sets"] == saved_set["drawing_selection_sets"]
        deleted_set = edit("selection_set.delete"; attributes = Dict(
            "selection_set_name" => "Panel members"))
        @test isempty(deleted_set["drawing_selection_sets"])
        @test edit("edit.undo")["drawing_selection_sets"] == saved_set["drawing_selection_sets"]
        @test edit("edit.redo")["drawing_selection_sets"] == deleted_set["drawing_selection_sets"]
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        @test project_physics_hash(open_project(path).value.project) == physics
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == ungrouped["drawing_scene"]
    end
end
end
