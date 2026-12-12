# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DrawingSheetServiceTests
using AIMORAProject
using AIMORAService
using Test

@testset "paper sheets preserve order and share one drawing history" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "sheets.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "drawing.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Sheet editing")).result
        project_id = opened["project_id"]
        model_id = opened["drawing_view_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        initial = open_project(path).value.project
        describe() = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => project_id)).result
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}(), base = revision[])
            serial[] += 1
            transaction = "sheets-$(serial[])"
            result = AIMORAService.dispatch_request!(state, transaction, "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => base,
                    "transaction_id" => transaction, "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            revision[] = result["revision"]
            return result
        end
        switch(id) = edit("view.switch"; attributes = Dict("view_id" => id))
        create(name, width, height) = edit("sheet.create"; attributes =
            Dict("name" => name, "width" => width, "height" => height))
        sheets(reply) = [row for row in reply["drawing_views"] if row["space"] == "paper"]
        save() = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[])).result

        @test opened["can_edit_sheets"]
        @test isempty(sheets(opened))
        plan = only(sheets(create("Plan", "420", "297")))
        detail = last(sheets(create("Detail", "210", "297")))
        @test [row["name"] for row in sheets(describe())] == ["Plan", "Detail"]
        @test plan["id"] != detail["id"]
        @test plan["sheet_id"] != detail["sheet_id"]
        created_revision = revision[]
        @test switch(detail["id"])["revision"] == created_revision
        # Undo from the sheet being removed must leave an operable model-space session.
        undone = edit("edit.undo")
        @test undone["drawing_view_id"] == model_id
        @test sheets(undone) == [plan]
        @test sheets(edit("edit.redo")) == [plan, detail]

        for (row, y) in ((plan, 5.0), (detail, 15.0))
            selected = switch(row["id"])
            @test selected["drawing_view_id"] == row["id"]
            @test isempty(selected["drawing_scene"]["items"])
            added = edit("draw.line", String[], [[5.0, y], [35.0, y]])
            @test only(added["drawing_scene"]["items"])["points"] == [[5.0, y], [35.0, y]]
        end
        original_order = [plan["sheet_id"], detail["sheet_id"]]
        reversed_order = reverse(original_order)
        @test sheets(edit("sheet.reorder", reversed_order)) == [detail, plan]
        @test save()["saved"]
        saved = read(path)
        before_rejections = describe()
        @test_throws ServiceError create("plan", "420", "297")
        @test_throws ServiceError create("Invalid", "0", "297")
        @test_throws ServiceError edit("sheet.reorder", [detail["sheet_id"], "sheet.foreign"])
        @test_throws ServiceError switch("view.foreign")
        @test_throws ServiceError edit("sheet.reorder", original_order; base = created_revision)
        @test describe() == before_rejections
        @test read(path) == saved
        @test sheets(edit("edit.undo")) == [plan, detail]
        @test sheets(edit("edit.redo")) == [detail, plan]
        @test save()["saved"]
        @test read(path) == saved

        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_view_id"] == model_id
        @test sheets(reopened) == [detail, plan]
        @test !reopened["modified"]
        final = open_project(path).value.project
        @test project_physics_hash(final) == project_physics_hash(initial)
        @test Set(entity.container.value for entity in final.drawings.entities) == Set([plan["id"], detail["id"]])
    end
end
end
