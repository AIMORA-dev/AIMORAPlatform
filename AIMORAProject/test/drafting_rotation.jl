module DraftingRotationTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Arbitrary exact drafting and reusable block rotation" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.rotation"), "Original rotation fixture", licence)
    namespace = NamespaceId("org.aimora.rotation")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("a037802f-ad8f-44a5-aef3-e15f188acbe1"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.rotation")),
        "Arbitrary rotation", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = point("0", "0")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer,
        ProjectId("entity.line"), [point("1", "0"), point("2", "0")], source)
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.label")), view, layer,
        point("3", "4"), "Upright label", source)
    project = replay_commands(project,
        plan_drafting_edit(project, ProjectId("action.seed"); additions = [line]).commands)
    project = replay_commands(project,
        plan_drafting_edit(project, ProjectId("action.seed.label"); additions = [label]).commands)

    right_angle = replay_commands(project, plan_drafting_rotation(project,
        ProjectId("action.right.angle"), [line.identity.id], origin, parse_exact_decimal("90")).commands)
    @test collect(drawing_record(right_angle.drawings, line.identity.id).points) ==
        [point("0", "1"), point("0", "2")]
    diagonal = replay_commands(project, plan_drafting_rotation(project,
        ProjectId("action.diagonal"), [line.identity.id, label.identity.id], origin,
        parse_exact_decimal("45")).commands)
    first = drawing_record(diagonal.drawings, line.identity.id).points[1]
    rotated_label = drawing_record(diagonal.drawings, label.identity.id)
    @test rotated_label.identity == label.identity
    @test rotated_label.text == label.text
    @test rotated_label.style == label.style
    @test rotated_label.bound_owner == label.bound_owner
    @test rotated_label.bound_field == label.bound_field
    setprecision(BigFloat, 256) do
        x = BigFloat(first.x.coefficient) * BigFloat(10)^first.x.exponent
        y = BigFloat(first.y.coefficient) * BigFloat(10)^first.y.exponent
        @test abs(x - y) < big"1e-38"
        @test abs(x * x + y * y - 1) < big"1e-38"
        label_x = BigFloat(rotated_label.anchor.x.coefficient) * BigFloat(10)^rotated_label.anchor.x.exponent
        label_y = BigFloat(rotated_label.anchor.y.coefficient) * BigFloat(10)^rotated_label.anchor.y.exponent
        @test abs(label_x + sqrt(BigFloat(0.5))) < big"1e-38"
        @test abs(label_y - 7 * sqrt(BigFloat(0.5))) < big"1e-38"
    end
    @test replay_commands(diagonal, inverse_commands(project,
        plan_drafting_rotation(project, ProjectId("action.diagonal"),
            [line.identity.id, label.identity.id], origin, parse_exact_decimal("45")).commands)).drawings ==
        project.drawings
    @test project_physics_hash(diagonal) == project_physics_hash(project)
    @test_throws SemanticValidationError plan_drafting_rotation(project,
        ProjectId("action.noop"), [line.identity.id], origin, parse_exact_decimal("360"))

    block_project = replay_commands(project, plan_drafting_block_creation(project,
        ProjectId("action.block"), view, [line.identity.id], "Rotatable", origin).commands)
    instance = ProjectId("action.block.instance")
    rotated_block = replay_commands(block_project, plan_drafting_block_transform(block_project,
        ProjectId("action.block.rotate"), view, [instance], origin;
        rotation_degrees = parse_exact_decimal("45")).commands)
    expanded = only(expand_drafting_block(rotated_block,
        drawing_record(rotated_block.drawings, instance)))
    block_point = expanded.points[1]
    @test block_point == first
    @test project_physics_hash(rotated_block) == project_physics_hash(block_project)
end
end
