module DraftingPlotAppearanceServiceTests
using AIMORAService, AIMORAProject, Test

@testset "plot lineweight remains independent through drafting scene and storage" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "plot-width.sock"),
            session_token = repeat("e", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "plot-width.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Plot lineweight")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids = String[], points = Vector{Float64}[];
            attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, "plot-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision[],
                    "transaction_id" => "plot-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end

        created = edit("draw.line", String[], [[0.0, 0.0], [10.0, 5.0]])
        owner = only(created["changed_owner_ids"])
        plotted = edit("modify.appearance", [owner];
            attributes = Dict("stroke_width" => "0.35", "plot_lineweight" => "0.70"))
        item = only(plotted["drawing_scene"]["items"])
        @test item["stroke_width"] == 0.35
        @test item["plot_lineweight"] == 0.7
        AIMORAService.dispatch_request!(state, "plot-save", "project.save",
            Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
        project = open_project(path).value.project
        record = drawing_record(project.drawings, ProjectId(owner))
        style = drawing_record(project.drawings, record.style)
        @test only(property.value for property in style.properties if
            property.name == ProjectId("property.stroke_width")) == parse_exact_decimal("0.35")
        @test only(property.value for property in style.properties if
            property.name == ProjectId("property.plot_lineweight")) == parse_exact_decimal("0.70")
        for invalid in ("0", "-1", "1001")
            @test_throws ServiceError edit("modify.appearance", [owner];
                attributes = Dict("plot_lineweight" => invalid))
        end

        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "plot-reopen", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == plotted["drawing_scene"]
    end
end
end
