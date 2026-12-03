# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingPathProfileTests
using AIMORAProject, Test

@testset "Drafting path operation and ownership boundary matrix" begin
    fixture = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl")).project
    drawing_base = new_drawing_project(fixture.metadata, fixture.registry)
    view = only(drawing_base.drawings.views).identity.id
    layer = only(drawing_base.drawings.layers).identity.id
    source = fixture.metadata.provenance
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    start, middle, finish = coordinate("0", "0"), coordinate("5", "5"), coordinate("10", "10")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.line")), view, layer,
        ProjectId("entity.line"), [start, finish], source)
    polyline = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.polyline")), view, layer,
        ProjectId("entity.polyline"), [start, middle, finish], source)
    route = DrawingRoute(ObjectIdentity(ProjectId("drawing.profile.route")), view, layer,
        [start, middle, finish], source)
    electrical = DrawingRoute(ObjectIdentity(ProjectId("drawing.profile.electrical")), view, layer,
        [start, middle, finish], source; semantic_connection = ProjectId("connection.demo"))
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.profile.label")), view, layer, start,
        "Not a path", source)
    workspace = DrawingWorkspace(documents = collect(drawing_base.drawings.documents),
        views = collect(drawing_base.drawings.views), layers = collect(drawing_base.drawings.layers),
        entities = [line, polyline], routes = [route, electrical], labels = [label])
    project = CanonicalProject(fixture.metadata, fixture.registry, fixture.units, collect(fixture.records),
        fixture.graphs, fixture.asset_library, fixture.hierarchy, fixture.control_system,
        fixture.event_scenarios, fixture.orchestration, workspace)
    validate_project(project)
    physics_before = project_physics_hash(project)
    drawings_before = project.drawings
    through = coordinate("4", "0")
    profiles = [(role = "line", record = line, line_only = true, reversible = true),
        (role = "polyline", record = polyline, line_only = false, reversible = true),
        (role = "route", record = route, line_only = false, reversible = true),
        (role = "label", record = label, line_only = false, reversible = false),
        (role = "electrical", record = electrical, line_only = false, reversible = false)]
    operations = [(name = "offset", error = :unsupported_line_offset,
        plan = (action, ids) -> plan_drafting_line_offset_through(project, action, view, ids, through)),
        (name = "split", error = :unsupported_line_split,
            plan = (action, ids) -> plan_drafting_line_split(project, action, view, ids, middle)),
        (name = "reverse", error = :unsupported_path_reversal,
            plan = (action, ids) -> plan_drafting_path_reversal(project, action, view, ids))]
    executed = Set{String}()
    for operation in operations, profile in profiles
        case = operation.name * "." * profile.role
        push!(executed, case)
        @testset "$case" begin
            supported = operation.name == "reverse" ? profile.reversible : profile.line_only
            action = ProjectId("action.profile." * case)
            ids = [profile.record.identity.id]
            if supported
                plan = operation.plan(action, ids)
                changed = replay_commands(project, plan.commands)
                @test project_physics_hash(changed) == physics_before
                @test changed.graphs.ports == fixture.graphs.ports
                @test changed.graphs.physical_connections == fixture.graphs.physical_connections
                @test drawing_record(changed.drawings, electrical.identity.id) == electrical
                @test replay_commands(changed, inverse_commands(project, plan.commands)).drawings == drawings_before
                if operation.name == "reverse"
                    @test collect(drawing_record(changed.drawings, only(ids)).points) == reverse(collect(profile.record.points))
                elseif operation.name == "offset"
                    @test collect(drawing_record(changed.drawings, ProjectId(action.value * ".offset")).points) ==
                        [through, coordinate("14", "10")]
                else
                    @test collect(drawing_record(changed.drawings, ProjectId(action.value * ".segment1")).points) == [start, middle]
                    @test collect(drawing_record(changed.drawings, ProjectId(action.value * ".segment2")).points) == [middle, finish]
                end
            else
                rejection = try
                    operation.plan(action, ids)
                    nothing
                catch error
                    error
                end
                @test rejection isa SemanticValidationError
                if rejection isa SemanticValidationError
                    @test rejection.code == (profile.role == "electrical" ? :non_drafting_selection : operation.error)
                end
            end
            @test project_physics_hash(project) == physics_before
            @test project.drawings == drawings_before
        end
    end
    @test executed == Set(operation * "." * owner for operation in ("offset", "split", "reverse")
        for owner in ("line", "polyline", "route", "label", "electrical"))
    boundary = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.boundary")), view, layer,
        ProjectId("entity.line"), [coordinate("5", "0"), coordinate("5", "10")], source)
    far_boundary = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.far_boundary")), view, layer,
        ProjectId("entity.line"), [coordinate("15", "0"), coordinate("15", "20")], source)
    tail = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.tail")), view, layer,
        ProjectId("entity.line"), [finish, coordinate("20", "10")], source)
    gap = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.gap")), view, layer,
        ProjectId("entity.line"), [coordinate("10.0000000000000000000000000000000001", "10"), coordinate("20", "10")], source)
    branch = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.branch")), view, layer,
        ProjectId("entity.line"), [finish, coordinate("10", "20")], source)
    duplicate = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.duplicate")), view, layer,
        ProjectId("entity.line"), [finish, start], source)
    boundary_project = replay_commands(project, plan_drafting_edit(project,
        ProjectId("action.profile.boundaries"); additions = [boundary, far_boundary, tail, gap, branch, duplicate]).commands)
    validate_project(boundary_project)
    @test project_physics_hash(boundary_project) == physics_before
    side = coordinate("1", "1")
    boundary_operations = [(name = "trim", error = :unsupported_line_trim,
        plan = (action, id) -> plan_drafting_line_trim(boundary_project, action, view,
            [id, boundary.identity.id], middle, side)),
        (name = "extend", error = :unsupported_line_extend,
            plan = (action, id) -> plan_drafting_line_extend(boundary_project, action, view,
                [id, far_boundary.identity.id], coordinate("15", "15"), side)),
        (name = "join", error = :unsupported_drafting_join,
            plan = (action, id) -> plan_drafting_line_join(boundary_project, action, [id, tail.identity.id]))]
    for operation in boundary_operations, profile in profiles
        case = operation.name * "." * profile.role
        push!(executed, case)
        @testset "$case" begin
            action = ProjectId("action.profile." * case)
            if profile.line_only
                plan = operation.plan(action, profile.record.identity.id)
                changed = replay_commands(boundary_project, plan.commands)
                @test project_physics_hash(changed) == physics_before
                @test changed.graphs.ports == fixture.graphs.ports
                @test changed.graphs.physical_connections == fixture.graphs.physical_connections
                @test drawing_record(changed.drawings, electrical.identity.id) == electrical
                @test replay_commands(changed, inverse_commands(boundary_project, plan.commands)).drawings == boundary_project.drawings
                if operation.name == "join"
                    joined = drawing_record(changed.drawings, ProjectId(action.value * ".path"))
                    @test joined.kind == ProjectId("entity.polyline")
                    @test collect(joined.points) == [start, finish, coordinate("20", "10")]
                    @test line.identity.id ∉ drawing_workspace_ids(changed.drawings)
                    @test tail.identity.id ∉ drawing_workspace_ids(changed.drawings)
                else
                    expected = operation.name == "trim" ? [start, middle] : [start, coordinate("15", "15")]
                    @test collect(drawing_record(changed.drawings, line.identity.id).points) == expected
                    @test drawing_record(changed.drawings, boundary.identity.id) == boundary
                    @test drawing_record(changed.drawings, far_boundary.identity.id) == far_boundary
                end
            else
                rejection = try
                    operation.plan(action, profile.record.identity.id)
                    nothing
                catch error
                    error
                end
                @test rejection isa SemanticValidationError
                if rejection isa SemanticValidationError
                    @test rejection.code == (profile.role == "electrical" ? :non_drafting_selection : operation.error)
                end
            end
            @test project_physics_hash(boundary_project) == physics_before
            @test boundary_project.drawings == replay_commands(project, plan_drafting_edit(project,
                ProjectId("action.profile.boundaries"); additions = [boundary, far_boundary, tail, gap, branch, duplicate]).commands).drawings
        end
    end
    @test executed == Set(operation * "." * owner for operation in ("offset", "split", "reverse", "trim", "extend", "join")
        for owner in ("line", "polyline", "route", "label", "electrical"))
    @testset "Exact path boundary rejections preserve the canonical graph" begin
        join_cases = [(name = "gap", ids = [line.identity.id, gap.identity.id], code = :disconnected_drafting_join),
            (name = "branch", ids = [line.identity.id, tail.identity.id, branch.identity.id], code = :branching_drafting_join),
            (name = "duplicate_segment", ids = [line.identity.id, duplicate.identity.id], code = :duplicate_drafting_segment),
            (name = "duplicate_owner", ids = [line.identity.id, line.identity.id], code = :duplicate_drafting_owner)]
        for case in join_cases
            rejection = try
                plan_drafting_line_join(boundary_project, ProjectId("action.join.rejected." * case.name), case.ids)
                nothing
            catch error
                error
            end
            @test rejection isa SemanticValidationError
            if rejection isa SemanticValidationError
                @test rejection.code == case.code
            end
            @test project_physics_hash(boundary_project) == physics_before
        end
        point_cases = [(name = "trim_cut", code = :invalid_line_trim_cut,
            plan = () -> plan_drafting_line_trim(boundary_project, ProjectId("action.trim.invalid_cut"), view,
                [line.identity.id, boundary.identity.id], coordinate("6", "6"), side)),
            (name = "trim_ambiguous_side", code = :ambiguous_line_trim,
                plan = () -> plan_drafting_line_trim(boundary_project, ProjectId("action.trim.ambiguous_side"), view,
                    [line.identity.id, boundary.identity.id], middle, middle)),
            (name = "extend_noncollinear", code = :noncollinear_line_extend,
                plan = () -> plan_drafting_line_extend(boundary_project, ProjectId("action.extend.noncollinear"), view,
                    [line.identity.id, far_boundary.identity.id], coordinate("15", "14"), side)),
            (name = "extend_not_beyond", code = :nonextending_line_endpoint,
                plan = () -> plan_drafting_line_extend(boundary_project, ProjectId("action.extend.not_beyond"), view,
                    [line.identity.id, boundary.identity.id], middle, side)),
            (name = "extend_off_boundary", code = :invalid_line_extend_boundary,
                plan = () -> plan_drafting_line_extend(boundary_project, ProjectId("action.extend.off_boundary"), view,
                    [line.identity.id, far_boundary.identity.id], coordinate("16", "16"), side))]
        for case in point_cases
            rejection = try
                case.plan()
                nothing
            catch error
                error
            end
            @test rejection isa SemanticValidationError
            if rejection isa SemanticValidationError
                @test rejection.code == case.code
            end
            @test project_physics_hash(boundary_project) == physics_before
        end
    end
end
println("DRAFTING_PATH_OWNERSHIP_MATRIX_VERIFIED")
end
