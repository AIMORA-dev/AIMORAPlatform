# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingAppearanceTests
using AIMORAProject, Dates, UUIDs, Test

@testset "drafting appearance preserves geometry, other properties, and physical identity" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.appearance"), "Original drawing appearance fixture", licence)
    namespace = NamespaceId("org.aimora.appearance")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("7d2043cf-76eb-4f9a-91a4-92aad8c35414"), licence, source)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.appearance")), "Appearance",
        namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    base = new_drawing_project(metadata, registry)
    view = only(base.drawings.views)
    layer = only(base.drawings.layers).identity.id
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    points = [coordinate("0.1000000000000000000000000000000001", "0"), coordinate("10", "5")]
    original_style = DrawingStyle(ObjectIdentity(ProjectId("style.original")), view.document,
        "Preserved width", DrawingLineStyle,
        [DrawingStyleProperty(ProjectId("property.lineweight"), parse_exact_decimal("0.35"))], source)
    records = CanonicalDrawingRecord[
        DrawingEntity(ObjectIdentity(ProjectId("drawing.line")), view.identity.id, layer,
            ProjectId("entity.line"), points, source; style = original_style.identity.id),
        DrawingRoute(ObjectIdentity(ProjectId("drawing.route")), view.identity.id, layer, points, source),
        DrawingLabel(ObjectIdentity(ProjectId("drawing.label")), view.identity.id, layer, first(points), "Feeder", source),
    ]
    project = replay_commands(base, plan_drafting_edit(base, ProjectId("action.seed.appearance");
        additions = CanonicalDrawingRecord[original_style, records...], allow_style_changes = true).commands)
    ids = [record.identity.id for record in records]
    paragraph_plan = plan_drafting_appearance(project, ProjectId("action.paragraph.width"),
        view.identity.id, [last(ids)]; paragraph_width = parse_exact_decimal("80"))
    @test_throws SemanticValidationError plan_drafting_appearance(project,
        ProjectId("action.geometry.paragraph.width"), view.identity.id, [first(ids)];
        paragraph_width = parse_exact_decimal("80"))
    paragraph_project = replay_commands(project, paragraph_plan.commands)
    paragraph_label = drawing_record(paragraph_project.drawings, last(ids))
    paragraph_style = drawing_record(paragraph_project.drawings, paragraph_label.style)
    @test only(paragraph_style.properties).value == parse_exact_decimal("80")
    @test paragraph_label.text == last(records).text
    @test paragraph_label.anchor == last(records).anchor
    @test project_physics_hash(paragraph_project) == project_physics_hash(project)
    @test replay_commands(paragraph_project, inverse_commands(project, paragraph_plan.commands)).drawings == project.drawings
    for invalid_width in ("-1", "1001")
        @test_throws SemanticValidationError plan_drafting_appearance(project,
            ProjectId("action.invalid.paragraph.width"), view.identity.id, [last(ids)];
            paragraph_width = parse_exact_decimal(invalid_width))
    end
    plan = plan_drafting_appearance(project, ProjectId("action.appearance"), view.identity.id, ids, "#ABCDEF", "dash")
    updated = replay_commands(project, plan.commands)
    @test project_physics_hash(updated) == project_physics_hash(project)
    @test length(updated.drawings.styles) == 3
    for original in records
        changed = drawing_record(updated.drawings, original.identity.id)
        @test changed.layer == original.layer
        @test changed.identity == original.identity
        @test changed.provenance == original.provenance
        @test original isa DrawingLabel ? changed.anchor == original.anchor && changed.text == original.text : changed.points == original.points
        style = drawing_record(updated.drawings, changed.style)
        properties = Dict(property.name.value => property.value for property in style.properties)
        @test properties["property.color"] == "#abcdef"
        @test properties["property.line_pattern"] == "dash"
        if original isa DrawingEntity
            @test properties["property.lineweight"] == parse_exact_decimal("0.35")
        end
    end
    @test replay_commands(updated, inverse_commands(project, plan.commands)).drawings == project.drawings
    @test replay_commands(project, plan_drafting_appearance(project, ProjectId("action.appearance"),
        view.identity.id, reverse(ids), "#abcdef", "dash").commands).drawings == updated.drawings
    group = DrawingGroup(ObjectIdentity(ProjectId("group.appearance")), view.identity.id,
        "Appearance members", ids, source)
    grouped = replay_commands(project, plan_drafting_edit(project, ProjectId("action.group.appearance");
        additions = CanonicalDrawingRecord[group], allow_group_changes = true).commands)
    group_action = ProjectId("action.group.member.appearance")
    group_plan = plan_drafting_appearance(grouped, group_action, view.identity.id,
        [group.identity.id], "#abcdef", "dash")
    group_updated = replay_commands(grouped, group_plan.commands)
    @test drawing_record(group_updated.drawings, group.identity.id) == group
    @test project_physics_hash(group_updated) == project_physics_hash(grouped)
    @test replay_commands(group_updated, inverse_commands(grouped, group_plan.commands)).drawings == grouped.drawings
    for selection in (ids, [group.identity.id; ids], [reverse(ids); group.identity.id])
        direct = plan_drafting_appearance(grouped, group_action, view.identity.id,
            selection, "#abcdef", "dash")
        @test replay_commands(grouped, direct.commands).drawings == group_updated.drawings
    end
    @test_throws SemanticValidationError plan_drafting_appearance(grouped,
        ProjectId("action.group.invalid.typography"), view.identity.id, [group.identity.id]; font_bold = true)
    @test_throws SemanticValidationError plan_drafting_appearance(group_updated,
        ProjectId("action.group.noop.appearance"), view.identity.id, [group.identity.id], "#abcdef", "dash")
    @test drawing_record(grouped.drawings, group.identity.id) == group
    @test_throws SemanticValidationError plan_drafting_appearance(updated, ProjectId("action.noop"), view.identity.id, ids, "#abcdef", "dash")
    for color in ("red", "#fff", "#ffffff00", "#gg0000")
        @test_throws SemanticValidationError plan_drafting_appearance(project, ProjectId("action.bad.color"), view.identity.id, ids, color, "solid")
    end
    @test_throws SemanticValidationError plan_drafting_appearance(project, ProjectId("action.bad.pattern"), view.identity.id, ids, "#000000", "unknown")
    @test_throws SemanticValidationError plan_drafting_appearance(project, ProjectId("action.bad.selection"), view.identity.id, [first(ids), first(ids)], "#000000", "solid")
    exact_width = parse_exact_decimal("0.3500000000000000000000000000000001")
    exact_plot_width = parse_exact_decimal("0.7000000000000000000000000000000001")
    width_plan = plan_drafting_appearance(updated, ProjectId("action.stroke.width"), view.identity.id,
        ids, "#abcdef", "dash"; width = exact_width, plot_width = exact_plot_width)
    widened = replay_commands(updated, width_plan.commands)
    for id in ids
        record = drawing_record(widened.drawings, id)
        style = drawing_record(widened.drawings, record.style)
        @test only(property.value for property in style.properties if property.name == ProjectId("property.stroke_width")) == exact_width
        @test only(property.value for property in style.properties if property.name == ProjectId("property.plot_lineweight")) == exact_plot_width
    end
    recolored = replay_commands(widened, plan_drafting_appearance(widened, ProjectId("action.recolor.width"),
        view.identity.id, ids, "#112233", "solid").commands)
    for id in ids
        style = drawing_record(recolored.drawings, drawing_record(recolored.drawings, id).style)
        @test only(property.value for property in style.properties if property.name == ProjectId("property.stroke_width")) == exact_width
        @test only(property.value for property in style.properties if property.name == ProjectId("property.plot_lineweight")) == exact_plot_width
    end
    @test project_physics_hash(widened) == project_physics_hash(project)
    @test replay_commands(widened, inverse_commands(updated, width_plan.commands)).drawings == updated.drawings
    block = DrawingBlockDefinition(ObjectIdentity(ProjectId("block.appearance")), view.document,
        "Appearance block", coordinate("0", "0"), source)
    member = DrawingEntity(ObjectIdentity(ProjectId("block.member.appearance")), block.identity.id,
        layer, ProjectId("entity.line"), points, source; style = original_style.identity.id)
    block_project = replay_commands(project, plan_drafting_edit(project,
        ProjectId("action.seed.block.appearance");
        additions = CanonicalDrawingRecord[block, member],
        allow_block_changes = true).commands)
    block_plan = plan_drafting_appearance(block_project, ProjectId("action.block.appearance"),
        view.identity.id, [member.identity.id], "#334455", "dot")
    edited_block = replay_commands(block_project, block_plan.commands)
    edited_member = drawing_record(edited_block.drawings, member.identity.id)
    @test edited_member.identity == member.identity
    @test project_physics_hash(edited_block) == project_physics_hash(block_project)
    @test only(property.value for property in drawing_record(edited_block.drawings,
        edited_member.style).properties if property.name == ProjectId("property.color")) == "#334455"
    @test replay_commands(edited_block, inverse_commands(block_project, block_plan.commands)).drawings ==
        block_project.drawings
    for invalid in ("0", "-1", "1001")
        @test_throws SemanticValidationError plan_drafting_appearance(project, ProjectId("action.bad.width"),
            view.identity.id, ids, "#000000", "solid"; width = parse_exact_decimal(invalid))
        @test_throws SemanticValidationError plan_drafting_appearance(project, ProjectId("action.bad.plot.width"),
            view.identity.id, ids, "#000000", "solid"; plot_width = parse_exact_decimal(invalid))
    end
    label_id = records[3].identity.id
    font_size = parse_exact_decimal("12.5000000000000000000000000000000001")
    typography_plan = plan_drafting_appearance(widened, ProjectId("action.typography"), view.identity.id,
        [label_id]; font_family = "Noto Sans", font_point_size = font_size, font_bold = true, font_italic = true)
    styled = replay_commands(widened, typography_plan.commands)
    function properties_for(drawing, id)
        style = drawing_record(drawing.drawings, drawing_record(drawing.drawings, id).style)
        return Dict(property.name.value => property.value for property in style.properties)
    end
    typography = properties_for(styled, label_id)
    @test typography["property.font_family"] == "Noto Sans"
    @test typography["property.font_point_size"] == font_size
    @test typography["property.font_bold"] === true
    @test typography["property.font_italic"] === true
    @test typography["property.color"] == "#abcdef"
    @test typography["property.line_pattern"] == "dash"
    @test typography["property.stroke_width"] == exact_width
    @test drawing_record(styled.drawings, label_id).anchor == records[3].anchor
    @test drawing_record(styled.drawings, label_id).text == records[3].text
    @test project_physics_hash(styled) == project_physics_hash(widened)
    @test replay_commands(styled, inverse_commands(widened, typography_plan.commands)).drawings == widened.drawings
    regular = replay_commands(styled, plan_drafting_appearance(styled, ProjectId("action.font.regular"),
        view.identity.id, [label_id]; font_bold = false).commands)
    expected = copy(typography)
    expected["property.font_bold"] = false
    @test properties_for(regular, label_id) == expected
    @test_throws SemanticValidationError plan_drafting_appearance(regular, ProjectId("action.font.noop"),
        view.identity.id, [label_id]; font_bold = false)
    @test_throws SemanticValidationError plan_drafting_appearance(styled, ProjectId("action.empty.appearance"),
        view.identity.id, [label_id])
    @test_throws SemanticValidationError plan_drafting_appearance(styled, ProjectId("action.mixed.typography"),
        view.identity.id, ids; font_bold = true)
    for invalid in ("", "  ", "Sans\nSerif", "Bad\0Font", repeat("x", 257))
        @test_throws SemanticValidationError plan_drafting_appearance(styled, ProjectId("action.bad.family"),
            view.identity.id, [label_id]; font_family = invalid)
    end
    for invalid in ("0", "-1", "1001")
        @test_throws SemanticValidationError plan_drafting_appearance(styled, ProjectId("action.bad.fontsize"),
            view.identity.id, [label_id]; font_point_size = parse_exact_decimal(invalid))
    end
    blocked = replay_commands(styled, plan_drafting_block_creation(styled, ProjectId("action.text.block"),
        view.identity.id, [label_id], "Styled annotation", coordinate("0", "0")).commands)
    shared_plan = plan_drafting_appearance(blocked, ProjectId("action.shared.font"), view.identity.id,
        [label_id]; font_family = "Noto Serif")
    shared = replay_commands(blocked, shared_plan.commands)
    @test properties_for(shared, label_id)["property.font_family"] == "Noto Serif"
    @test properties_for(shared, label_id)["property.font_point_size"] == font_size
    @test project_physics_hash(shared) == project_physics_hash(blocked)
    @test replay_commands(shared, inverse_commands(blocked, shared_plan.commands)).drawings == blocked.drawings
end
end
