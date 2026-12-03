module DraftingBlockTests
using AIMORAProject, Dates, UUIDs, Test
@testset "Reusable exact geometry blocks" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.blocks"), "Original block fixture", licence)
    namespace = NamespaceId("org.aimora.blocks")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.blocks")), "Blocks",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    points = [coordinate("0.1000000000000000000000000000000001", "0"), coordinate("3", "4")]
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"), points, source)
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed"); additions = [line]).commands)
    plan = plan_drafting_block_creation(project, ProjectId("action.block"), view, [line.identity.id], "Frame", coordinate("0", "0"))
    blocked = replay_commands(project, plan.commands)
    block = only(blocked.drawings.blocks)
    instance = only(filter(entity -> entity.container == view, collect(blocked.drawings.entities)))
    @test block.name == "Frame"
    @test length(blocked.drawings.entities) == 2
    @test drawing_record(blocked.drawings, line.identity.id).container == block.identity.id
    extra_layer_plan = plan_drafting_layer_creation(blocked, ProjectId("action.member.layer"), view,
        "Block member")
    layered = replay_commands(blocked, extra_layer_plan.commands)
    member_layer = ProjectId("action.member.layer.layer")
    member_assignment = plan_drafting_layer_assignment(layered,
        ProjectId("action.assign.member.layer"), view, [line.identity.id], member_layer)
    assigned_member = replay_commands(layered, member_assignment.commands)
    @test drawing_record(assigned_member.drawings, line.identity.id).layer == member_layer
    @test drawing_record(assigned_member.drawings, instance.identity.id) == instance
    @test project_physics_hash(assigned_member) == project_physics_hash(blocked)
    @test replay_commands(assigned_member,
        inverse_commands(layered, member_assignment.commands)).drawings == layered.drawings
    @test_throws SemanticValidationError plan_drafting_layer_assignment(assigned_member,
        ProjectId("action.repeat.member.layer"), view, [line.identity.id], member_layer)
    @test only(expand_drafting_block(blocked, instance)).points == line.points
    rotated_member_plan = plan_drafting_rotation(blocked, ProjectId("action.member.rotate"),
        [line.identity.id], coordinate("0", "0"), parse_exact_decimal("90"))
    rotated_member = replay_commands(blocked, rotated_member_plan.commands)
    @test collect(only(expand_drafting_block(rotated_member, instance)).points) ==
        [coordinate("0", "0.1000000000000000000000000000000001"), coordinate("-4", "3")]
    scaled_member_plan = plan_drafting_scale(rotated_member, ProjectId("action.member.scale"),
        [line.identity.id], coordinate("0", "0"), parse_exact_decimal("2"))
    scaled_member = replay_commands(rotated_member, scaled_member_plan.commands)
    @test collect(only(expand_drafting_block(scaled_member, instance)).points) ==
        [coordinate("0", "0.2000000000000000000000000000000002"), coordinate("-8", "6")]
    @test replay_commands(scaled_member,
        inverse_commands(rotated_member, scaled_member_plan.commands)).drawings == rotated_member.drawings
    @test project_physics_hash(scaled_member) == project_physics_hash(blocked)
    horizontal_mirror = replay_commands(blocked,
        plan_drafting_axis_mirror(blocked, ProjectId("action.member.mirror.horizontal"),
            [line.identity.id], :horizontal, parse_exact_decimal("0")).commands)
    @test collect(only(expand_drafting_block(horizontal_mirror, instance)).points) ==
        [points[1], coordinate("3", "-4")]
    vertical_mirror = replay_commands(blocked,
        plan_drafting_axis_mirror(blocked, ProjectId("action.member.mirror.vertical"),
            [line.identity.id], :vertical, parse_exact_decimal("0")).commands)
    @test collect(only(expand_drafting_block(vertical_mirror, instance)).points) ==
        [coordinate("-0.1000000000000000000000000000000001", "0"), coordinate("-3", "4")]
    quarter_member = replay_commands(blocked,
        plan_drafting_quarter_rotation(blocked, ProjectId("action.member.quarter"),
            [line.identity.id], coordinate("0", "0")).commands)
    @test quarter_member.drawings == rotated_member.drawings
    @test project_physics_hash(horizontal_mirror) == project_physics_hash(blocked)
    @test project_physics_hash(vertical_mirror) == project_physics_hash(blocked)
    @test project_physics_hash(blocked) == project_physics_hash(project)
    @test replay_commands(blocked, inverse_commands(project, plan.commands)).drawings == project.drawings
    inserted = replay_commands(blocked, plan_drafting_block_insertion(blocked, ProjectId("action.insert"),
        view, layer, block.identity.id, coordinate("10", "-5")).commands)
    copy = drawing_record(inserted.drawings, ProjectId("action.insert.instance"))
    expanded = only(expand_drafting_block(inserted, copy))
    @test expanded.points[1] == coordinate("10.1000000000000000000000000000000001", "-5")
    @test expanded.points[2] == coordinate("13", "-1")
    @test expanded.identity == line.identity
    @test length(inserted.drawings.blocks) == 1
    explosion = plan_drafting_block_explosion(inserted, ProjectId("action.explode"), view, [copy.identity.id])
    exploded = replay_commands(inserted, explosion.commands)
    @test drawing_record(exploded.drawings, ProjectId("action.explode.part1")).points == expanded.points
    @test length(exploded.drawings.blocks) == 1
    @test replay_commands(exploded, inverse_commands(inserted, explosion.commands)).drawings == inserted.drawings
    @test project_physics_hash(exploded) == project_physics_hash(project)
    @test_throws SemanticValidationError plan_drafting_block_creation(blocked, ProjectId("action.duplicate"), view,
        [instance.identity.id], "frame", coordinate("0", "0"))
    @test_throws SemanticValidationError plan_drafting_block_explosion(project, ProjectId("action.bad"), view, [line.identity.id])
    @test_throws SemanticValidationError expand_drafting_block(inserted, copy; maximum_points = 1)
    nested = replay_commands(inserted, plan_drafting_block_creation(inserted, ProjectId("action.nested"), view,
        [copy.identity.id], "Nested", coordinate("10", "-5")).commands)
    @test only(expand_drafting_block(nested, drawing_record(nested.drawings, ProjectId("action.nested.instance")))).points == expanded.points
end
end
