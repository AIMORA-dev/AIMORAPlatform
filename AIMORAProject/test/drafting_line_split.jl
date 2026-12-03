# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLineSplitTests
using AIMORAProject, Dates, UUIDs, Test

@testset "exact drafting line splits preserve geometry ownership and reversible identity" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.line.split"), "Original exact splitting fixture", licence)
    namespace = NamespaceId("org.aimora.split")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.split")), "Line Splitting",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    start, finish = coordinate("0", "0"), coordinate("10", "10")
    point = coordinate("1.0000000000000000000000000000000001", "1.0000000000000000000000000000000001")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"), [start, finish], source)
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.split"); additions = [line]).commands)
    selection = [line.identity.id]
    plan = plan_drafting_line_split(project, ProjectId("action.line.split"), view, selection, point)
    split = replay_commands(project, plan.commands)
    @test length(plan.commands) == 3
    @test length(split.drawings.entities) == 2
    @test project_physics_hash(split) == project_physics_hash(project)
    @test [collect(record.points) for record in split.drawings.entities] == [[start, point], [point, finish]]
    for record in split.drawings.entities
        @test record.layer == layer && record.container == view
        @test record.provenance == line.provenance && record.style == line.style
        @test record.identity.id != line.identity.id
    end
    @test replay_commands(split, inverse_commands(project, plan.commands)).drawings == project.drawings
    for invalid in (start, finish, coordinate("11", "11"), coordinate("-1", "-1"),
        coordinate("1", "1.0000000000000000000000000000000001"))
        @test_throws SemanticValidationError plan_drafting_line_split(project, ProjectId("action.bad.split"), view, selection, invalid)
    end
    for invalid in (ProjectId[], [line.identity.id, line.identity.id], [view])
        @test_throws SemanticValidationError plan_drafting_line_split(project, ProjectId("action.bad.selection"), view, invalid, point)
    end
    @test_throws SemanticValidationError plan_drafting_line_split(project, ProjectId("action.bad.view"), layer, selection, point)
    @test project.drawings.entities[1] == line
end
end
