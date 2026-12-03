# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLineTrimTests
using AIMORAProject, Dates, UUIDs, Test

@testset "exact line trim retains the selected side without changing topology" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.line.trim"), "Original line trimming fixture", licence)
    namespace = NamespaceId("org.aimora.trim")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("82c70810-b58f-484b-b374-474469548e20"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.trim")), "Line Trimming",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    target = DrawingEntity(ObjectIdentity(ProjectId("drawing.target")), view, layer,
        ProjectId("entity.line"), [coordinate("0", "0"), coordinate("10", "10")], source)
    boundary = DrawingEntity(ObjectIdentity(ProjectId("drawing.boundary")), view, layer,
        ProjectId("entity.line"), [coordinate("5", "0"), coordinate("5", "10")], source)
    project = replay_commands(base,
        plan_drafting_edit(base, ProjectId("action.seed.trim"); additions = [target, boundary]).commands)
    selection = [target.identity.id, boundary.identity.id]
    cut = coordinate("5", "5")
    left = coordinate("1", "1")
    plan = plan_drafting_line_trim(project, ProjectId("action.trim.left"), view, selection, cut, left)
    trimmed = replay_commands(project, plan.commands)
    edited = drawing_record(trimmed.drawings, target.identity.id)
    @test collect(edited.points) == [coordinate("0", "0"), cut]
    @test edited.identity == target.identity
    @test edited.style == target.style && edited.layer == target.layer
    @test drawing_record(trimmed.drawings, boundary.identity.id) == boundary
    @test project_physics_hash(trimmed) == project_physics_hash(project)
    @test replay_commands(trimmed, inverse_commands(project, plan.commands)).drawings == project.drawings
    opposite = plan_drafting_line_trim(project, ProjectId("action.trim.right"), view,
        reverse(selection), cut, coordinate("9", "9"))
    @test collect(drawing_record(replay_commands(project, opposite.commands).drawings,
        target.identity.id).points) == [cut, coordinate("10", "10")]
    for (ids, point, side) in ((selection, coordinate("6", "6"), left),
        (selection, cut, cut), (selection, cut, coordinate("8", "1")),
        ([target.identity.id, target.identity.id], cut, left),
        ([target.identity.id], cut, left))
        @test_throws SemanticValidationError plan_drafting_line_trim(project,
            ProjectId("action.bad.trim"), view, ids, point, side)
    end
    @test_throws SemanticValidationError plan_drafting_line_trim(project,
        ProjectId("action.bad.view"), layer, selection, cut, left)
    @test drawing_record(project.drawings, target.identity.id) == target
    extension_boundary = DrawingEntity(ObjectIdentity(ProjectId("drawing.far_boundary")), view,
        layer, ProjectId("entity.line"), [coordinate("15", "0"), coordinate("15", "20")], source)
    extended_project = replay_commands(project, plan_drafting_edit(project,
        ProjectId("action.seed.extension"); additions = [extension_boundary]).commands)
    extended_plan = plan_drafting_line_extend(extended_project, ProjectId("action.extend"), view,
        [extension_boundary.identity.id, target.identity.id], coordinate("15", "15"), left)
    extended = replay_commands(extended_project, extended_plan.commands)
    @test collect(drawing_record(extended.drawings, target.identity.id).points) ==
        [coordinate("0", "0"), coordinate("15", "15")]
    @test drawing_record(extended.drawings, extension_boundary.identity.id) == extension_boundary
    @test project_physics_hash(extended) == project_physics_hash(extended_project)
    @test replay_commands(extended,
        inverse_commands(extended_project, extended_plan.commands)).drawings ==
        extended_project.drawings
    for endpoint in (coordinate("8", "8"), coordinate("15", "14"), cut)
        @test_throws SemanticValidationError plan_drafting_line_extend(extended_project,
            ProjectId("action.bad.extend"), view,
            [target.identity.id, extension_boundary.identity.id], endpoint, left)
    end
    @testset "endpoint edits retain exact coordinates and reversible ownership" begin
        destinations = (coordinate("-12.125", "7.0625"),
            coordinate("0.000001", "-0.000002"), coordinate("0", "10"),
            coordinate("10", "0"))
        for endpoint_index in (1, 2), (destination_index, destination) in enumerate(destinations)
            action = ProjectId("action.endpoint.end" * string(endpoint_index) * ".destination" *
                string(destination_index))
            endpoint_plan = plan_drafting_line_endpoint(project, action, view,
                [target.identity.id], endpoint_index, destination)
            endpoint_project = replay_commands(project, endpoint_plan.commands)
            endpoint_line = drawing_record(endpoint_project.drawings, target.identity.id)
            expected_points = collect(target.points)
            expected_points[endpoint_index] = destination
            @test collect(endpoint_line.points) == expected_points
            @test endpoint_line.identity == target.identity
            @test endpoint_line.layer == target.layer && endpoint_line.style == target.style
            @test drawing_record(endpoint_project.drawings, boundary.identity.id) == boundary
            @test project_physics_hash(endpoint_project) == project_physics_hash(project)
            restored = replay_commands(endpoint_project,
                inverse_commands(project, endpoint_plan.commands))
            @test restored.drawings == project.drawings
            @test replay_commands(restored, endpoint_plan.commands).drawings ==
                endpoint_project.drawings
        end
        for invalid_selection in (ProjectId[], [target.identity.id, target.identity.id],
            [target.identity.id, boundary.identity.id], [ProjectId("drawing.absent")])
            @test_throws SemanticValidationError plan_drafting_line_endpoint(project,
                ProjectId("action.endpoint.invalid_selection"), view, invalid_selection,
                1, coordinate("-1", "2"))
            @test drawing_record(project.drawings, target.identity.id) == target
            @test drawing_record(project.drawings, boundary.identity.id) == boundary
        end
    end
end
end
