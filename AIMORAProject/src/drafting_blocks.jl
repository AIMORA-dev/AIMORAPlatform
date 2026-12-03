export plan_drafting_block_creation, plan_drafting_block_insertion
export plan_drafting_block_explosion, expand_drafting_block
export DraftingBlockExpansion

"""Bounded derived block geometry with the styles required by its transformed text."""
struct DraftingBlockExpansion <: AbstractVector{CanonicalDrawingRecord}
    records::CanonicalList{CanonicalDrawingRecord}
    styles::CanonicalList{DrawingStyle}
end

Base.size(expansion::DraftingBlockExpansion) = (length(expansion.records),)
Base.getindex(expansion::DraftingBlockExpansion, index::Int) = expansion.records[index]
Base.IndexStyle(::Type{DraftingBlockExpansion}) = Base.IndexLinear()

function _drafting_block_delta(destination::DrawingCoordinate, origin::DrawingCoordinate)
    return DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-origin.x.coefficient, origin.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-origin.y.coefficient, origin.y.exponent)))
end

"""Create one reusable geometry definition and replace selected members with an instance."""
function plan_drafting_block_creation(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, name::AbstractString,
    base_point::DrawingCoordinate)
    0 < length(selection) <= 9998 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_block_selection, "a block requires one to 9998 distinct geometry records")
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_block_view, "a block requires a drawing view")
    normalized = strip(name)
    0 < ncodeunits(normalized) <= 1024 || _semantic_fail(:invalid_block_name, "block name requires one to 1024 bytes")
    any(block -> block.document == view.document && lowercase(block.name) == lowercase(normalized), project.drawings.blocks) &&
        _semantic_fail(:duplicate_block_name, "block name already exists in this document")
    definition = DrawingBlockDefinition(ObjectIdentity(ProjectId(action.value * ".block")),
        view.document, normalized, base_point, view.provenance)
    members = CanonicalDrawingRecord[]
    for id in sort!(collect(selection); by = id -> id.value)
        record = drawing_record(project.drawings, id)
        if record isa DrawingEntity && record.container == view_id
            push!(members, DrawingEntity(record.identity, definition.identity.id, record.layer, record.kind,
                collect(record.points), record.provenance; style = record.style, block_definition = record.block_definition))
        elseif record isa DrawingLabel && record.view == view_id && isnothing(record.bound_owner)
            push!(members, DrawingLabel(record.identity, definition.identity.id, record.layer, record.anchor,
                record.text, record.provenance; style = record.style))
        else
            _semantic_fail(:invalid_block_member, "select geometry or unbound labels in the active view; electrical objects are not block members")
        end
    end
    instance = DrawingEntity(ObjectIdentity(ProjectId(action.value * ".instance")), view_id,
        first(members).layer, ProjectId("entity.block"), [base_point], view.provenance;
        block_definition = definition.identity.id)
    return plan_drafting_edit(project, action; additions = CanonicalDrawingRecord[definition, instance],
        replacements = members, allow_block_changes = true)
end

"""Insert an existing block without duplicating its canonical member geometry."""
function plan_drafting_block_insertion(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, layer_id::ProjectId, block_id::ProjectId, destination::DrawingCoordinate)
    view = drawing_record(project.drawings, view_id)
    layer = drawing_record(project.drawings, layer_id)
    block = drawing_record(project.drawings, block_id)
    view isa DrawingView && layer isa DrawingLayer && block isa DrawingBlockDefinition &&
        view.document == layer.document == block.document ||
        _semantic_fail(:invalid_block_destination, "block, view and layer must share a document")
    instance = DrawingEntity(ObjectIdentity(ProjectId(action.value * ".instance")), view_id,
        layer_id, ProjectId("entity.block"), [destination], view.provenance; block_definition = block_id)
    return plan_drafting_edit(project, action; additions = [instance])
end

"""Expand bounded block geometry for derived display or explicit explosion, never topology."""
function expand_drafting_block(project::CanonicalProject, instance::DrawingEntity;
    maximum_entities::Int = 10_000, maximum_points::Int = 100_000, visible_only::Bool = false,
    style_prefix::ProjectId = ProjectId(instance.identity.id.value * ".expanded_font"))
    0 < maximum_entities <= 100_000 && 0 < maximum_points <= 100_000 ||
        _semantic_fail(:invalid_block_budget, "block expansion limits are out of range")
    isnothing(instance.block_definition) && _semantic_fail(:not_block_instance, "select a block instance")
    blocks = Dict(block.identity.id => block for block in project.drawings.blocks)
    members = Dict{ProjectId,Vector{CanonicalDrawingRecord}}()
    for entity in project.drawings.entities
        haskey(blocks, entity.container) || continue
        push!(get!(members, entity.container, CanonicalDrawingRecord[]), entity)
    end
    for label in project.drawings.labels
        haskey(blocks, label.view) || continue
        _require_drafting_record(label)
        push!(get!(members, label.view, CanonicalDrawingRecord[]), label)
    end
    visible = Set(layer.identity.id for layer in project.drawings.layers if layer.visible)
    output = CanonicalDrawingRecord[]
    transformed_styles = DrawingStyle[]
    text_style_ids = Dict{Tuple{Union{Nothing,ProjectId},ExactDecimal},ProjectId}()
    point_count = 0
    visited_count = 0
    function expand(record, transform, depth)
        depth <= 32 || _semantic_fail(:block_depth_exceeded, "block nesting exceeds 32 levels")
        visited_count += 1
        visited_count <= 100_000 || _semantic_fail(:block_expansion_exceeded, "block traversal exceeds its record budget")
        visible_only && !(record.layer in visible) && return
        if record isa DrawingLabel
            length(output) < maximum_entities || _semantic_fail(:block_expansion_exceeded, "expanded block exceeds entity budget")
            point_count += 1
            point_count <= maximum_points || _semantic_fail(:block_expansion_exceeded, "expanded block exceeds point budget")
            style_id = _expanded_block_text_style(project, record, transform,
                transformed_styles, text_style_ids, style_prefix)
            push!(output, DrawingLabel(record.identity, instance.container, record.layer,
                _block_point(transform, record.anchor), record.text, record.provenance; style = style_id))
            return
        end
        if isnothing(record.block_definition)
            length(output) < maximum_entities || _semantic_fail(:block_expansion_exceeded, "expanded block exceeds entity budget")
            point_count += length(record.points)
            point_count <= maximum_points || _semantic_fail(:block_expansion_exceeded, "expanded block exceeds point budget")
            push!(output, DrawingEntity(record.identity, instance.container, record.layer, record.kind,
                [_block_point(transform, point) for point in record.points], record.provenance; style = record.style))
            return
        end
        placement = _block_instance_transform(record)
        block = get(blocks, record.block_definition, nothing)
        isnothing(block) && _semantic_fail(:missing_block_definition, "block definition is missing")
        children = get(members, block.identity.id, CanonicalDrawingRecord[])
        isempty(children) && _semantic_fail(:empty_block_definition, "block definition has no geometry")
        negative_base = DrawingCoordinate(_block_negative(block.base_point.x), _block_negative(block.base_point.y))
        local_transform = DraftingBlockTransform(_block_point(placement, negative_base), placement.horizontal, placement.vertical)
        composed = _compose_block_transform(transform, local_transform)
        for child in children
            expand(child, composed, depth + 1)
        end
    end
    expand(instance, _block_identity_transform(), 0)
    return DraftingBlockExpansion(CanonicalList{CanonicalDrawingRecord}(output),
        CanonicalList{DrawingStyle}(transformed_styles))
end

"""Explode selected instances into independent exact geometry, retaining reusable definitions."""
function plan_drafting_block_explosion(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId})
    0 < length(selection) <= 10_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_block_selection, "select distinct block instances")
    additions = CanonicalDrawingRecord[]
    font_styles = DrawingStyle[]
    points = 0
    for id in sort!(collect(selection); by = id -> id.value)
        instance = drawing_record(project.drawings, id)
        instance isa DrawingEntity && instance.container == view_id && !isnothing(instance.block_definition) ||
            _semantic_fail(:invalid_block_selection, "select block instances in the active view")
        expanded = expand_drafting_block(project, instance;
            style_prefix = ProjectId(action.value * ".font_style" * string(length(additions) + 1)))
        style_ids = Dict{ProjectId,ProjectId}()
        for style in expanded.styles
            matching = findfirst(existing -> existing.document == style.document &&
                existing.kind == style.kind && existing.properties == style.properties, font_styles)
            if isnothing(matching)
                push!(font_styles, style)
                style_ids[style.identity.id] = style.identity.id
            else
                style_ids[style.identity.id] = font_styles[matching].identity.id
            end
        end
        for entity in expanded
            length(additions) + length(font_styles) + length(selection) < 100_000 ||
                _semantic_fail(:block_expansion_exceeded, "explosion exceeds batch budget")
            points += entity isa DrawingLabel ? 1 : length(entity.points)
            points <= 100_000 || _semantic_fail(:block_expansion_exceeded, "explosion exceeds point budget")
            if entity isa DrawingLabel && haskey(style_ids, entity.style)
                entity = DrawingLabel(entity.identity, entity.view, entity.layer, entity.anchor,
                    entity.text, entity.provenance; style = style_ids[entity.style])
            end
            push!(additions, _copied_drafting_record(entity,
                ObjectIdentity(ProjectId(action.value * ".part" * string(length(additions) + 1)))))
        end
    end
    append!(additions, font_styles)
    return plan_drafting_edit(project, action; additions, removals = selection,
        allow_style_changes = true)
end
