# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingPathVertexTests
using AIMORAProject, Dates, UUIDs, Test

@testset "exact drafting path vertices preserve identity and physics" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.path.vertices"), "Original path editing fixture", licence)
    namespace = NamespaceId("org.aimora.path.vertices")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("257e323a-d742-4d85-8ff5-7d2356e0cfc1"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.path.vertices")), "Path Editing",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    points = [coordinate("0", "0"), coordinate("10", "0"), coordinate("10", "10")]
    path = DrawingEntity(ObjectIdentity(ProjectId("drawing.path")), view, layer,
        ProjectId("entity.polyline"), points, source)
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer,
        ProjectId("entity.line"), points[1:2], source)
    closed = DrawingEntity(ObjectIdentity(ProjectId("drawing.closed")), view, layer,
        ProjectId("entity.polyline"), [points; first(points)], source)
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.paths");
        additions = [path, line, closed]).commands)
    for index in eachindex(points)
        destination = coordinate("12.125", "-3.0625")
        plan = plan_drafting_path_vertex(project, ProjectId("action.vertex.point$index"), view,
            [path.identity.id], index, destination)
        edited = replay_commands(project, plan.commands)
        record = drawing_record(edited.drawings, path.identity.id)
        expected = copy(points)
        expected[index] = destination
        @test collect(record.points) == expected
        @test record.identity == path.identity && record.style == path.style && record.layer == path.layer
        @test project_physics_hash(edited) == project_physics_hash(project)
        @test replay_commands(edited, inverse_commands(project, plan.commands)).drawings == project.drawings
    end
    for index in (1, 4)
        destination = coordinate("-5", "2")
        plan = plan_drafting_path_vertex(project, ProjectId("action.closed.point$index"), view,
            [closed.identity.id], index, destination)
        edited = drawing_record(replay_commands(project, plan.commands).drawings, closed.identity.id)
        @test first(edited.points) == last(edited.points) == destination
    end
    for original in (path, line)
        destination = coordinate("5", "3")
        plan = plan_drafting_path_insertion(project, ProjectId("action.insert." * original.identity.id.value),
            view, [original.identity.id], 1, destination)
        edited = replay_commands(project, plan.commands)
        record = drawing_record(edited.drawings, original.identity.id)
        @test collect(record.points) == [first(original.points); destination; collect(original.points)[2:end]]
        @test record.kind == ProjectId("entity.polyline") && record.identity == original.identity
        @test project_physics_hash(edited) == project_physics_hash(project)
        @test replay_commands(edited, inverse_commands(project, plan.commands)).drawings == project.drawings
    end
    for index in (0, 4)
        # Invalid vertex indices remain a distinct boundary from segment grips.
        @test_throws SemanticValidationError plan_drafting_path_vertex(project, ProjectId("action.bad.vertex"),
            view, [path.identity.id], index, coordinate("2", "3"))
    end
    @test_throws SemanticValidationError plan_drafting_path_vertex(project, ProjectId("action.collapsed.vertex"),
        view, [path.identity.id], 2, first(points))
    @test_throws SemanticValidationError plan_drafting_path_vertex(project, ProjectId("action.unchanged.vertex"),
        view, [path.identity.id], 2, points[2])
    @test_throws SemanticValidationError plan_drafting_path_insertion(project, ProjectId("action.bad.insert"),
        view, [path.identity.id], 3, coordinate("2", "3"))
    @test_throws SemanticValidationError plan_drafting_path_insertion(project, ProjectId("action.collapsed.insert"),
        view, [path.identity.id], 1, first(points))
    @test_throws SemanticValidationError plan_drafting_path_vertex(project, ProjectId("action.cross.view"),
        layer, [path.identity.id], 2, coordinate("2", "3"))
    @test_throws SemanticValidationError plan_drafting_path_vertex(project, ProjectId("action.multi.path"),
        view, [path.identity.id, line.identity.id], 2, coordinate("2", "3"))
    for destination in (first(points), last(points))
        merge = plan_drafting_path_vertex(project, ProjectId("action.vertex.merge"), view,
            [path.identity.id], 2, destination; merge_adjacent = true)
        merged = replay_commands(project, merge.commands)
        record = drawing_record(merged.drawings, path.identity.id)
        @test collect(record.points) == [first(points), last(points)]
        @test record.identity == path.identity && record.kind == path.kind
        @test project_physics_hash(merged) == project_physics_hash(project)
        @test replay_commands(merged, inverse_commands(project, merge.commands)).drawings == project.drawings
    end
    @test_throws SemanticValidationError plan_drafting_path_vertex(project,
        ProjectId("action.line.collapse"), view, [line.identity.id], 1, last(line.points);
        merge_adjacent = true)
    @test_throws SemanticValidationError plan_drafting_path_vertex(project,
        ProjectId("action.triangle.collapse"), view, [closed.identity.id], 2, first(closed.points);
        merge_adjacent = true)
    segment = plan_drafting_path_segment(project, ProjectId("action.segment.translate"),
        view, [path.identity.id], 1, coordinate("5", "0"), coordinate("5", "2.125"))
    segmented = replay_commands(project, segment.commands)
    @test collect(drawing_record(segmented.drawings, path.identity.id).points) ==
        [coordinate("0", "2.125"), coordinate("10", "2.125"), coordinate("10", "10")]
    @test project_physics_hash(segmented) == project_physics_hash(project)
    @test replay_commands(segmented, inverse_commands(project, segment.commands)).drawings == project.drawings
    @test_throws SemanticValidationError plan_drafting_path_segment(project,
        ProjectId("action.segment.unchanged"), view, [path.identity.id], 1,
        coordinate("5", "0"), coordinate("5", "0"))
end
end
