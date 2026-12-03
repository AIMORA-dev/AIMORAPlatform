# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLineOffsetTests
using AIMORAProject, Dates, UUIDs, Test

@testset "offset through exact point creates parallel drafting geometry" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.line.offset"), "Original offset fixture", licence)
    namespace = NamespaceId("org.aimora.offset")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("4891dfac-c1b0-4ec0-807a-b39d57ef03c7"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.offset")), "Line Offset",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    original = DrawingEntity(ObjectIdentity(ProjectId("drawing.offset.source")), view,
        layer, ProjectId("entity.line"), [coordinate("1.25", "2.5"),
            coordinate("4.25", "6.5")], source)
    project = replay_commands(base,
        plan_drafting_edit(base, ProjectId("action.seed.offset"); additions = [original]).commands)
    through = coordinate("10", "20")
    plan = plan_drafting_line_offset_through(project, ProjectId("action.offset"), view,
        [original.identity.id], through)
    offset = replay_commands(project, plan.commands)
    @test length(offset.drawings.entities) == 2
    @test drawing_record(offset.drawings, original.identity.id) == original
    copy = drawing_record(offset.drawings, ProjectId("action.offset.offset"))
    @test collect(copy.points) == [through, coordinate("13", "24")]
    @test copy.style == original.style && copy.layer == original.layer
    @test project_physics_hash(offset) == project_physics_hash(project)
    @test replay_commands(offset, inverse_commands(project, plan.commands)).drawings == project.drawings
    for invalid in (coordinate("1.25", "2.5"), coordinate("4.25", "6.5"),
        coordinate("7.25", "10.5"))
        @test_throws SemanticValidationError plan_drafting_line_offset_through(project,
            ProjectId("action.bad.offset"), view, [original.identity.id], invalid)
    end
    for ids in (ProjectId[], [original.identity.id, original.identity.id], [view])
        @test_throws SemanticValidationError plan_drafting_line_offset_through(project,
            ProjectId("action.bad.selection"), view, ids, through)
    end
    @test_throws SemanticValidationError plan_drafting_line_offset_through(project,
        ProjectId("action.bad.view"), layer, [original.identity.id], through)
end
end
