# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLayerServiceTests
using AIMORAService
using AIMORAProject
using Test

@testset "layer creation assignment visibility printing and history preserve canonical drawings" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "layers.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "layers.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Layer Editing")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[]; attributes = Dict{String,Any}())
            serial[] += 1
            response = AIMORAService.dispatch_request!(state, "layer-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "layer-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        describe() = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => project_id)).result
        @test length(opened["drawing_layers"]) == 1
        created = edit("layer.create"; attributes = Dict("name" => "Annotations"))
        layer_id = only(created["changed_owner_ids"])
        @test length(created["drawing_layers"]) == 2
        @test length(describe()["drawing_layers"]) == 2
        @test_throws ServiceError edit("layer.create"; attributes = Dict("name" => "annotations"))
        line = edit("draw.line", String[], [[0.0, 0.0], [10.0, 5.0]])
        line_id = only(line["changed_owner_ids"])
        moved = edit("modify.layer", [line_id]; attributes = Dict("layer_id" => layer_id))
        @test length(moved["drawing_scene"]["items"]) == 1
        hidden = edit("layer.update"; attributes = Dict("layer_id" => layer_id,
            "name" => "Notes", "visible" => false, "printable" => false))
        @test isempty(hidden["drawing_scene"]["items"])
        @test !only(layer for layer in hidden["drawing_layers"] if layer["id"] == layer_id)["visible"]
        restored = edit("edit.undo")
        @test length(restored["drawing_scene"]["items"]) == 1
        @test only(layer for layer in restored["drawing_layers"] if layer["id"] == layer_id)["visible"]
        layer = only(layer for layer in describe()["drawing_layers"] if layer["id"] == layer_id)
        @test layer["name"] == "Annotations" && layer["visible"] && layer["printable"]
        redone = edit("edit.redo")
        @test isempty(redone["drawing_scene"]["items"])
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        saved = open_project(path).value.project
        @test drawing_record(saved.drawings, ProjectId(line_id)).layer == ProjectId(layer_id)
        @test length(saved.drawings.entities) == 1
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test isempty(reopened["drawing_scene"]["items"])
        @test length(reopened["drawing_layers"]) == 2
        layer = only(layer for layer in reopened["drawing_layers"] if layer["id"] == layer_id)
        @test layer["name"] == "Notes" && !layer["visible"] && !layer["printable"]
        edit("edit.undo")
        edit("edit.undo")
        edit("edit.undo")
        edit("edit.undo")
        @test length(describe()["drawing_layers"]) == 1
        @test isempty(describe()["drawing_scene"]["items"])
        disposable = edit("layer.create"; attributes = Dict("name" => "Temporary"))
        disposable_id = only(disposable["changed_owner_ids"])
        deleted = edit("layer.delete"; attributes = Dict("layer_id" => disposable_id))
        @test length(deleted["drawing_layers"]) == 1
        @test length(edit("edit.undo")["drawing_layers"]) == 2
        @test length(edit("edit.redo")["drawing_layers"]) == 1
        @test_throws ServiceError edit("layer.delete";
            attributes = Dict("layer_id" => only(opened["drawing_layers"])["id"]))
        current = edit("layer.create"; attributes = Dict("name" => "New Geometry"))
        current_id = only(current["changed_owner_ids"])
        drawn = edit("draw.line", String[], [[2.0, 3.0], [5.0, 7.0]];
            attributes = Dict("layer_id" => current_id))
        drawn_id = only(drawn["changed_owner_ids"])
        AIMORAService.dispatch_request!(state, "save-current-layer", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        current_project = open_project(path).value.project
        @test drawing_record(current_project.drawings, ProjectId(drawn_id)).layer == ProjectId(current_id)
        @test describe()["drawing_layer_id"] == only(opened["drawing_layers"])["id"]
        edit("layer.update"; attributes = Dict("layer_id" => current_id,
            "name" => "New Geometry", "visible" => false, "printable" => true))
        @test_throws ServiceError edit("draw.line", String[], [[0.0, 0.0], [1.0, 1.0]];
            attributes = Dict("layer_id" => current_id))
        @test_throws ServiceError edit("draw.line", String[], [[0.0, 0.0], [1.0, 1.0]];
            attributes = Dict("layer_id" => drawn_id))
        default_id = only(opened["drawing_layers"])["id"]
        edit("layer.update"; attributes = Dict("layer_id" => default_id,
            "name" => "Guides", "visible" => false, "printable" => false))
        @test_throws ServiceError edit("draw.line", String[], [[0.0, 0.0], [1.0, 1.0]])
        @test AIMORAService.dispatch_request!(state, "save-hidden", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[])).result["saved"]
        hidden_bytes = read(path)
        state = AIMORAService.ServiceState(configuration)
        @test_throws ServiceError AIMORAService.dispatch_request!(state, "invalid", "project.open",
            Dict("path" => path, "mode" => "drafting", "drawing_layer_id" => "layer.missing"))
        recovered = AIMORAService.dispatch_request!(state, "reopen-hidden", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        project_id = recovered["project_id"]
        revision[] = recovered["revision"]
        @test all(layer -> !layer["visible"], recovered["drawing_layers"])
        @test isempty(recovered["drawing_scene"]["items"]) && !recovered["modified"]
        @test read(path) == hidden_bytes
        @test_throws ServiceError edit("draw.line", String[], [[0.0, 0.0], [1.0, 1.0]])
        shown = edit("layer.update"; attributes = Dict("layer_id" => current_id,
            "name" => "New Geometry", "visible" => true, "printable" => true))
        @test only(shown["drawing_scene"]["items"])["owner_id"] == drawn_id
        @test read(path) == hidden_bytes
    end
end
end
