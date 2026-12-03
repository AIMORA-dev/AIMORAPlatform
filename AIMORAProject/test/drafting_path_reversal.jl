# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingPathReversalTests
using AIMORAProject, Dates, UUIDs, Test

@testset "path reversal preserves exact shape and restores original identity after two reversals" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.path.direction"), "Original path direction fixture", licence)
    namespace = NamespaceId("org.aimora.direction")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.direction")), "Path Direction",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    points = [coordinate("0.1000000000000000000000000000000001", "0"), coordinate("3", "5"), coordinate("9", "7")]
    records = CanonicalDrawingRecord[
        DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"), points[1:2], source),
        DrawingEntity(ObjectIdentity(ProjectId("drawing.path")), view, layer, ProjectId("entity.polyline"), points, source),
        DrawingRoute(ObjectIdentity(ProjectId("drawing.route")), view, layer, points, source),
    ]
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.label")), view, layer, first(points), "Unchanged", source)
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.direction");
        additions = CanonicalDrawingRecord[records..., label]).commands)
    ids = [record.identity.id for record in records]
    plan = plan_drafting_path_reversal(project, ProjectId("action.reverse.paths"), view, ids)
    reversed = replay_commands(project, plan.commands)
    @test length(plan.commands) == 3
    @test project_physics_hash(reversed) == project_physics_hash(project)
    for original in records
        changed = drawing_record(reversed.drawings, original.identity.id)
        @test collect(changed.points) == reverse(collect(original.points))
        @test changed.identity == original.identity && changed.layer == original.layer
        @test changed.style == original.style && changed.provenance == original.provenance
    end
    @test drawing_record(reversed.drawings, label.identity.id) == label
    @test replay_commands(reversed, inverse_commands(project, plan.commands)).drawings == project.drawings
    @test replay_commands(reversed, plan_drafting_path_reversal(reversed,
        ProjectId("action.reverse.again"), view, ids).commands).drawings == project.drawings
    @test replay_commands(project, plan_drafting_path_reversal(project,
        ProjectId("action.reverse.paths"), view, reverse(ids)).commands).drawings == reversed.drawings
    for invalid in (ProjectId[], [first(ids), first(ids)], [first(ids), label.identity.id])
        @test_throws SemanticValidationError plan_drafting_path_reversal(project, ProjectId("action.bad.direction"), view, invalid)
    end
    @test_throws SemanticValidationError plan_drafting_path_reversal(project, ProjectId("action.bad.view"), layer, ids)
end
end
