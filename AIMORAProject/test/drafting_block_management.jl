module DraftingBlockManagementTests
using AIMORAProject, Dates, UUIDs, Test
include("drafting_block_addition.jl")
@testset "Shared block rename and unused definition removal" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.block.management"), "Original block management fixture", licence)
    namespace = NamespaceId("org.aimora.blockmanagement")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.block.management")), "Block Management",
        namespace, v"1.0.0", DateTime(2026,1,1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"),
        [point("0", "0"), point("3", "4")], source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed"); additions = [line]).commands)
    project = replay_commands(project, plan_drafting_block_creation(project, ProjectId("action.block"), view,
        [line.identity.id], "Original", point("0", "0")).commands)
    block = only(project.drawings.blocks)
    plan = plan_drafting_block_rename(project, ProjectId("action.rename"), view, block.identity.id, "Renamed")
    renamed = replay_commands(project, plan.commands)
    @test only(renamed.drawings.blocks).name == "Renamed"
    @test only(renamed.drawings.blocks).identity == block.identity
    @test renamed.drawings.entities == project.drawings.entities
    @test project_physics_hash(renamed) == project_physics_hash(project)
    @test replay_commands(renamed, inverse_commands(project, plan.commands)).drawings == project.drawings
    instance_id = ProjectId("action.block.instance")
    before_geometry = expand_drafting_block(renamed, drawing_record(renamed.drawings, instance_id))
    rebase = plan_drafting_block_rebase(renamed, ProjectId("action.rebase"), view, block.identity.id,
        point("0.1000000000000000000000000000000001", "-5"))
    rebased = replay_commands(renamed, rebase.commands)
    @test expand_drafting_block(rebased, drawing_record(rebased.drawings, instance_id)) == before_geometry
    @test only(rebased.drawings.blocks).base_point == point("0.1000000000000000000000000000000001", "-5")
    @test only(drawing_record(rebased.drawings, instance_id).points) == only(rebased.drawings.blocks).base_point
    @test project_physics_hash(rebased) == project_physics_hash(renamed)
    @test replay_commands(rebased, inverse_commands(renamed, rebase.commands)).drawings == renamed.drawings
    @test_throws SemanticValidationError plan_drafting_block_rebase(renamed, ProjectId("action.samebase"), view, block.identity.id, block.base_point)
    nested = replay_commands(renamed, plan_drafting_block_creation(renamed, ProjectId("action.nest"), view,
        [instance_id], "Nested", point("0", "0")).commands)
    outer_id = ProjectId("action.nest.instance")
    nested_geometry = expand_drafting_block(nested, drawing_record(nested.drawings, outer_id))
    nested_rebased = replay_commands(nested, plan_drafting_block_rebase(nested, ProjectId("action.nestedrebase"),
        view, block.identity.id, point("10", "20")).commands)
    @test expand_drafting_block(nested_rebased, drawing_record(nested_rebased.drawings, outer_id)) == nested_geometry
    member = only([entity for entity in renamed.drawings.entities if entity.container == block.identity.id])
    detached_plan = plan_drafting_block_member_removal(renamed, ProjectId("action.member.remove"), view,
        block.identity.id, [member.identity.id], instance_id)
    detached = replay_commands(renamed, detached_plan.commands)
    detached_member = drawing_record(detached.drawings, member.identity.id)
    @test detached_member.container == view
    @test detached_member.points == member.points
    @test length([entity for entity in detached.drawings.entities if entity.block_definition == block.identity.id]) == 1
    @test replay_commands(detached, inverse_commands(renamed, detached_plan.commands)).drawings == renamed.drawings
    @test_throws SemanticValidationError plan_drafting_block_member_removal(renamed,
        ProjectId("action.member.bad"), view, block.identity.id, [instance_id], instance_id)
    group_plan = plan_drafting_group_creation(detached, ProjectId("action.group"), view,
        [detached_member.identity.id], "Panel")
    grouped = replay_commands(detached, group_plan.commands)
    group = only(grouped.drawings.groups)
    @test group.name == "Panel"
    @test collect(group.members) == [detached_member.identity.id]
    @test project_physics_hash(grouped) == project_physics_hash(detached)
    rename_plan = plan_drafting_group_rename(grouped, ProjectId("action.group.rename"),
        view, "Panel", "Panel Review")
    renamed_group = replay_commands(grouped, rename_plan.commands)
    @test only(renamed_group.drawings.groups).identity.id == group.identity.id
    @test collect(only(renamed_group.drawings.groups).members) == collect(group.members)
    @test only(renamed_group.drawings.groups).name == "Panel Review"
    @test project_physics_hash(renamed_group) == project_physics_hash(grouped)
    @test replay_commands(renamed_group,
        inverse_commands(grouped, rename_plan.commands)).drawings == grouped.drawings
    @test_throws SemanticValidationError plan_drafting_group_rename(grouped,
        ProjectId("action.group.noop"), view, "Panel", "Panel")
    ungroup_plan = plan_drafting_group_ungroup(grouped, ProjectId("action.ungroup"), view, "Panel")
    ungrouped = replay_commands(grouped, ungroup_plan.commands)
    @test isempty(ungrouped.drawings.groups)
    @test replay_commands(ungrouped, inverse_commands(grouped, ungroup_plan.commands)).drawings == grouped.drawings
    selection_set_plan = plan_drafting_selection_set_creation(ungrouped,
        ProjectId("action.selection.set"), view, [detached_member.identity.id], "Panel members")
    with_selection_set = replay_commands(ungrouped, selection_set_plan.commands)
    selection_set = only(with_selection_set.drawings.selection_sets)
    @test selection_set.name == "Panel members"
    @test collect(selection_set.members) == [detached_member.identity.id]
    @test project_physics_hash(with_selection_set) == project_physics_hash(ungrouped)
    rename_selection_set_plan = plan_drafting_selection_set_rename(with_selection_set,
        ProjectId("action.selection.rename"), view, "Panel members", "Review members")
    renamed_selection_set = replay_commands(with_selection_set, rename_selection_set_plan.commands)
    @test only(renamed_selection_set.drawings.selection_sets).identity.id == selection_set.identity.id
    @test collect(only(renamed_selection_set.drawings.selection_sets).members) ==
        collect(selection_set.members)
    @test only(renamed_selection_set.drawings.selection_sets).name == "Review members"
    @test project_physics_hash(renamed_selection_set) == project_physics_hash(with_selection_set)
    @test replay_commands(renamed_selection_set,
        inverse_commands(with_selection_set, rename_selection_set_plan.commands)).drawings ==
        with_selection_set.drawings
    @test_throws SemanticValidationError plan_drafting_selection_set_rename(with_selection_set,
        ProjectId("action.selection.noop"), view, "Panel members", "Panel members")
    delete_selection_set_plan = plan_drafting_selection_set_deletion(with_selection_set,
        ProjectId("action.selection.delete"), view, "Panel members")
    without_selection_set = replay_commands(with_selection_set, delete_selection_set_plan.commands)
    @test isempty(without_selection_set.drawings.selection_sets)
    @test replay_commands(without_selection_set,
        inverse_commands(with_selection_set, delete_selection_set_plan.commands)).drawings ==
        with_selection_set.drawings
    @test_throws SemanticValidationError plan_drafting_group_creation(detached,
        ProjectId("action.group.bad"), view, [instance_id], "Invalid")
    @test_throws SemanticValidationError plan_drafting_selection_set_creation(detached,
        ProjectId("action.selection.bad"), view, [instance_id], "Invalid")
    @test_throws SemanticValidationError plan_drafting_block_deletion(project, ProjectId("action.inuse"), view, block.identity.id)
    @test_throws SemanticValidationError plan_drafting_block_rename(project, ProjectId("action.blank"), view, block.identity.id, " ")
    @test_throws SemanticValidationError plan_drafting_block_rename(project, ProjectId("action.same"), view, block.identity.id, "Original")
    @test_throws SemanticValidationError plan_drafting_block_rename(project, ProjectId("action.badview"), layer, block.identity.id, "New")
    exploded = replay_commands(renamed, plan_drafting_block_explosion(renamed, ProjectId("action.explode"), view,
        [ProjectId("action.block.instance")]).commands)
    removal = plan_drafting_block_deletion(exploded, ProjectId("action.remove"), view, block.identity.id)
    removed = replay_commands(exploded, removal.commands)
    @test isempty(removed.drawings.blocks)
    @test length(removed.drawings.entities) == 1
    @test only(removed.drawings.entities).container == view
    @test project_physics_hash(removed) == project_physics_hash(project)
    @test replay_commands(removed, inverse_commands(exploded, removal.commands)).drawings == exploded.drawings
end
end
