# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingAnalyticTransformBoundsTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Analytic transform representation and atomic rejection" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.transform.bounds"), "Original transform fixture", licence)
    namespace = NamespaceId("org.aimora.transform.bounds")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("ec51de92-73af-49c7-8a73-b2237d25c4cc"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.transform.bounds")),
        "Transform bounds", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = point("0", "0")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.a.line")), view, layer,
        ProjectId("entity.line"), [point("1", "2"), point("3", "4")], source)
    circle = DrawingEntity(ObjectIdentity(ProjectId("drawing.circle")), view, layer,
        ProjectId("entity.circle"), [origin, point("4", "0")], source)
    ellipse = DrawingEntity(ObjectIdentity(ProjectId("drawing.ellipse")), view, layer,
        ProjectId("entity.ellipse"), [point("-4", "-2"), point("4", "2")], source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed");
        additions = [line, circle, ellipse]).commands)
    hash = project_resolved_hash(project)
    for selection in ([circle.identity.id], [line.identity.id, circle.identity.id])
        @test_throws SemanticValidationError plan_drafting_scale(project, ProjectId("action.axes"),
            selection, origin, (parse_exact_decimal("2"), parse_exact_decimal("1")))
        @test project_resolved_hash(project) == hash
    end
    for selection in ([ellipse.identity.id], [line.identity.id, ellipse.identity.id])
        rotation = plan_drafting_rotation(project, ProjectId("action.angle"),
            selection, origin, parse_exact_decimal("45"))
        rotated = replay_commands(project, rotation.commands)
        record = drawing_record(rotated.drawings, ellipse.identity.id)
        @test length(record.points) == 3
        samples = drawing_ellipse_display_points(record.points...)
        @test samples[1] ≈ [4 / sqrt(2), 4 / sqrt(2)]
        @test samples[33] ≈ [-2 / sqrt(2), 2 / sqrt(2)]
        @test project_physics_hash(rotated) == project_physics_hash(project)
        @test replay_commands(rotated, inverse_commands(project, rotation.commands)).drawings == project.drawings
        @test project_resolved_hash(project) == hash
    end
    scale = plan_drafting_scale(project, ProjectId("action.radius"), [circle.identity.id],
        origin, parse_exact_decimal("2"))
    scaled = replay_commands(project, scale.commands)
    @test collect(drawing_record(scaled.drawings, circle.identity.id).points) == [origin, point("8", "0")]
    @test replay_commands(scaled, inverse_commands(project, scale.commands)).drawings == project.drawings
    for angle in ("90", "180", "270", "-90", "450")
        rotation = plan_drafting_rotation(project, ProjectId("action.quarter"),
            [ellipse.identity.id], origin, parse_exact_decimal(angle))
        rotated = replay_commands(project, rotation.commands)
        @test project_physics_hash(rotated) == project_physics_hash(project)
        @test replay_commands(rotated, inverse_commands(project, rotation.commands)).drawings == project.drawings
    end
end
end
