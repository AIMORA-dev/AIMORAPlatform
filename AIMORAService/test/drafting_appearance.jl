# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingAppearanceServiceTests
using AIMORAService, AIMORAProject, Test

@testset "appearance transactions project styles and preserve saved canonical history" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "appearance.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "appearance.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Appearance")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, selection = String[], points = Vector{Float64}[]; attributes = Dict{String,Any}())
            serial[] += 1
            response = AIMORAService.dispatch_request!(state, "appearance-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "appearance-$(serial[])", "operation" => operation,
                    "semantic_ids" => selection, "points" => points, "attributes" => attributes)).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        physics = project_physics_hash(open_project(path).value.project)
        @test "modify.appearance" in opened["edit_operations"]
        original = edit("draw.line", String[], [[0.0, 0.0], [10.0, 5.0]])
        owner = only(original["changed_owner_ids"])
        appearance = edit("modify.appearance", [owner];
            attributes = Dict("stroke_color" => "#ABCDEF", "stroke_pattern" => "dash", "stroke_width" => "0.35"))
        item = only(appearance["drawing_scene"]["items"])
        @test item["stroke_color"] == "#abcdef"
        @test item["stroke_pattern"] == "dash"
        @test item["stroke_width"] == 0.35
        @test item["points"] == only(original["drawing_scene"]["items"])["points"]
        @test item["owner_id"] == owner
        @test edit("edit.undo")["drawing_scene"] == original["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == appearance["drawing_scene"]
        for attributes in (Dict("stroke_color" => "red", "stroke_pattern" => "solid"),
            Dict("stroke_color" => "#112233", "stroke_pattern" => "invalid"),
            Dict("stroke_color" => 1, "stroke_pattern" => "solid"))
            @test_throws ServiceError edit("modify.appearance", [owner]; attributes)
        end
        described = AIMORAService.dispatch_request!(state, "describe", "project.describe", Dict("project_id" => project_id)).result
        @test described["revision"] == revision[]
        @test described["drawing_scene"] == appearance["drawing_scene"]
        for invalid in ("0", "-1", "1001")
            @test_throws ServiceError edit("modify.appearance", [owner];
                attributes = Dict("stroke_color" => "#abcdef", "stroke_pattern" => "dash", "stroke_width" => invalid))
        end
        AIMORAService.dispatch_request!(state, "save", "project.save", Dict("project_id" => project_id, "base_revision" => revision[]))
        saved = open_project(path).value.project
        @test project_physics_hash(saved) == physics
        @test length(saved.drawings.styles) == 1
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open", Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == appearance["drawing_scene"]
        split = edit("modify.break_at_point", [owner], [[5.0, 2.5]])
        @test length(split["drawing_scene"]["items"]) == 2
        for segment in split["drawing_scene"]["items"]
            @test segment["owner_id"] != owner
            @test segment["stroke_color"] == "#abcdef"
            @test segment["stroke_pattern"] == "dash"
            @test segment["stroke_width"] == 0.35
        end
        @test edit("edit.undo")["drawing_scene"] == appearance["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == split["drawing_scene"]
        split_ids = [item["owner_id"] for item in split["drawing_scene"]["items"]]
        reversed = edit("modify.reverse_path", split_ids)
        original_items = Dict(item["owner_id"] => item for item in split["drawing_scene"]["items"])
        for item in reversed["drawing_scene"]["items"]
            original_item = original_items[item["owner_id"]]
            @test item["points"] == reverse(original_item["points"])
            @test item["stroke_width"] == original_item["stroke_width"]
            @test item["stroke_color"] == original_item["stroke_color"]
            @test item["stroke_pattern"] == original_item["stroke_pattern"]
        end
        @test edit("edit.undo")["drawing_scene"] == split["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == reversed["drawing_scene"]
        label = edit("draw.text", String[], [[20.0, 10.0]]; attributes = Dict("text" => "Feeder annotation"))
        label_id = only(label["changed_owner_ids"])
        styled = edit("modify.appearance", [label_id]; attributes = Dict{String,Any}(
            "font_family" => "Noto Sans", "font_point_size" => "12.5000000000000000000000000000000001",
            "font_bold" => true, "font_italic" => true))
        text_item = only(item for item in styled["drawing_scene"]["items"] if item["kind"] == "text")
        @test text_item["font_family"] == "Noto Sans"
        @test text_item["font_point_size"] == 12.5
        @test text_item["font_bold"] === true
        @test text_item["font_italic"] === true
        @test text_item["points"] == [[20.0, 10.0]]
        @test [item for item in styled["drawing_scene"]["items"] if item["kind"] != "text"] == reversed["drawing_scene"]["items"]
        @test edit("edit.undo")["drawing_scene"] == label["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == styled["drawing_scene"]
        regular = edit("modify.appearance", [label_id]; attributes = Dict("font_bold" => false))
        regular_item = only(item for item in regular["drawing_scene"]["items"] if item["kind"] == "text")
        @test regular_item["font_bold"] === false
        @test regular_item["font_italic"] === true
        @test regular_item["font_point_size"] == 12.5
        for attributes in (Dict("font_family" => ""), Dict("font_family" => "Bad\nFont"),
            Dict("font_point_size" => "0"), Dict("font_point_size" => "1001"),
            Dict("font_point_size" => 12.5), Dict("font_bold" => 1), Dict("font_italic" => "false"), Dict{String,Any}())
            @test_throws ServiceError edit("modify.appearance", [label_id]; attributes)
        end
        @test_throws ServiceError edit("modify.appearance", [label_id, first(split_ids)];
            attributes = Dict("font_bold" => true))
        current = AIMORAService.dispatch_request!(state, "font-describe", "project.describe", Dict("project_id" => project_id)).result
        @test current["revision"] == revision[]
        @test current["drawing_scene"] == regular["drawing_scene"]
        AIMORAService.dispatch_request!(state, "font-save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        saved_font = open_project(path).value.project
        @test project_physics_hash(saved_font) == physics
        saved_label = drawing_record(saved_font.drawings, ProjectId(label_id))
        saved_style = drawing_record(saved_font.drawings, saved_label.style)
        @test only(property.value for property in saved_style.properties if property.name == ProjectId("property.font_point_size")) ==
            parse_exact_decimal("12.5000000000000000000000000000000001")
        reopened_font = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration), "font-reopen", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened_font["drawing_scene"] == regular["drawing_scene"]
    end
end
end
