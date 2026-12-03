export plan_drafting_block_rename, plan_drafting_block_deletion
export plan_drafting_block_rebase
export plan_drafting_block_addition
export plan_drafting_block_member_removal

"""Move selected view geometry into a shared definition, aligning a picked base with its insertion base."""
function plan_drafting_block_addition(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, block_id::ProjectId, selection::AbstractVector{ProjectId},
    base_point::DrawingCoordinate)
    block = _require_document_block(project, view_id, block_id)
    0 < length(selection) <= 10_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_block_selection, "choose one to 10000 distinct block members")
    delta = _drafting_block_delta(block.base_point, base_point)
    replacements = CanonicalDrawingRecord[]
    for id in sort!(collect(selection); by = id -> id.value)
        record = drawing_record(project.drawings, id)
        if record isa DrawingEntity && record.container == view_id
            record.block_definition != block_id ||
                _semantic_fail(:recursive_block_member, "a block cannot contain its own instance")
            translated = _translated_drafting_record(record, delta)
            push!(replacements, DrawingEntity(record.identity, block_id, record.layer, record.kind,
                collect(translated.points), record.provenance; style = record.style,
                block_definition = record.block_definition))
        elseif record isa DrawingLabel && record.view == view_id && isnothing(record.bound_owner)
            translated = _translated_drafting_record(record, delta)
            push!(replacements, DrawingLabel(record.identity, block_id, record.layer,
                translated.anchor, record.text, record.provenance; style = record.style))
        else
            _semantic_fail(:invalid_block_member, "choose geometry or unbound text in the active view")
        end
    end
    return plan_drafting_edit(project, action; replacements)
end

"""Detach selected definition members into one chosen instance while preserving exact display geometry."""
function plan_drafting_block_member_removal(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, block_id::ProjectId, selection::AbstractVector{ProjectId},
    instance_id::ProjectId)
    block = _require_document_block(project, view_id, block_id)
    0 < length(selection) <= 10_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_block_selection, "choose one to 10000 distinct block members")
    instance = drawing_record(project.drawings, instance_id)
    instance isa DrawingEntity && instance.container == view_id && instance.block_definition == block_id ||
        _semantic_fail(:invalid_block_instance, "choose an instance of the selected block in the active view")
    placement = _block_instance_transform(instance)
    negative_base = DrawingCoordinate(_block_negative(block.base_point.x), _block_negative(block.base_point.y))
    local_transform = DraftingBlockTransform(_block_point(placement, negative_base),
        placement.horizontal, placement.vertical)
    replacements = CanonicalDrawingRecord[]
    font_styles = DrawingStyle[]
    text_style_ids = Dict{Tuple{Union{Nothing,ProjectId},ExactDecimal},ProjectId}()
    for id in sort!(collect(selection); by = value -> value.value)
        record = drawing_record(project.drawings, id)
        if record isa DrawingEntity && record.container == block_id
            push!(replacements, DrawingEntity(record.identity, view_id, record.layer, record.kind,
                [_block_point(local_transform, point) for point in record.points], record.provenance;
                style = record.style, block_definition = record.block_definition))
        elseif record isa DrawingLabel && record.view == block_id && isnothing(record.bound_owner)
            style_id = _expanded_block_text_style(project, record, local_transform,
                font_styles, text_style_ids, ProjectId(action.value * ".font_style"))
            push!(replacements, DrawingLabel(record.identity, view_id, record.layer,
                _block_point(local_transform, record.anchor), record.text, record.provenance;
                style = style_id))
        else
            _semantic_fail(:invalid_block_member, "choose direct geometry or unbound text in the selected block")
        end
    end
    return plan_drafting_edit(project, action; additions = font_styles, replacements,
        allow_style_changes = true)
end

"""Change a definition's insertion base without moving any direct or nested use."""
function plan_drafting_block_rebase(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, block_id::ProjectId, base_point::DrawingCoordinate)
    block = _require_document_block(project, view_id, block_id)
    base_point != block.base_point || _semantic_fail(:unchanged_block_base, "the block already has this base point")
    delta = _drafting_block_delta(base_point, block.base_point)
    replacements = CanonicalDrawingRecord[DrawingBlockDefinition(block.identity, block.document,
        block.name, base_point, block.provenance)]
    for instance in project.drawings.entities
        instance.block_definition == block_id || continue
        placement = _block_instance_transform(instance)
        displacement = _block_vector(placement, delta)
        length(replacements) < 100_000 || _semantic_fail(:block_expansion_exceeded, "block rebasing exceeds its command budget")
        push!(replacements, DrawingEntity(instance.identity, instance.container, instance.layer, instance.kind,
            [_translated_drafting_point(point, displacement) for point in instance.points], instance.provenance;
            style = instance.style, block_definition = instance.block_definition))
    end
    return plan_drafting_edit(project, action; replacements, allow_block_changes = true)
end

function _require_document_block(project::CanonicalProject, view_id::ProjectId, block_id::ProjectId)
    view = drawing_record(project.drawings, view_id)
    block = drawing_record(project.drawings, block_id)
    view isa DrawingView && block isa DrawingBlockDefinition && view.document == block.document ||
        _semantic_fail(:invalid_block_destination, "choose a block in the active drawing document")
    return block
end

"""Rename a shared definition without changing its instances, member geometry, or identities."""
function plan_drafting_block_rename(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, block_id::ProjectId, name::AbstractString)
    block = _require_document_block(project, view_id, block_id)
    normalized = strip(name)
    0 < ncodeunits(normalized) <= 1024 || _semantic_fail(:invalid_block_name, "block name requires one to 1024 bytes")
    normalized != block.name || _semantic_fail(:unchanged_block_name, "the block already has this name")
    any(other -> other.identity.id != block_id && other.document == block.document &&
        lowercase(other.name) == lowercase(normalized), project.drawings.blocks) &&
        _semantic_fail(:duplicate_block_name, "block name already exists in this document")
    replacement = DrawingBlockDefinition(block.identity, block.document, normalized, block.base_point, block.provenance)
    return plan_drafting_edit(project, action; replacements = [replacement], allow_block_changes = true)
end

"""Remove an unused definition and its members; referenced nested definitions are retained."""
function plan_drafting_block_deletion(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, block_id::ProjectId)
    _require_document_block(project, view_id, block_id)
    any(entity -> entity.block_definition == block_id, project.drawings.entities) &&
        _semantic_fail(:referenced_block_definition, "a block referenced by any instance cannot be deleted")
    removals = ProjectId[block_id]
    for entity in project.drawings.entities
        entity.container == block_id || continue
        length(removals) < 100_000 || _semantic_fail(:block_expansion_exceeded, "block deletion exceeds its command budget")
        push!(removals, entity.identity.id)
    end
    for label in project.drawings.labels
        label.view == block_id || continue
        _require_drafting_record(label)
        length(removals) < 100_000 || _semantic_fail(:block_expansion_exceeded, "block deletion exceeds its command budget")
        push!(removals, label.identity.id)
    end
    return plan_drafting_edit(project, action; removals, allow_block_changes = true)
end
