module DraftingBlockAdditionTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Shared block membership aligns exact geometry and unbound text" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.block.addition"), "Original shared membership fixture", licence)
    namespace = NamespaceId("org.aimora.blockaddition")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("de9d0d24-5298-47f4-87c9-91f964bdba2e"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.block.addition")),
        "Shared members", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    seed = DrawingEntity(ObjectIdentity(ProjectId("drawing.seed")), view, layer, ProjectId("entity.line"),
        [point("0", "0"), point("3", "4")], source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed"); additions = [seed]).commands)
    project = replay_commands(project, plan_drafting_block_creation(project, ProjectId("action.block"),
        view, [seed.identity.id], "Shared", point("0", "0")).commands)
    block = only(project.drawings.blocks)
    project = replay_commands(project, plan_drafting_block_insertion(project, ProjectId("action.insert"),
        view, layer, block.identity.id, point("20", "30")).commands)
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.added.line")), view, layer, ProjectId("entity.line"),
        [point("10.1000000000000000000000000000000001", "10"), point("11", "10")], source)
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.added.label")), view, layer,
        point("10", "11"), "Shared annotation", source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.members");
        additions = CanonicalDrawingRecord[line, label]).commands)
    plan = plan_drafting_block_addition(project, ProjectId("action.add"), view, block.identity.id,
        [line.identity.id, label.identity.id], point("10", "10"))
    changed = replay_commands(project, plan.commands)
    @test changed.drawings.blocks == project.drawings.blocks
    @test drawing_record(changed.drawings, line.identity.id).container == block.identity.id
    @test drawing_record(changed.drawings, line.identity.id).points[1] ==
        point("0.1000000000000000000000000000000001", "0")
    @test drawing_record(changed.drawings, label.identity.id).view == block.identity.id
    @test drawing_record(changed.drawings, label.identity.id).anchor == point("0", "1")
    @test project_physics_hash(changed) == project_physics_hash(project)
    @test replay_commands(changed, inverse_commands(project, plan.commands)).drawings == project.drawings
    for (instance_id, anchor) in [(ProjectId("action.block.instance"), point("0", "1")),
        (ProjectId("action.insert.instance"), point("20", "31"))]
        expanded = expand_drafting_block(changed, drawing_record(changed.drawings, instance_id))
        @test length(expanded) == 3
        @test only(filter(record -> record isa DrawingLabel, expanded)).anchor == anchor
    end
    @test_throws SemanticValidationError plan_drafting_block_addition(project, ProjectId("action.empty"),
        view, block.identity.id, ProjectId[], point("0", "0"))
    @test_throws SemanticValidationError plan_drafting_block_addition(project, ProjectId("action.duplicate"),
        view, block.identity.id, [line.identity.id, line.identity.id], point("0", "0"))
    @test_throws SemanticValidationError plan_drafting_block_addition(project, ProjectId("action.recursive"),
        view, block.identity.id, [ProjectId("action.block.instance")], point("0", "0"))
    @test_throws SemanticValidationError plan_drafting_block_addition(changed, ProjectId("action.wrongview"),
        view, block.identity.id, [line.identity.id], point("0", "0"))
end
end
