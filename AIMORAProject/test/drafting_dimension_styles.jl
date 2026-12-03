# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingDimensionStyleTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Dimension typography shares one reversible drawing-only edit" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.dimension.styles"),
        "Original dimension typography fixture", licence)
    namespace = NamespaceId("org.aimora.dimension.styles")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("354d8ac7-2a02-4f02-9f4d-a32fc79bc14b"), licence, source)])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.dimension.styles")),
        "Dimension styles", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(project.drawings.views).identity.id
    layer = only(project.drawings.layers).identity.id
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = point("0", "0")
    dimensions = DrawingEntity[]
    for kind in ("dimension", "radius_dimension", "diameter_dimension", "angle_dimension")
        points = kind in ("dimension", "angle_dimension") ?
            [origin, point("3", "0"), point("0", "4")] : [origin, point("3", "4")]
        push!(dimensions, DrawingEntity(ObjectIdentity(ProjectId("drawing." * kind)),
            view, layer, ProjectId("entity." * kind), points, source))
    end
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.note")), view, layer,
        point("5", "6"), "Dimension note", source)
    line = DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view, layer,
        ProjectId("entity.line"), [origin, point("1", "1")], source)
    records = CanonicalDrawingRecord[dimensions..., label, line]
    project = replay_commands(project,
        plan_drafting_edit(project, ProjectId("action.seed"); additions = records).commands)
    selection = [dimension.identity.id for dimension in dimensions]
    push!(selection, label.identity.id)
    plan = plan_drafting_appearance(project, ProjectId("action.dimension.typography"),
        view, selection; font_point_size = parse_exact_decimal("22"), font_bold = true)
    styled = replay_commands(project, plan.commands)
    @test length(styled.drawings.styles) == 2
    for original in dimensions
        updated = drawing_record(styled.drawings, original.identity.id)
        @test updated.identity == original.identity && updated.points == original.points
        style = drawing_record(styled.drawings, updated.style)
        @test style.kind == DrawingDimensionStyle
        properties = Dict(property.name.value => property.value for property in style.properties)
        @test properties["property.font_point_size"] == parse_exact_decimal("22")
        @test properties["property.font_bold"] === true
    end
    @test drawing_record(styled.drawings,
        drawing_record(styled.drawings, label.identity.id).style).kind == DrawingTextStyle
    @test drawing_record(styled.drawings, line.identity.id) == line
    @test project_physics_hash(styled) == project_physics_hash(project)
    @test replay_commands(styled, inverse_commands(project, plan.commands)).drawings == project.drawings
    @test_throws SemanticValidationError plan_drafting_appearance(project,
        ProjectId("action.non_text.typography"), view, [line.identity.id, first(selection)];
        font_bold = true)
end
end
