# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingCurveTests

using AIMORAProject
using Dates
using Test

@testset "three-point drafting arcs preserve exact editable geometry" begin
    base = include(joinpath(pkgdir(AIMORAProject), "examples", "transactional_project.jl"))
    source = base.provenance.source
    document_id = ProjectId("drawing.document.curves")
    view_id = ProjectId("drawing.view.curves")
    layer_id = ProjectId("drawing.layer.curves")
    document = DrawingDocument(ObjectIdentity(document_id), "Curve drawing", [view_id], ProjectId[], source)
    view = DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source)
    layer = DrawingLayer(ObjectIdentity(layer_id), document_id, "Drafting", source)
    project = replay_commands(base.project, ProjectCommand[
        ProjectCommand(ProjectId("command.curve.record$index"), AddDrawingRecordPatch(record))
        for (index, record) in enumerate((document, view, layer))
    ])
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    start = point("0", "0")
    through = point("1", "1")
    finish = point("2", "0")
    identity = ObjectIdentity(ProjectId("drawing.arc"))
    action = ProjectId("action.draw.arc")
    plan = plan_drafting_arc(project, action, identity, view_id, layer_id, start, through, finish, source)
    provenance = RevisionProvenance(action, DateTime(2026, 9, 5), source)
    revision = initial_revision(project, base.source_hash, project_resolved_hash(project), provenance)
    transaction = begin_project_transaction(revision)
    apply_drafting_edit!(transaction, plan)
    committed = commit!(transaction, revision, revision.source_hash,
        project_resolved_hash(transaction.working), provenance)
    arc = drawing_record(committed.project.drawings, identity.id)
    @test arc.kind == ProjectId("entity.arc")
    @test collect(arc.points) == [start, through, finish]
    @test arc.layer == layer_id
    @test arc.container == view_id
    @test project_physics_hash(committed.project) == project_physics_hash(project)
    @test isempty(project.drawings.entities)
    mktempdir() do root
        path = joinpath(root, "arc.aimora.yaml")
        @test !isnothing(save_project(path, committed.project).value)
        reopened = open_project(path)
        @test !isnothing(reopened.value)
        @test drawing_record(reopened.value.project.drawings, identity.id) == arc
    end
    for middle in (start, finish, point("1", "0"))
        @test_throws SemanticValidationError plan_drafting_arc(project, action, identity,
            view_id, layer_id, start, middle, finish, source)
    end
    precise_finish = point("2", "2.0000000000000000000000000000000001")
    precise = plan_drafting_arc(project, action, identity, view_id, layer_id,
        start, through, precise_finish, source)
    @test precise.changed_owners == plan.changed_owners
    reversed = plan_drafting_arc(project, action, identity, view_id, layer_id,
        finish, through, start, source)
    @test reversed.changed_owners == plan.changed_owners
    samples = drawing_arc_display_points(start, through, finish)
    @test first(samples) == [0.0, 0.0]
    @test last(samples) == [2.0, 0.0]
    @test [1.0, 1.0] in samples
    @test length(samples) <= 131
    @test all(sample -> all(isfinite, sample), samples)
    @test all(sample -> abs(hypot(sample[1] - 1, sample[2]) - 1) < 1e-12, samples)
    @test all(sample -> sample[2] >= -1e-12, samples)
    reverse_samples = drawing_arc_display_points(finish, through, start)
    @test first(reverse_samples) == last(samples)
    @test last(reverse_samples) == first(samples)
    @test all(sample -> sample[2] >= -1e-12, reverse_samples)
    @test_throws SemanticValidationError drawing_arc_display_points(start, start, finish)
    @test_throws SemanticValidationError drawing_arc_display_points(start, through, finish; segments_per_circle = 0)

    pivot = point("0", "0")
    scaled_plan = plan_drafting_scale(committed.project, ProjectId("action.arc.scale"),
        [identity.id], pivot, parse_exact_decimal("2"))
    scaled_project = replay_commands(committed.project, scaled_plan.commands)
    scaled_arc = drawing_record(scaled_project.drawings, identity.id)
    @test collect(scaled_arc.points) == [point("0", "0"), point("2", "2"), point("4", "0")]
    @test scaled_arc.identity == arc.identity
    @test scaled_arc.layer == arc.layer
    @test scaled_arc.container == arc.container
    @test scaled_arc.style == arc.style
    @test project_physics_hash(scaled_project) == project_physics_hash(committed.project)
    @test_throws SemanticValidationError plan_drafting_scale(committed.project,
        ProjectId("action.arc.axis_scale"), [identity.id], pivot,
        (parse_exact_decimal("2"), parse_exact_decimal("1")))
    @test drawing_record(committed.project.drawings, identity.id) == arc

    ellipse_identity = ObjectIdentity(ProjectId("drawing.ellipse.editable"))
    ellipse_plan = plan_drafting_ellipse(committed.project, ProjectId("action.ellipse.add"),
        ellipse_identity, view_id, layer_id, point("-2", "-1"), point("2", "1"), source)
    ellipse_project = replay_commands(committed.project, ellipse_plan.commands)
    ellipse_scale = plan_drafting_scale(ellipse_project, ProjectId("action.ellipse.axis_scale"),
        [ellipse_identity.id], pivot, (parse_exact_decimal("1.5"), parse_exact_decimal("2.5")))
    resized_project = replay_commands(ellipse_project, ellipse_scale.commands)
    resized_ellipse = drawing_record(resized_project.drawings, ellipse_identity.id)
    @test collect(resized_ellipse.points) == [point("-3", "-2.5"), point("3", "2.5")]
    @test drawing_record(resized_project.drawings, identity.id) == arc
    @test project_physics_hash(resized_project) == project_physics_hash(ellipse_project)
    @test_throws SemanticValidationError plan_drafting_scale(ellipse_project,
        ProjectId("action.curves.atomic_axis_scale"), [ellipse_identity.id, identity.id], pivot,
        (parse_exact_decimal("2"), parse_exact_decimal("1")))
    @test drawing_record(ellipse_project.drawings, identity.id) == arc
    @test collect(drawing_record(ellipse_project.drawings, ellipse_identity.id).points) ==
          [point("-2", "-1"), point("2", "1")]
    mktempdir() do root
        path = joinpath(root, "resized-curves.aimora.yaml")
        @test !isnothing(save_project(path, resized_project).value)
        reopened = open_project(path)
        @test !isnothing(reopened.value)
        @test drawing_record(reopened.value.project.drawings, ellipse_identity.id) == resized_ellipse
        @test project_physics_hash(reopened.value.project) == project_physics_hash(ellipse_project)
    end
end

@testset "independent line endpoint editing preserves exact owners and rejects degeneracy" begin
    base = include(joinpath(pkgdir(AIMORAProject), "examples", "transactional_project.jl"))
    source = base.provenance.source
    document_id = ProjectId("drawing.document.endpoint_edit")
    view_id = ProjectId("drawing.view.endpoint_edit")
    layer_id = ProjectId("drawing.layer.endpoint_edit")
    document = DrawingDocument(ObjectIdentity(document_id), "Endpoint drawing", [view_id], ProjectId[], source)
    view = DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source)
    layer = DrawingLayer(ObjectIdentity(layer_id), document_id, "Drafting", source)
    project = replay_commands(base.project, ProjectCommand[
        ProjectCommand(ProjectId("command.endpoint.record$index"), AddDrawingRecordPatch(record))
        for (index, record) in enumerate((document, view, layer))
    ])
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    line_id = ProjectId("drawing.line.endpoint_edit")
    line = DrawingEntity(ObjectIdentity(line_id), view_id, layer_id, ProjectId("entity.line"),
        [point("0", "0"), point("10", "0")], source)
    added = plan_drafting_edit(project, ProjectId("action.endpoint.add"); additions = [line])
    project = replay_commands(project, added.commands)
    action = ProjectId("action.endpoint.reshape")
    plan = plan_drafting_line_endpoint(project, action, view_id, [line_id], 2, point("15", "5"))
    reshaped = replay_commands(project, plan.commands)
    result = drawing_record(reshaped.drawings, line_id)
    @test collect(result.points) == [point("0", "0"), point("15", "5")]
    @test result.identity == line.identity
    @test result.layer == line.layer
    @test result.container == line.container
    @test result.style == line.style
    @test result.provenance == line.provenance
    @test project_physics_hash(reshaped) == project_physics_hash(project)
    for index in (0, 3, -1, typemax(Int))
        @test_throws SemanticValidationError plan_drafting_line_endpoint(project, action,
            view_id, [line_id], index, point("15", "5"))
    end
    for destination in (point("0", "0"), point("10", "0"))
        @test_throws SemanticValidationError plan_drafting_line_endpoint(project, action,
            view_id, [line_id], 2, destination)
    end
    @test_throws SemanticValidationError plan_drafting_line_endpoint(project, action,
        document_id, [line_id], 2, point("15", "5"))
    @test_throws SemanticValidationError plan_drafting_line_endpoint(project, action,
        view_id, [line_id, line_id], 2, point("15", "5"))
    @test_throws SemanticValidationError plan_drafting_line_endpoint(project, action,
        view_id, ProjectId[], 2, point("15", "5"))
    @test drawing_record(project.drawings, line_id) == line
end

end # module DraftingCurveTests
