# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingLayerTests
using AIMORAProject
using Dates
using UUIDs
using Test

@testset "public layer edits preserve exact geometry and electrical state" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.layer.editing"), "Original layer editing fixture", licence)
    namespace = NamespaceId("org.aimora.layers")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.layers")), "Layer Editing",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views).identity.id
    default_layer = only(base.drawings.layers).identity.id
    anchor = DrawingCoordinate(parse_exact_decimal("0.1000000000000000000000000000000001"),
        parse_exact_decimal("-2.5"))
    finish = DrawingCoordinate(parse_exact_decimal("12.75"), parse_exact_decimal("3"))
    records = CanonicalDrawingRecord[
        DrawingEntity(ObjectIdentity(ProjectId("drawing.layer.line")), view, default_layer,
            ProjectId("entity.line"), [anchor, finish], source),
        DrawingRoute(ObjectIdentity(ProjectId("drawing.layer.route")), view, default_layer,
            [finish, anchor], source),
        DrawingLabel(ObjectIdentity(ProjectId("drawing.layer.label")), view, default_layer,
            anchor, "Feeder A", source),
    ]
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.layers");
        additions = records).commands)
    original_hash = project_resolved_hash(project)
    creation = plan_drafting_layer_creation(project, ProjectId("action.create.layer"), view,
        "  Annotations  "; visible = false, printable = false)
    layered = replay_commands(project, creation.commands)
    target = ProjectId("action.create.layer.layer")
    layer = drawing_record(layered.drawings, target)
    @test layer.name == "Annotations"
    @test !layer.visible && !layer.printable
    @test length(layered.drawings.layers) == 2
    @test project_physics_hash(layered) == project_physics_hash(project)
    @test replay_commands(layered, inverse_commands(project, creation.commands)).drawings == project.drawings

    selection = [record.identity.id for record in records]
    assignment = plan_drafting_layer_assignment(layered, ProjectId("action.assign.layer"), view, selection, target)
    assigned = replay_commands(layered, assignment.commands)
    @test length(assignment.commands) == 3
    @test project_physics_hash(assigned) == project_physics_hash(project)
    for original in records
        changed = drawing_record(assigned.drawings, original.identity.id)
        @test changed.layer == target
        @test changed.identity == original.identity
        @test changed.provenance == original.provenance
        @test changed.style == original.style
        if original isa DrawingLabel
            @test changed.anchor == original.anchor
            @test changed.text == original.text
            @test changed.view == original.view
        else
            @test changed.points == original.points
            @test typeof(changed) == typeof(original)
        end
    end
    @test replay_commands(assigned, inverse_commands(layered, assignment.commands)).drawings == layered.drawings
    @test replay_commands(layered, plan_drafting_layer_assignment(layered,
        ProjectId("action.assign.layer"), view, reverse(selection), target).commands).drawings == assigned.drawings
    partial = replay_commands(layered, plan_drafting_layer_assignment(layered,
        ProjectId("action.assign.single"), view, selection[1:1], target).commands)
    @test length(plan_drafting_layer_assignment(partial, ProjectId("action.assign.remaining"),
        view, selection, target).commands) == 2

    update = plan_drafting_layer_update(assigned, ProjectId("action.update.layer"), view, target,
        "Notes"; visible = true, printable = true)
    updated = replay_commands(assigned, update.commands)
    changed_layer = drawing_record(updated.drawings, target)
    @test changed_layer.name == "Notes"
    @test changed_layer.visible && changed_layer.printable
    @test changed_layer.identity == layer.identity
    @test changed_layer.document == layer.document
    @test changed_layer.provenance == layer.provenance
    @test project_physics_hash(updated) == project_physics_hash(project)
    @test replay_commands(updated, inverse_commands(assigned, update.commands)).drawings == assigned.drawings

    for invalid in ("", "  ", repeat("a", 1025), "annotations", " ANNOTATIONS ")
        @test_throws SemanticValidationError plan_drafting_layer_creation(layered,
            ProjectId("action.invalid.layer.name"), view, invalid)
    end
    for invalid in (ProjectId[], [selection[1], selection[1]], [view])
        @test_throws SemanticValidationError plan_drafting_layer_assignment(layered,
            ProjectId("action.invalid.layer.selection"), view, invalid, target)
    end
    @test_throws SemanticValidationError plan_drafting_layer_assignment(assigned,
        ProjectId("action.unchanged.layer"), view, selection, target)
    @test_throws SemanticValidationError plan_drafting_layer_assignment(layered,
        ProjectId("action.invalid.layer.target"), view, selection, view)
    @test_throws SemanticValidationError plan_drafting_layer_update(layered,
        ProjectId("action.duplicate.layer.name"), view, target,
        only(project.drawings.layers).name; visible = true, printable = true)
    @test_throws SemanticValidationError plan_drafting_layer_creation(project,
        ProjectId("action.invalid.layer.view"), default_layer, "Invalid view")
    @test project_resolved_hash(project) == original_hash
    deletion = plan_drafting_layer_deletion(layered, ProjectId("action.delete.layer"), view, target)
    deleted = replay_commands(layered, deletion.commands)
    @test deleted.drawings == project.drawings
    @test project_physics_hash(deleted) == project_physics_hash(project)
    @test replay_commands(deleted, inverse_commands(layered, deletion.commands)).drawings == layered.drawings
    @test_throws SemanticValidationError plan_drafting_layer_deletion(project,
        ProjectId("action.delete.last.layer"), view, default_layer)
    @test_throws SemanticValidationError plan_drafting_layer_deletion(assigned,
        ProjectId("action.delete.occupied.layer"), view, target)
    @test_throws SemanticValidationError plan_drafting_layer_deletion(layered,
        ProjectId("action.delete.invalid.layer"), view, view)
end
end
