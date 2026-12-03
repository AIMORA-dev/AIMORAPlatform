# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLinkTests
using AIMORAProject, Dates, UUIDs, Test

@testset "external drawing links own identity without changing topology" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.drawing.link"), "Original link fixture", licence)
    namespace = NamespaceId("org.aimora.link")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("29ff93d1-f222-4f05-8e64-78ddbc78519b"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.drawing.link")), "Drawing Links",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.linked.line")), view, layer,
        ProjectId("entity.line"), [coordinate("0", "0"), coordinate("10", "0")], source)
    project = replay_commands(base,
        plan_drafting_edit(base, ProjectId("action.seed.link"); additions = [line]).commands)
    first_target = "https://example.org/drawings/motor-1"
    added = plan_drafting_link_update(project, ProjectId("action.link.add"), view,
        [line.identity.id], first_target)
    linked = replay_commands(project, added.commands)
    @test length(linked.drawings.links) == 1
    @test only(linked.drawings.links).target == first_target
    @test only(linked.drawings.links).owner == line.identity.id
    @test drawing_record(linked.drawings, line.identity.id) == line
    @test project_physics_hash(linked) == project_physics_hash(project)
    @test replay_commands(linked, inverse_commands(project, added.commands)).drawings ==
        project.drawings
    clipboard = capture_drafting_clipboard(linked, view, [line.identity.id], coordinate("0", "0"))
    payload = drafting_clipboard_payload(clipboard)
    @test payload["version"] == 3
    decoded = drafting_clipboard_from_payload(payload)
    @test only(decoded.links).target == first_target
    pasted_plan = plan_drafting_paste(linked, ProjectId("action.link.paste"), view, decoded,
        coordinate("20", "0"))
    pasted = replay_commands(linked, pasted_plan.commands)
    @test length(pasted.drawings.links) == 2
    copied_link = only(link for link in pasted.drawings.links if link.owner != line.identity.id)
    @test copied_link.target == first_target
    @test drawing_record(pasted.drawings, copied_link.owner) isa DrawingEntity
    @test project_physics_hash(pasted) == project_physics_hash(linked)
    @test replay_commands(pasted, inverse_commands(linked, pasted_plan.commands)).drawings ==
        linked.drawings
    malformed = deepcopy(payload)
    malformed["version"] = 2
    @test_throws ArgumentError drafting_clipboard_from_payload(malformed)
    replacement = plan_drafting_link_update(linked, ProjectId("action.link.edit"), view,
        [line.identity.id], "https://example.org/drawings/motor-2")
    updated = replay_commands(linked, replacement.commands)
    @test only(updated.drawings.links).identity == only(linked.drawings.links).identity
    @test only(updated.drawings.links).target == "https://example.org/drawings/motor-2"
    detached = plan_drafting_link_update(updated, ProjectId("action.link.remove"), view,
        [line.identity.id], nothing)
    @test isempty(replay_commands(updated, detached.commands).drawings.links)
    for invalid in ("http://example.org", "https://user@example.org/path", "https://",
        "https://example.org/has space", "javascript:alert(1)")
        @test_throws SemanticValidationError plan_drafting_link_update(project,
            ProjectId("action.link.invalid"), view, [line.identity.id], invalid)
    end
    @test_throws SemanticValidationError plan_drafting_link_update(linked,
        ProjectId("action.link.duplicate"), view, [line.identity.id], first_target)
    @test_throws SemanticValidationError plan_drafting_link_update(project,
        ProjectId("action.link.selection"), view, ProjectId[], first_target)
    @test_throws SemanticValidationError plan_drafting_link_update(project,
        ProjectId("action.link.view"), layer, [line.identity.id], first_target)

    blocked = replay_commands(project, plan_drafting_block_creation(project,
        ProjectId("action.link.block.create"), view, [line.identity.id], "Linked assembly",
        coordinate("0", "0")).commands)
    definition = only(blocked.drawings.blocks)
    member = only(entity for entity in blocked.drawings.entities if
        entity.container == definition.identity.id)
    member_link = plan_drafting_link_update(blocked, ProjectId("action.link.member.add"), view,
        [member.identity.id], first_target)
    member_linked = replay_commands(blocked, member_link.commands)
    @test only(member_linked.drawings.links).owner == member.identity.id
    @test project_physics_hash(member_linked) == project_physics_hash(blocked)
    @test replay_commands(member_linked,
        inverse_commands(blocked, member_link.commands)).drawings == blocked.drawings
    @test only(member_linked.drawings.blocks) == definition
    @test_throws SemanticValidationError plan_drafting_link_update(member_linked,
        ProjectId("action.link.member.duplicate"), view, [member.identity.id], first_target)
    detached_member = plan_drafting_link_update(member_linked,
        ProjectId("action.link.member.remove"), view, [member.identity.id], nothing)
    @test isempty(replay_commands(member_linked, detached_member.commands).drawings.links)
end
end
