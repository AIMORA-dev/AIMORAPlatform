module DraftingBlockTransformTests
using AIMORAProject, Dates, UUIDs, Test
@testset "Exact shared definition block transforms" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    provenance = ProvenanceSource(ProjectId("source.block.transforms"), "Original block transform fixture", licence)
    namespace = NamespaceId("org.aimora.blocktransforms")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, provenance)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.block.transforms")), "Block Transforms",
        namespace, v"1.0.0", DateTime(2026,1,1), provenance), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    zero = point("0", "0")
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"),
        [point("1", "2"), point("3", "4")], provenance)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed"); additions = [line]).commands)
    project = replay_commands(project, plan_drafting_block_creation(project, ProjectId("action.block"), view,
        [line.identity.id], "Frame", zero).commands)
    id = ProjectId("action.block.instance")
    block_id = only(project.drawings.blocks).identity.id
    project = replay_commands(project, plan_drafting_block_insertion(project, ProjectId("action.insert"),
        view, layer, block_id, point("10", "0")).commands)
    second_id = ProjectId("action.insert.instance")
    ordered = plan_drafting_block_transform(project, ProjectId("action.deterministic"), view,
        [id, second_id], zero; quarter_turns = 1)
    reversed = plan_drafting_block_transform(project, ProjectId("action.deterministic"), view,
        [second_id, id], zero; quarter_turns = 1)
    @test ordered.commands == reversed.commands
    turn = plan_drafting_block_transform(project, ProjectId("action.turn"), view, [id], zero; quarter_turns = 1)
    rotated = replay_commands(project, turn.commands)
    geometry = only(expand_drafting_block(rotated, drawing_record(rotated.drawings, id)))
    @test collect(geometry.points) == [point("-2", "1"), point("-4", "3")]
    @test rotated.drawings.blocks == project.drawings.blocks
    @test drawing_record(rotated.drawings, line.identity.id) == drawing_record(project.drawings, line.identity.id)
    @test project_physics_hash(rotated) == project_physics_hash(project)
    @test replay_commands(rotated, inverse_commands(project, turn.commands)).drawings == project.drawings
    scaled = replay_commands(rotated, plan_drafting_block_transform(rotated, ProjectId("action.scale"), view, [id], zero;
        scale = parse_exact_decimal("0.5")).commands)
    @test collect(only(expand_drafting_block(scaled, drawing_record(scaled.drawings, id))).points) == [point("-1", "0.5"), point("-2", "1.5")]
    axis_scaled = replay_commands(project, plan_drafting_block_transform(project, ProjectId("action.axis.scale"),
        view, [id], zero; scale_x = parse_exact_decimal("2"), scale_y = parse_exact_decimal("0.5")).commands)
    @test collect(only(expand_drafting_block(axis_scaled, drawing_record(axis_scaled.drawings, id))).points) ==
        [point("2", "1"), point("6", "2")]
    @test project_physics_hash(axis_scaled) == project_physics_hash(project)
    mirrored = replay_commands(scaled, plan_drafting_block_transform(scaled, ProjectId("action.mirror"), view, [id], zero; mirror = :vertical).commands)
    @test collect(only(expand_drafting_block(mirrored, drawing_record(mirrored.drawings, id))).points) == [point("1", "0.5"), point("2", "1.5")]
    snapshot = capture_drafting_clipboard(mirrored, view, [id], zero)
    @test drafting_clipboard_from_payload(drafting_clipboard_payload(snapshot)).records == snapshot.records
    rebased = replay_commands(mirrored, plan_drafting_block_rebase(mirrored, ProjectId("action.rebase"), view,
        only(mirrored.drawings.blocks).identity.id, point("10", "20")).commands)
    @test expand_drafting_block(rebased, drawing_record(rebased.drawings,id)) == expand_drafting_block(mirrored, drawing_record(mirrored.drawings,id))
    nested = replay_commands(mirrored, plan_drafting_block_creation(mirrored, ProjectId("action.nest"), view, [id], "Nested", zero).commands)
    nested_id = ProjectId("action.nest.instance")
    nested = replay_commands(nested, plan_drafting_block_transform(nested, ProjectId("action.nestedturn"), view, [nested_id], zero; quarter_turns = 1).commands)
    @test collect(only(expand_drafting_block(nested, drawing_record(nested.drawings,nested_id))).points) == [point("-0.5", "1"), point("-1.5", "2")]
    @test_throws SemanticValidationError plan_drafting_block_transform(project, ProjectId("action.zero"), view,[id],zero; scale=parse_exact_decimal("0"))
    @test_throws SemanticValidationError plan_drafting_block_transform(project, ProjectId("action.noop"), view,[id],zero)
    @test_throws SemanticValidationError plan_drafting_block_transform(project, ProjectId("action.bad"), view,[line.identity.id],zero; quarter_turns=1)
end
end
