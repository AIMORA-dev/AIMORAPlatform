# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingEntityAppearanceMatrixTests
using AIMORAProject, AIMORAService, Test
include("semantic_symbol_fixture.jl")

@testset "Multi-entity appearance preserves exact geometry and a nonempty electrical graph" begin
    fixture = semantic_symbol_fixture()
    graph_revision = Base.include(Module(gensym(:AppearanceGraphExample)),
        joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    base = fixture.project
    graph = graph_revision.project.graphs
    project = CanonicalProject(base.metadata, base.registry, base.units, collect(base.records),
        SemanticGraphs(nodes = collect(graph.nodes), ports = collect(graph.ports),
            physical_connections = collect(graph.physical_connections),
            view_projections = collect(base.graphs.view_projections)),
        base.asset_library, base.hierarchy, base.control_system, base.event_scenarios,
        base.orchestration, base.drawings)
    @test !isempty(project.graphs.physical_connections)
    mktempdir() do root
        directory = joinpath(root, "AppearanceNetwork")
        @test save_project_directory(directory, project).value !== nothing
        path = joinpath(directory, "project.aimora.yaml")
        configuration = ServiceConfiguration(endpoint = joinpath(root, "appearance.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        opened = AIMORAService.dispatch_request!(state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, owners = String[], points = Vector{Float64}[];
                attributes = Dict{String,Any}())
            serial[] += 1
            result = AIMORAService.dispatch_request!(state, string(serial[]), "semantic.commit", Dict(
                "project_id" => opened["project_id"], "base_revision" => revision[],
                "transaction_id" => "appearance-matrix-$(serial[])", "operation" => operation,
                "semantic_ids" => owners, "points" => points, "attributes" => attributes)).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        function save()
            AIMORAService.dispatch_request!(state, "save-$(serial[])", "project.save",
                Dict("project_id" => opened["project_id"], "base_revision" => revision[]))
            loaded = open_project(path)
            @test loaded.value !== nothing
            isnothing(loaded.value) && error("Appearance matrix project failed reopen: $(loaded.diagnostics)")
            return loaded.value.project
        end
        cases = [
            ("draw.line", [[0.0, 0.0], [10.0, 0.0]]),
            ("draw.polyline", [[0.0, 10.0], [5.0, 15.0], [10.0, 10.0]]),
            ("draw.rectangle", [[20.0, 0.0], [30.0, 10.0]]),
            ("draw.circle", [[40.0, 0.0], [45.0, 0.0]]),
            ("draw.ellipse", [[50.0, 0.0], [60.0, 10.0]]),
            ("draw.arc", [[70.0, 0.0], [75.0, 5.0], [80.0, 0.0]]),
            ("draw.dimension", [[0.0, 20.0], [10.0, 20.0], [5.0, 25.0]]),
            ("draw.radius_dimension", [[20.0, 20.0], [25.0, 20.0]]),
            ("draw.diameter_dimension", [[40.0, 20.0], [45.0, 20.0]]),
            ("draw.angle_dimension", [[60.0, 20.0], [70.0, 20.0], [60.0, 30.0]]),
        ]
        owners = String[]
        case_names = String[]
        original_scene = opened["drawing_scene"]
        for (operation, points) in cases
            created = edit(operation, String[], points)
            push!(owners, only(created["changed_owner_ids"]))
            push!(case_names, operation)
            original_scene = created["drawing_scene"]
        end
        annotation_cases = [
            ("draw.hatch", [[0.0, 40.0], [10.0, 40.0], [10.0, 50.0], [0.0, 50.0]], Dict{String,Any}()),
            ("draw.text", [[20.0, 40.0]], Dict{String,Any}("text" => "Network note")),
            ("draw.leader", [[40.0, 40.0], [45.0, 45.0]], Dict{String,Any}("text" => "Feeder annotation")),
            ("draw.table", [[60.0, 40.0]], Dict{String,Any}(
                "rows" => [["Device", "Label"], ["Bus", "Main"]], "cell_width" => "10", "cell_height" => "5")),
        ]
        for (operation, points, attributes) in annotation_cases
            created = edit(operation, String[], points; attributes)
            created_owners = created["changed_owner_ids"]
            @test !isempty(created_owners)
            append!(owners, created_owners)
            append!(case_names, fill(operation, length(created_owners)))
            original_scene = created["drawing_scene"]
        end
        before = save()
        styled = edit("modify.appearance", owners; attributes = Dict(
            "stroke_color" => "#123456", "stroke_pattern" => "dash_dot", "stroke_width" => "0.375"))
        @test edit("edit.undo")["drawing_scene"] == original_scene
        @test edit("edit.redo")["drawing_scene"] == styled["drawing_scene"]
        for attributes in (Dict("stroke_color" => "red"), Dict("stroke_width" => "0"),
                Dict("stroke_pattern" => "unsupported"), Dict("font_bold" => true))
            before_rejection = revision[]
            @test_throws ServiceError edit("modify.appearance", owners; attributes)
            unchanged = AIMORAService.dispatch_request!(state, "rejected-$(serial[])", "project.describe",
                Dict("project_id" => opened["project_id"])).result
            @test unchanged["revision"] == before_rejection
            @test unchanged["drawing_scene"] == styled["drawing_scene"]
        end
        typography = edit("modify.appearance", owners[7:10]; attributes = Dict(
            "font_family" => "Noto Sans", "font_point_size" => "13.25", "font_bold" => true))
        @test edit("edit.undo")["drawing_scene"] == styled["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == typography["drawing_scene"]
        table_group_owner = only(owner for owner in owners if
            drawing_record(before.drawings, ProjectId(owner)) isa DrawingGroup)
        table_group = drawing_record(before.drawings, ProjectId(table_group_owner))
        group_styled = edit("modify.appearance", [table_group_owner]; attributes = Dict("stroke_width" => "0.5"))
        group_saved = save()
        @test drawing_record(group_saved.drawings, ProjectId(table_group_owner)) == table_group
        for member in table_group.members
            record = drawing_record(group_saved.drawings, member)
            style = drawing_record(group_saved.drawings, record.style)
            @test only(property.value for property in style.properties if
                property.name == ProjectId("property.stroke_width")) == parse_exact_decimal("0.5")
        end
        @test edit("edit.undo")["drawing_scene"] == typography["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"] == group_styled["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"] == typography["drawing_scene"]
        after = save()
        for attributes in (Dict("font_bold" => true), Dict("stroke_width" => "0"),
                Dict("stroke_pattern" => "unsupported"))
            before_rejection = revision[]
            @test_throws ServiceError edit("modify.appearance", [table_group_owner]; attributes)
            unchanged = AIMORAService.dispatch_request!(state, "group-rejected-$(serial[])", "project.describe",
                Dict("project_id" => opened["project_id"])).result
            @test unchanged["revision"] == before_rejection
            @test unchanged["drawing_scene"] == typography["drawing_scene"]
        end
        @test save() == after
        @test project_physics_hash(after) == project_physics_hash(project)
        @test after.graphs == project.graphs
        @test after.asset_library == project.asset_library
        @test after.drawings.projections == before.drawings.projections
        for (index, (operation, owner)) in enumerate(zip(case_names, owners))
            @testset "$operation / $owner" begin
                original = drawing_record(before.drawings, ProjectId(owner))
                current = drawing_record(after.drawings, ProjectId(owner))
                @test current.identity == original.identity
                if current isa DrawingGroup
                    @test current == original
                    continue
                end
                if current isa DrawingEntity
                    @test current.points == original.points
                    @test current.kind == original.kind
                    @test current.container == original.container
                else
                    @test current isa DrawingLabel
                    @test current.anchor == original.anchor
                    @test current.text == original.text
                    @test current.view == original.view
                end
                @test current.layer == original.layer
                style = drawing_record(after.drawings, current.style)
                properties = Dict(property.name.value => property.value for property in style.properties)
                @test properties["property.color"] == "#123456"
                @test properties["property.line_pattern"] == "dash_dot"
                @test properties["property.stroke_width"] == parse_exact_decimal("0.375")
                if 7 <= index <= 10
                    @test properties["property.font_family"] == "Noto Sans"
                    @test properties["property.font_point_size"] == parse_exact_decimal("13.25")
                    @test properties["property.font_bold"] === true
                end
            end
        end
        reopened = AIMORAService.dispatch_request!(AIMORAService.ServiceState(configuration), "fresh", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == typography["drawing_scene"]
    end
end
end
