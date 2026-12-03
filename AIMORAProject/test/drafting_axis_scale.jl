module DraftingAxisScaleTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Exact independent drafting axis scaling" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.axis.scale"), "Original axis scale fixture", licence)
    namespace = NamespaceId("org.aimora.axis.scale")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("ec51de92-73af-49c7-8a73-b2237d25c4cc"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.axis.scale")),
        "Axis scale", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = point("0", "0")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer,
        ProjectId("entity.line"), [point("1", "2"), point("3", "4")], source)
    project = replay_commands(project,
        plan_drafting_edit(project, ProjectId("action.seed"); additions = [line]).commands)
    horizontal = parse_exact_decimal("2")
    vertical = parse_exact_decimal("0.5")
    plan = plan_drafting_scale(project, ProjectId("action.axis.scale"), [line.identity.id], origin,
        (horizontal, vertical))
    scaled = replay_commands(project, plan.commands)
    @test collect(drawing_record(scaled.drawings, line.identity.id).points) ==
        [point("2", "1"), point("6", "2")]
    @test project_physics_hash(scaled) == project_physics_hash(project)
    @test replay_commands(scaled, inverse_commands(project, plan.commands)).drawings == project.drawings
    @test_throws SemanticValidationError plan_drafting_scale(project, ProjectId("action.invalid.scale"),
        [line.identity.id], origin, (horizontal, parse_exact_decimal("0")))
    ellipse = DrawingEntity(ObjectIdentity(ProjectId("drawing.ellipse")), view, layer,
        ProjectId("entity.ellipse"), [point("-4", "-2"), point("4", "2")], source)
    circle = DrawingEntity(ObjectIdentity(ProjectId("drawing.circle")), view, layer,
        ProjectId("entity.circle"), [origin, point("4", "0")], source)
    curves = replay_commands(project, plan_drafting_edit(project,
        ProjectId("action.seed.curves"); additions = [ellipse, circle]).commands)
    @testset "radius grip scaling retains exact independent curve ownership" begin
        for (axis, factors, expected) in (
            ("horizontal", (parse_exact_decimal("2"), parse_exact_decimal("1")),
                [point("-8", "-2"), point("8", "2")]),
            ("vertical", (parse_exact_decimal("1"), parse_exact_decimal("2")),
                [point("-4", "-4"), point("4", "4")]),
            ("independent", (horizontal, vertical), [point("-8", "-1"), point("8", "1")]),
        )
            edit = plan_drafting_scale(curves, ProjectId("action.ellipse." * axis),
                [ellipse.identity.id], origin, factors)
            edited = replay_commands(curves, edit.commands)
            result = drawing_record(edited.drawings, ellipse.identity.id)
            @test collect(result.points) == expected
            @test result.identity == ellipse.identity && result.layer == ellipse.layer
            @test result.style == ellipse.style && result.kind == ellipse.kind
            @test drawing_record(edited.drawings, circle.identity.id) == circle
            @test drawing_record(edited.drawings, line.identity.id) == line
            @test project_physics_hash(edited) == project_physics_hash(curves)
            restored = replay_commands(edited, inverse_commands(curves, edit.commands))
            @test restored.drawings == curves.drawings
            @test replay_commands(restored, edit.commands).drawings == edited.drawings
        end
        edit = plan_drafting_scale(curves, ProjectId("action.circle.radius"),
            [circle.identity.id], origin, horizontal)
        edited = replay_commands(curves, edit.commands)
        result = drawing_record(edited.drawings, circle.identity.id)
        @test collect(result.points) == [origin, point("8", "0")]
        @test result.identity == circle.identity && result.kind == circle.kind
        @test result.style == circle.style && result.layer == circle.layer
        @test drawing_record(edited.drawings, ellipse.identity.id) == ellipse
        @test project_physics_hash(edited) == project_physics_hash(curves)
        @test replay_commands(edited, inverse_commands(curves, edit.commands)).drawings ==
            curves.drawings
    end
end
end
