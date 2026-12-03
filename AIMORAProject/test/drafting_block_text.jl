module DraftingBlockTextTests
using AIMORAProject, Dates, UUIDs, Test
@testset "Reusable block annotation ownership and exact expansion" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.block.text"), "Original annotated block fixture", licence)
    namespace = NamespaceId("org.aimora.blocktext")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.block.text")), "Annotated Blocks",
        namespace, v"1.0.0", DateTime(2026,1,1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    zero = point("0", "0")
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.label")), view, layer,
        point("0.1000000000000000000000000000000001", "2"), "Reusable annotation", source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed"); additions = [label]).commands)
    plan = plan_drafting_block_creation(project, ProjectId("action.block"), view, [label.identity.id], "Annotated", zero)
    blocked = replay_commands(project, plan.commands)
    instance_id = ProjectId("action.block.instance")
    member_move = plan_drafting_translation(blocked, ProjectId("action.member.move"),
        [label.identity.id], zero, point("3", "4"))
    moved_member = replay_commands(blocked, member_move.commands)
    @test only(moved_member.drawings.labels).anchor == point("3.1000000000000000000000000000000001", "6")
    @test only(expand_drafting_block(moved_member, drawing_record(moved_member.drawings, instance_id))).anchor ==
        point("3.1000000000000000000000000000000001", "6")
    @test replay_commands(moved_member, inverse_commands(blocked, member_move.commands)).drawings == blocked.drawings
    @test project_physics_hash(moved_member) == project_physics_hash(blocked)
    typography_plan = plan_drafting_appearance(moved_member, ProjectId("action.member.typography"),
        view, [label.identity.id]; font_point_size = parse_exact_decimal("14"), font_bold = true)
    styled_member = replay_commands(moved_member, typography_plan.commands)
    @test only(styled_member.drawings.labels).style != only(moved_member.drawings.labels).style
    @test only(expand_drafting_block(styled_member, drawing_record(styled_member.drawings, instance_id))).text ==
        label.text
    @test replay_commands(styled_member,
        inverse_commands(moved_member, typography_plan.commands)).drawings == moved_member.drawings
    @test project_physics_hash(styled_member) == project_physics_hash(blocked)
    scale_plan = plan_drafting_scale(styled_member, ProjectId("action.member.scale"),
        [label.identity.id], zero, parse_exact_decimal("2"))
    scaled_member = replay_commands(styled_member, scale_plan.commands)
    scaled_label = only(scaled_member.drawings.labels)
    @test scaled_label.anchor == point("6.2000000000000000000000000000000002", "12")
    @test scaled_label.identity == label.identity && scaled_label.text == label.text
    scaled_style = drawing_record(scaled_member.drawings, scaled_label.style)
    @test only(filter(property -> property.name == ProjectId("property.font_point_size"),
        collect(scaled_style.properties))).value == parse_exact_decimal("28")
    @test only(filter(property -> property.name == ProjectId("property.font_bold"),
        collect(scaled_style.properties))).value === true
    @test project_physics_hash(scaled_member) == project_physics_hash(styled_member)
    turn_plan = plan_drafting_rotation(scaled_member, ProjectId("action.member.rotate"),
        [label.identity.id], zero, parse_exact_decimal("90"))
    turned_member = replay_commands(scaled_member, turn_plan.commands)
    @test only(turned_member.drawings.labels).anchor ==
        point("-12", "6.2000000000000000000000000000000002")
    @test only(turned_member.drawings.labels).style == scaled_label.style
    @test project_physics_hash(turned_member) == project_physics_hash(scaled_member)
    @test replay_commands(turned_member,
        inverse_commands(scaled_member, turn_plan.commands)).drawings == scaled_member.drawings
    @test replay_commands(scaled_member,
        inverse_commands(styled_member, scale_plan.commands)).drawings == styled_member.drawings
    @test_throws SemanticValidationError plan_drafting_scale(styled_member,
        ProjectId("action.member.nonuniform"), [label.identity.id], zero,
        (parse_exact_decimal("2"), parse_exact_decimal("3")))
    @test_throws SemanticValidationError plan_drafting_scale(styled_member,
        ProjectId("action.member.too.large"), [label.identity.id], zero, parse_exact_decimal("100"))
    @test only(blocked.drawings.labels).view == only(blocked.drawings.blocks).identity.id
    @test only(expand_drafting_block(blocked, drawing_record(blocked.drawings,instance_id))) == label
    @test replay_commands(blocked, inverse_commands(project,plan.commands)).drawings == project.drawings
    @test project_physics_hash(blocked) == project_physics_hash(project)
    rotated = replay_commands(blocked, plan_drafting_block_transform(blocked, ProjectId("action.turn"), view, [instance_id], zero; quarter_turns=1).commands)
    expanded = only(expand_drafting_block(rotated, drawing_record(rotated.drawings, instance_id)))
    @test expanded.anchor == point("-2", "0.1000000000000000000000000000000001")
    @test expanded.text == label.text && expanded.provenance == label.provenance
    snapshot = capture_drafting_clipboard(rotated, view, [instance_id], zero)
    restored = drafting_clipboard_from_payload(drafting_clipboard_payload(snapshot))
    @test restored.records == snapshot.records
    @test length(restored.records) == 2
    pasted = replay_commands(rotated, plan_drafting_paste(rotated, ProjectId("action.paste"), view, restored, point("10", "20")).commands)
    pasted_instance = only(filter(entity -> entity.container == view && entity.identity.id != instance_id, collect(pasted.drawings.entities)))
    @test only(expand_drafting_block(pasted, pasted_instance)).anchor == point("8", "20.1000000000000000000000000000000001")
    explosion = plan_drafting_block_explosion(blocked, ProjectId("action.explode"), view, [instance_id])
    exploded = replay_commands(blocked, explosion.commands)
    @test count(item -> item.view == view, exploded.drawings.labels) == 1
    @test replay_commands(exploded, inverse_commands(blocked, explosion.commands)).drawings == blocked.drawings
    removed = replay_commands(exploded, plan_drafting_block_deletion(exploded, ProjectId("action.remove"),view,only(exploded.drawings.blocks).identity.id).commands)
    @test isempty(removed.drawings.blocks)
    @test length(removed.drawings.labels) == 1
    instance_scale = plan_drafting_block_transform(styled_member, ProjectId("action.instance.scale"),
        view, [instance_id], zero; scale = parse_exact_decimal("2"))
    scaled_instance = replay_commands(styled_member, instance_scale.commands)
    instance_expansion = expand_drafting_block(scaled_instance,
        drawing_record(scaled_instance.drawings, instance_id))
    @test instance_expansion isa DraftingBlockExpansion
    @test only(instance_expansion).anchor == point("6.2000000000000000000000000000000002", "12")
    @test only(scaled_instance.drawings.labels) == only(styled_member.drawings.labels)
    @test scaled_instance.drawings.styles == styled_member.drawings.styles
    @test only(filter(property -> property.name == ProjectId("property.font_point_size"),
        collect(only(instance_expansion.styles).properties))).value == parse_exact_decimal("28")
    @test only(filter(property -> property.name == ProjectId("property.font_bold"),
        collect(only(instance_expansion.styles).properties))).value === true
    @test project_physics_hash(scaled_instance) == project_physics_hash(styled_member)
    scaled_explosion = plan_drafting_block_explosion(scaled_instance,
        ProjectId("action.scaled.explosion"), view, [instance_id])
    exploded_instance = replay_commands(scaled_instance, scaled_explosion.commands)
    detached_label = only(filter(item -> item.view == view, collect(exploded_instance.drawings.labels)))
    @test detached_label.anchor == only(instance_expansion).anchor
    detached_style = drawing_record(exploded_instance.drawings, detached_label.style)
    @test only(filter(property -> property.name == ProjectId("property.font_point_size"),
        collect(detached_style.properties))).value == parse_exact_decimal("28")
    @test replay_commands(exploded_instance,
        inverse_commands(scaled_instance, scaled_explosion.commands)).drawings == scaled_instance.drawings
    @test_throws SemanticValidationError plan_drafting_block_transform(styled_member,
        ProjectId("action.instance.nonuniform"), view, [instance_id], zero;
        scale_x = parse_exact_decimal("2"), scale_y = parse_exact_decimal("3"))
    @test_throws SemanticValidationError plan_drafting_block_transform(styled_member,
        ProjectId("action.instance.oversize"), view, [instance_id], zero; scale = parse_exact_decimal("100"))
    nested_plan = plan_drafting_block_creation(scaled_instance, ProjectId("action.nested.annotation"),
        view, [instance_id], "Nested annotation", zero)
    nested_annotation = replay_commands(scaled_instance, nested_plan.commands)
    nested_id = ProjectId("action.nested.annotation.instance")
    nested_scaled = replay_commands(nested_annotation, plan_drafting_block_transform(nested_annotation,
        ProjectId("action.nested.annotation.scale"), view, [nested_id], zero;
        scale = parse_exact_decimal("3")).commands)
    nested_expansion = expand_drafting_block(nested_scaled, drawing_record(nested_scaled.drawings, nested_id))
    @test only(filter(property -> property.name == ProjectId("property.font_point_size"),
        collect(only(nested_expansion.styles).properties))).value == parse_exact_decimal("84")
    support_line = DrawingEntity(ObjectIdentity(ProjectId("drawing.annotation.support")),
        only(scaled_instance.drawings.blocks).identity.id, layer, ProjectId("entity.line"),
        [zero, point("1", "0")], source)
    supported = replay_commands(scaled_instance, plan_drafting_edit(scaled_instance,
        ProjectId("action.annotation.support"); additions = [support_line]).commands)
    member_detach = plan_drafting_block_member_removal(supported, ProjectId("action.annotation.detach"),
        view, only(supported.drawings.blocks).identity.id, [label.identity.id], instance_id)
    detached = replay_commands(supported, member_detach.commands)
    detached_member = drawing_record(detached.drawings, label.identity.id)
    @test detached_member.view == view && detached_member.anchor == only(instance_expansion).anchor
    @test drawing_record(detached.drawings, detached_member.style).properties == detached_style.properties
    @test replay_commands(detached, inverse_commands(supported, member_detach.commands)).drawings == supported.drawings
    @test project_physics_hash(detached) == project_physics_hash(supported)
    occupied_style = DrawingStyle(
        ObjectIdentity(ProjectId(instance_id.value * ".expanded_font.style1")),
        only(styled_member.drawings.documents).identity.id, "Occupied derived style name",
        DrawingTextStyle, DrawingStyleProperty[], source)
    second_annotation = DrawingLabel(ObjectIdentity(ProjectId("drawing.second.annotation")),
        only(styled_member.drawings.blocks).identity.id, layer, point("1", "1"),
        "Unstyled annotation", source)
    collision_project = replay_commands(styled_member, plan_drafting_edit(styled_member,
        ProjectId("action.annotation.style.collision");
        additions = CanonicalDrawingRecord[occupied_style, second_annotation],
        allow_style_changes = true).commands)
    collision_scaled = replay_commands(collision_project,
        plan_drafting_block_transform(collision_project, ProjectId("action.collision.scale"),
            view, [instance_id], zero; scale = parse_exact_decimal("2")).commands)
    collision_expansion = expand_drafting_block(collision_scaled,
        drawing_record(collision_scaled.drawings, instance_id))
    @test length(collision_expansion.styles) == 2
    @test length(unique(style.identity.id for style in collision_expansion.styles)) == 2
    @test all(style -> style.identity.id != occupied_style.identity.id, collision_expansion.styles)
    collision_styles = Dict(style.identity.id => style for style in collision_expansion.styles)
    for annotation in collision_expansion
        expected_size = annotation.identity.id == label.identity.id ? "28" : "20"
        @test only(filter(property -> property.name == ProjectId("property.font_point_size"),
            collect(collision_styles[annotation.style].properties))).value ==
            parse_exact_decimal(expected_size)
    end
    @test drawing_record(collision_scaled.drawings, occupied_style.identity.id) == occupied_style
    @test project_physics_hash(collision_scaled) == project_physics_hash(collision_project)
    missing_layer = DrawingLabel(ObjectIdentity(ProjectId("drawing.invalid.layer")), only(blocked.drawings.blocks).identity.id,
        ProjectId("layer.missing"), zero, "Invalid", source)
    @test_throws SemanticValidationError plan_drafting_edit(blocked, ProjectId("action.invalid.layer"); additions=[missing_layer])
    bound = DrawingLabel(ObjectIdentity(ProjectId("drawing.bound.label")), only(blocked.drawings.blocks).identity.id,
        layer, zero, "Bound", source; bound_owner=project.metadata.identity.id, bound_field="name")
    @test_throws SemanticValidationError replay_commands(blocked,
        [ProjectCommand(ProjectId("command.bound.block"), AddDrawingRecordPatch(bound))])
end
end
