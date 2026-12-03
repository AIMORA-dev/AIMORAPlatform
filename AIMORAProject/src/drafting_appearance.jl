# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_appearance

"""Patch drafting appearance while preserving unspecified properties, geometry, and topology."""
function plan_drafting_appearance(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, color::Union{Nothing,AbstractString} = nothing,
    pattern::Union{Nothing,AbstractString} = nothing; width::Union{Nothing,ExactDecimal} = nothing,
    plot_width::Union{Nothing,ExactDecimal} = nothing,
    font_family::Union{Nothing,AbstractString} = nothing,
    font_point_size::Union{Nothing,ExactDecimal} = nothing,
    font_bold::Union{Nothing,Bool} = nothing, font_italic::Union{Nothing,Bool} = nothing,
    paragraph_width::Union{Nothing,ExactDecimal} = nothing)
    if !isnothing(paragraph_width)
        paragraph_width.coefficient >= 0 &&
            !isless(exact_rational(parse_exact_decimal("1000")), exact_rational(paragraph_width)) ||
            _semantic_fail(:invalid_drawing_paragraph_width, "Paragraph width must be between 0 and 1000 drawing units; zero disables wrapping.")
    end
    if !isnothing(width)
        width.coefficient > 0 && !isless(exact_rational(parse_exact_decimal("1000")), exact_rational(width)) ||
            _semantic_fail(:invalid_drawing_stroke_width, "Stroke width must be positive and at most 1000 drawing units.")
    end
    if !isnothing(plot_width)
        plot_width.coefficient > 0 && !isless(exact_rational(parse_exact_decimal("1000")), exact_rational(plot_width)) ||
            _semantic_fail(:invalid_drawing_plot_lineweight, "Plot lineweight must be positive and at most 1000 drawing units.")
    end
    (isnothing(color) || occursin(r"^#[0-9a-fA-F]{6}$", color)) ||
        _semantic_fail(:invalid_drawing_color, "Stroke color must be an opaque #RRGGBB value.")
    (isnothing(pattern) || pattern in ("solid", "dash", "dot", "dash_dot")) ||
        _semantic_fail(:invalid_drawing_pattern, "Choose solid, dash, dot, or dash_dot.")
    if !isnothing(font_family)
        0 < ncodeunits(strip(font_family)) <= 256 && !any(iscntrl, font_family) ||
            _semantic_fail(:invalid_drawing_font_family, "Font family must be nonempty text within 256 bytes without controls.")
    end
    if !isnothing(font_point_size)
        font_point_size.coefficient > 0 &&
            !isless(exact_rational(parse_exact_decimal("1000")), exact_rational(font_point_size)) ||
            _semantic_fail(:invalid_drawing_font_size, "Font size must be positive and at most 1000 points.")
    end
    typography = any(!isnothing, (font_family, font_point_size, font_bold, font_italic, paragraph_width))
    updates = DrawingStyleProperty[]
    for (name, value) in (("color", isnothing(color) ? nothing : lowercase(color)),
        ("line_pattern", pattern), ("stroke_width", width), ("plot_lineweight", plot_width),
        ("font_family", isnothing(font_family) ? nothing : strip(font_family)),
        ("font_point_size", font_point_size), ("font_bold", font_bold), ("font_italic", font_italic),
        ("paragraph_width", paragraph_width))
        isnothing(value) || push!(updates, DrawingStyleProperty(ProjectId("property." * name), value))
    end
    isempty(updates) && _semantic_fail(:no_effect_command, "Choose at least one appearance property to change.")
    updated_names = Set(property.name for property in updates)
    0 < length(selection) < 100_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drafting_selection, "Choose distinct drafting objects within the command budget.")
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_view, "Appearance edits require a drawing view.")
    pending = collect(selection)
    scheduled = Set(selection)
    expanded = ProjectId[]
    while !isempty(pending)
        id = pop!(pending)
        record = drawing_record(project.drawings, id)
        if record isa DrawingGroup
            record.view == view_id || _semantic_fail(:cross_view_appearance_edit,
                "Appearance groups must belong to the active drawing view.")
            for member in record.members
                member in scheduled && continue
                length(scheduled) < 99_999 || _semantic_fail(:invalid_drafting_selection,
                    "Expanded group appearance exceeds the command budget.")
                push!(scheduled, member)
                push!(pending, member)
            end
        else
            push!(expanded, id)
        end
    end
    isempty(expanded) && _semantic_fail(:invalid_drafting_selection,
        "Appearance selection contains no editable drawing members.")
    mapped_styles = Dict{Tuple{Union{Nothing,ProjectId},DrawingStyleKind},ProjectId}()
    additions = DrawingStyle[]
    replacements = CanonicalDrawingRecord[]
    for id in sort!(expanded; by = id -> id.value)
        record = drawing_record(project.drawings, id)
        if !(typography && record isa DrawingLabel && !isnothing(record.bound_owner))
            record = _require_drafting_record(record)
        end
        dimension = record isa DrawingEntity && record.kind.value in (
            "entity.dimension", "entity.radius_dimension", "entity.diameter_dimension", "entity.angle_dimension")
        !isnothing(paragraph_width) && !(record isa DrawingLabel) && _semantic_fail(
            :non_text_paragraph_selection, "Paragraph width edits require drawing labels, not dimensions or geometry.")
        typography && !(record isa DrawingLabel || dimension) && _semantic_fail(
            :non_text_appearance_selection, "Typography edits require drawing labels or dimensions.")
        container = record isa DrawingEntity ? record.container : record.view
        if container != view_id
            (record isa DrawingEntity || record isa DrawingLabel) || _semantic_fail(:cross_view_appearance_edit,
                "Edit objects in the active drawing view only.")
            block = drawing_record(project.drawings, container)
            block isa DrawingBlockDefinition && block.document == view.document ||
                _semantic_fail(:cross_view_appearance_edit,
                    "Block content must belong to the active drawing document.")
        end
        typography_kind = dimension ? DrawingDimensionStyle : DrawingTextStyle
        style_class = typography ? typography_kind : DrawingLineStyle
        style_id = get!(mapped_styles, (record.style, style_class)) do
            original = isnothing(record.style) ? nothing : drawing_record(project.drawings, record.style)
            isnothing(original) || (original isa DrawingStyle && original.document == view.document) ||
                _semantic_fail(:invalid_drawing_style, "The object's style must belong to its drawing document.")
            properties = isnothing(original) ? DrawingStyleProperty[] :
                [property for property in original.properties if !(property.name in updated_names)]
            append!(properties, updates)
            candidate = DrawingStyle(ObjectIdentity(ProjectId(action.value * ".style" * string(length(additions) + 1))),
                view.document, "Drawing appearance", typography ? typography_kind :
                    (isnothing(original) ? DrawingLineStyle : original.kind),
                properties, isnothing(original) ? view.provenance : original.provenance)
            for existing in Iterators.flatten((project.drawings.styles, additions))
                if existing.document == candidate.document && existing.kind == candidate.kind &&
                    existing.properties == candidate.properties && existing.provenance == candidate.provenance
                    return existing.identity.id
                end
            end
            push!(additions, candidate)
            return candidate.identity.id
        end
        record.style == style_id && continue
        replacement = if record isa DrawingEntity
            DrawingEntity(record.identity, record.container, record.layer, record.kind, collect(record.points),
                record.provenance; style = style_id, block_definition = record.block_definition)
        elseif record isa DrawingRoute
            DrawingRoute(record.identity, record.view, record.layer, collect(record.points), record.provenance; style = style_id)
        else
            DrawingLabel(record.identity, record.view, record.layer, record.anchor, record.text,
                record.provenance; style = style_id, bound_owner = record.bound_owner,
                bound_field = record.bound_field)
        end
        push!(replacements, replacement)
    end
    isempty(replacements) && _semantic_fail(:no_effect_command, "Selected objects already have this appearance.")
    return plan_drafting_edit(project, action; additions, replacements, allow_style_changes = true,
        allow_bound_label_changes = typography)
end
