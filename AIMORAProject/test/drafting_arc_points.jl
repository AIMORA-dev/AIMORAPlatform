# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingArcPointTests
using AIMORAProject, Dates, UUIDs, Test

@testset "exact independent arc point edits retain reversible ownership" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.arc.points"), "Original arc point fixture", licence)
    namespace = NamespaceId("org.aimora.arc.points")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("4eecb5fb-d083-4cd4-854d-cf042d81ce12"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.arc.points")),
        "Arc point editing", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    arc = DrawingEntity(ObjectIdentity(ProjectId("drawing.arc")), view, layer,
        ProjectId("entity.arc"), [point("-4", "0"), point("0", "-4"), point("4", "0")], source)
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer,
        ProjectId("entity.line"), [point("-10", "10"), point("10", "10")], source)
    project = replay_commands(project, plan_drafting_edit(project,
        ProjectId("action.seed.arc.points"); additions = [arc, line]).commands)
    geometry = drawing_arc_display_geometry(arc.points...)
    @test (geometry.center_x, geometry.center_y, geometry.radius) == (0.0, 0.0, 4.0)
    @test !geometry.clockwise
    @test geometry.start_angle == -Float64(pi) && geometry.finish_angle == 0.0
    reversed_geometry = drawing_arc_display_geometry(reverse(collect(arc.points))...)
    @test reversed_geometry.clockwise
    @test (reversed_geometry.center_x, reversed_geometry.center_y, reversed_geometry.radius) ==
        (geometry.center_x, geometry.center_y, geometry.radius)
    @test first(drawing_arc_display_points(arc.points...)) == [-4.0, 0.0]
    @test last(drawing_arc_display_points(arc.points...)) == [4.0, 0.0]
    for (index, destination) in enumerate((point("-5.125", "-1.25"),
        point("0.0625", "-6.5"), point("6.125", "1.25")))
        edit = plan_drafting_arc_point(project, ProjectId("action.arc.point" * string(index)),
            view, [arc.identity.id], index, destination)
        edited = replay_commands(project, edit.commands)
        result = drawing_record(edited.drawings, arc.identity.id)
        expected = collect(arc.points)
        expected[index] = destination
        @test collect(result.points) == expected
        @test result.identity == arc.identity && result.kind == arc.kind
        @test result.layer == arc.layer && result.style == arc.style
        @test result.provenance == arc.provenance
        @test drawing_record(edited.drawings, line.identity.id) == line
        @test project_physics_hash(edited) == project_physics_hash(project)
        restored = replay_commands(edited, inverse_commands(project, edit.commands))
        @test restored.drawings == project.drawings
        @test replay_commands(restored, edit.commands).drawings == edited.drawings
    end
    for (selection, index, destination, active_view) in (
        (ProjectId[], 1, point("-5", "0"), view),
        ([arc.identity.id, arc.identity.id], 1, point("-5", "0"), view),
        ([arc.identity.id, line.identity.id], 1, point("-5", "0"), view),
        ([line.identity.id], 1, point("-5", "0"), view),
        ([ProjectId("drawing.absent")], 1, point("-5", "0"), view),
        ([arc.identity.id], 0, point("-5", "0"), view),
        ([arc.identity.id], 4, point("-5", "0"), view),
        ([arc.identity.id], 2, point("0", "0"), view),
        ([arc.identity.id], 1, arc.points[3], view),
        ([arc.identity.id], 2, arc.points[2], view),
        ([arc.identity.id], 1, point("-5", "0"), layer),
    )
        @test_throws SemanticValidationError plan_drafting_arc_point(project,
            ProjectId("action.arc.rejected"), active_view, selection, index, destination)
        @test drawing_record(project.drawings, arc.identity.id) == arc
        @test drawing_record(project.drawings, line.identity.id) == line
    end
end
end
