module DraftingBlockClipboardTests
using AIMORAProject, Dates, UUIDs, Test
@testset "Portable nested block definition closure" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.clipboard.blocks"), "Original block transfer fixture", licence)
    namespace = NamespaceId("org.aimora.blocktransfer")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    function fresh(id)
        return new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId(id)), "Block Transfer",
            namespace, v"1.0.0", DateTime(2026,1,1), source), registry)
    end
    point(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    project = fresh("project.source")
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer, ProjectId("entity.line"),
        [point("0.1000000000000000000000000000000001", "0"), point("3", "4")], source)
    project = replay_commands(project, plan_drafting_edit(project, ProjectId("action.seed"); additions = [line]).commands)
    project = replay_commands(project, plan_drafting_block_creation(project, ProjectId("action.inner"), view,
        [line.identity.id], "Inner", point("0", "0")).commands)
    project = replay_commands(project, plan_drafting_block_creation(project, ProjectId("action.outer"), view,
        [ProjectId("action.inner.instance")], "Outer", point("0", "0")).commands)
    clipboard = capture_drafting_clipboard(project, view, [ProjectId("action.outer.instance")], point("0", "0"))
    @test length(clipboard.blocks) == 2
    @test length(clipboard.records) == 3
    payload = drafting_clipboard_payload(clipboard)
    @test payload["version"] == 2
    restored = drafting_clipboard_from_payload(payload)
    @test restored.records == clipboard.records
    @test restored.blocks == clipboard.blocks
    @test drafting_clipboard_payload(restored) == payload
    target = fresh("project.destination")
    target_view = only(target.drawings.views).identity.id
    plan = plan_drafting_paste(target, ProjectId("action.paste"), target_view, restored, point("10", "-5"))
    pasted = replay_commands(target, plan.commands)
    @test length(pasted.drawings.blocks) == 2
    instance = only(filter(record -> record.container == target_view, collect(pasted.drawings.entities)))
    expanded = only(expand_drafting_block(pasted, instance))
    @test expanded.points[1] == point("10.1000000000000000000000000000000001", "-5")
    @test expanded.points[2] == point("13", "-1")
    @test project_physics_hash(pasted) == project_physics_hash(target)
    @test replay_commands(pasted, inverse_commands(target, plan.commands)).drawings == target.drawings
    repeated = replay_commands(pasted, plan_drafting_paste(pasted, ProjectId("action.repeat"), target_view, restored, point("20", "-5")).commands)
    @test length(repeated.drawings.blocks) == 4
    @test length(unique(lowercase(block.name) for block in repeated.drawings.blocks)) == 4
    invalid = deepcopy(payload)
    empty!(invalid["fragment"]["blocks"])
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    invalid = deepcopy(payload)
    invalid["version"] = 1
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    invalid = deepcopy(payload)
    pop!(invalid["fragment"]["entities"])
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    @test_throws SemanticValidationError capture_drafting_clipboard(target, target_view, ProjectId[], point("0", "0"))
end
end
