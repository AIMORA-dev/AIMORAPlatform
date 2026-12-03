# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingRadialDimensionServiceTests
using AIMORAService, AIMORAProject, Test

@testset "Radial dimensions retain exact rational and irrational measurements" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "radial.sock"),
            session_token = repeat("d", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "radial.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Radial measurements")).result
        physics = project_physics_hash(open_project(path).value.project)
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points = Vector{Float64}[];
            ids = String[], attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "radial-$(serial[])",
                "semantic.commit", Dict{String,Any}("project_id" => opened["project_id"],
                    "base_revision" => revision[], "transaction_id" => "radial-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids,
                    "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        completed = nothing
        dimension_ids = String[]
        for (operation, edge, expected) in (
            ("draw.radius_dimension", [1.0, 1.0], "R sqrt(2)"),
            ("draw.diameter_dimension", [1.0, 1.0], "D sqrt(8)"),
            ("draw.radius_dimension", [3.0, 4.0], "R 5"),
            ("draw.diameter_dimension", [3.0, 4.0], "D 10"),
        )
            result = edit(operation, [[0.0, 0.0], edge])
            owner = only(result["changed_owner_ids"])
            push!(dimension_ids, owner)
            items = filter(item -> item["owner_id"] == owner, result["drawing_scene"]["items"])
            @test length(items) == 2
            @test only(filter(item -> item["kind"] == "text", items))["text"] == expected
            completed = result["drawing_scene"]
        end
        @test_throws AIMORAService.ServiceError edit("draw.diameter_dimension",
            [[0.0, 0.0], [0.0, 0.0]])
        undone = edit("edit.undo")
        @test count(item -> item["kind"] == "text", undone["drawing_scene"]["items"]) == 3
        @test edit("edit.redo")["drawing_scene"] == completed
        styled = edit("modify.appearance"; ids = dimension_ids,
            attributes = Dict("font_point_size" => "22", "font_bold" => true))
        styled_texts = filter(item -> item["kind"] == "text", styled["drawing_scene"]["items"])
        @test length(styled_texts) == 4
        @test all(item -> item["font_point_size"] == 22.0 && item["font_bold"], styled_texts)
        @test edit("edit.undo")["drawing_scene"] == completed
        @test edit("edit.redo")["drawing_scene"] == styled["drawing_scene"]
        completed = styled["drawing_scene"]
        saved = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[])).result
        @test saved["saved"]
        @test project_physics_hash(open_project(path).value.project) == physics
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == completed
    end
end
end
