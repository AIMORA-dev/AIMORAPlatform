# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingClipboardTests
using AIMORAProject, Dates, UUIDs, Test

@testset "cross-project drafting clipboard preserves exact snapshots without electrical assets" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.clipboard"), "Original clipboard fixture", licence)
    namespace = NamespaceId("org.aimora.clipboard")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata(id) = ProjectMetadata(ObjectIdentity(ProjectId(id)), "Clipboard",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata("project.source"), registry)
    target = new_drawing_project(metadata("project.target"), registry)
    view = only(base.drawings.views).identity.id
    target_view = only(target.drawings.views).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = coordinate("0", "0")
    base = replay_commands(base, plan_drafting_layer_creation(base, ProjectId("action.annotations"), view, "Annotations").commands)
    layer = ProjectId("action.annotations.layer")
    points = [coordinate("0.1000000000000000000000000000000001", "0"), coordinate("3", "5")]
    records = CanonicalDrawingRecord[
        DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"), points, source),
        DrawingRoute(ObjectIdentity(ProjectId("drawing.route")), view, layer, points, source),
        DrawingLabel(ObjectIdentity(ProjectId("drawing.label")), view, layer, first(points), "Feeder A", source),
    ]
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.clipboard"); additions = records).commands)
    ids = [record.identity.id for record in records]
    project = replay_commands(project, plan_drafting_appearance(project, ProjectId("action.clipboard.style"),
        view, ids, "#112233", "dash"; width = parse_exact_decimal("0.35")).commands)
    clipboard = capture_drafting_clipboard(project, view, reverse(ids), origin)
    @test length(clipboard.records) == 3
    @test length(clipboard.layers) == 1
    @test length(clipboard.styles) == 1
    plan = plan_drafting_paste(target, ProjectId("action.paste"), target_view, clipboard, coordinate("10", "-5"))
    pasted = replay_commands(target, plan.commands)
    @test project_physics_hash(pasted) == project_physics_hash(target)
    @test length(pasted.drawings.layers) == 2
    @test length(pasted.drawings.styles) == 1
    @test length(pasted.drawings.entities) == 1
    @test length(pasted.drawings.routes) == 1
    @test length(pasted.drawings.labels) == 1
    pasted_line = only(pasted.drawings.entities)
    @test pasted_line.points[1] == coordinate("10.1000000000000000000000000000000001", "-5")
    @test pasted_line.points[2] == coordinate("13", "0")
    @test pasted_line.container == target_view
    @test pasted_line.identity.id != ProjectId("drawing.line")
    @test pasted_line.provenance == source
    @test only(pasted.drawings.labels).text == "Feeder A"
    @test only(pasted.drawings.labels).anchor == pasted_line.points[1]
    @test drawing_record(pasted.drawings, pasted_line.layer).name == "Annotations"
    @test only(pasted.drawings.styles).properties == only(clipboard.styles).properties
    @test replay_commands(pasted, inverse_commands(target, plan.commands)).drawings == target.drawings
    repeated = replay_commands(pasted, plan_drafting_paste(pasted, ProjectId("action.paste.again"),
        target_view, clipboard, coordinate("20", "-5")).commands)
    @test length(repeated.drawings.layers) == 2
    @test length(repeated.drawings.styles) == 1
    @test length(repeated.drawings.entities) == 2
    @test project_physics_hash(repeated) == project_physics_hash(target)
    @test only(project.drawings.entities).points[1] == first(points)
    for invalid in (ProjectId[], [first(ids), first(ids)], [view])
        @test_throws SemanticValidationError capture_drafting_clipboard(project, view, invalid, origin)
    end
    @test_throws SemanticValidationError capture_drafting_clipboard(project, layer, ids, origin)
    @test_throws SemanticValidationError plan_drafting_paste(target, ProjectId("action.bad.paste"),
        only(target.drawings.layers).identity.id, clipboard, origin)
end
end
