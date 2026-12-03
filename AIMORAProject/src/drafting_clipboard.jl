# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export DraftingClipboard, capture_drafting_clipboard, plan_drafting_paste

struct DraftingClipboard
    origin::DrawingCoordinate
    records::CanonicalList{CanonicalDrawingRecord}
    layers::CanonicalList{DrawingLayer}
    styles::CanonicalList{DrawingStyle}
    blocks::CanonicalList{DrawingBlockDefinition}
    links::CanonicalList{DrawingLink}
end

DraftingClipboard(origin::DrawingCoordinate, records::CanonicalList{CanonicalDrawingRecord},
    layers::CanonicalList{DrawingLayer}, styles::CanonicalList{DrawingStyle}) =
    DraftingClipboard(origin, records, layers, styles, CanonicalList{DrawingBlockDefinition}(),
        CanonicalList{DrawingLink}())

DraftingClipboard(origin::DrawingCoordinate, records::CanonicalList{CanonicalDrawingRecord},
    layers::CanonicalList{DrawingLayer}, styles::CanonicalList{DrawingStyle},
    blocks::CanonicalList{DrawingBlockDefinition}) =
    DraftingClipboard(origin, records, layers, styles, blocks, CanonicalList{DrawingLink}())

function _validate_drafting_clipboard(clipboard::DraftingClipboard)
    0 < length(clipboard.records) <= 10_000 ||
        _semantic_fail(:invalid_drafting_clipboard, "Clipboard requires one to 10000 drafting objects.")
    ids = ProjectId[]
    layer_ids = Set{ProjectId}()
    style_ids = Set{ProjectId}()
    point_count = 0
    for record in clipboard.records
        _require_drafting_record(record)
        push!(ids, record.identity.id)
        push!(layer_ids, record.layer)
        isnothing(record.style) || push!(style_ids, record.style)
        point_count += record isa DrawingLabel ? 1 : length(record.points)
    end
    point_count <= 100_000 || _semantic_fail(:drawing_clipboard_point_limit, "Clipboard exceeds 100000 defining points.")
    layer_ids == Set(layer.identity.id for layer in clipboard.layers) &&
        style_ids == Set(style.identity.id for style in clipboard.styles) ||
        _semantic_fail(:invalid_clipboard_dependencies, "Clipboard must contain exactly the referenced layers and styles.")
    append!(ids, (layer.identity.id for layer in clipboard.layers))
    append!(ids, (style.identity.id for style in clipboard.styles))
    append!(ids, (block.identity.id for block in clipboard.blocks))
    record_ids = Set(record.identity.id for record in clipboard.records)
    linked_owners = Set{ProjectId}()
    for link in clipboard.links
        link.owner in record_ids || _semantic_fail(:clipboard_link_owner_missing,
            "Clipboard links must refer to captured drafting objects.")
        link.owner in linked_owners && _semantic_fail(:duplicate_clipboard_link_owner,
            "Clipboard repeats a drawing owner's external link.")
        push!(linked_owners, link.owner)
        push!(ids, link.identity.id)
    end
    length(unique(ids)) == length(ids) || _semantic_fail(:duplicate_clipboard_identity, "Clipboard identities must be distinct.")
    _validate_clipboard_block_closure(clipboard)
    return clipboard
end

"""Capture immutable drafting records and only their required layer/style definitions."""
function capture_drafting_clipboard(project::CanonicalProject, view_id::ProjectId,
    selection::AbstractVector{ProjectId}, origin::DrawingCoordinate)
    0 < length(selection) <= 10_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drafting_selection, "Choose one to 10000 distinct drafting objects.")
    records = CanonicalDrawingRecord[]
    layer_ids = Set{ProjectId}()
    style_ids = Set{ProjectId}()
    blocks = DrawingBlockDefinition[]
    for id in sort(collect(selection); by = id -> id.value)
        record = _require_drafting_record(drawing_record(project.drawings, id))
        container = record isa DrawingEntity ? record.container : record.view
        container == view_id || _semantic_fail(:cross_view_clipboard, "Capture objects in the active drawing view only.")
        push!(records, record)
        push!(layer_ids, record.layer)
        isnothing(record.style) || push!(style_ids, record.style)
    end
    definitions = Dict(block.identity.id => block for block in project.drawings.blocks)
    members = Dict{ProjectId,Vector{CanonicalDrawingRecord}}()
    for entity in project.drawings.entities
        haskey(definitions, entity.container) || continue
        push!(get!(members, entity.container, CanonicalDrawingRecord[]), entity)
    end
    for label in project.drawings.labels
        haskey(definitions, label.view) || continue
        _require_drafting_record(label)
        push!(get!(members, label.view, CanonicalDrawingRecord[]), label)
    end
    captured = Set{ProjectId}()
    index = 1
    while index <= length(records)
        record = records[index]
        index += 1
        record isa DrawingEntity && !isnothing(record.block_definition) || continue
        block_id = record.block_definition
        block_id in captured && continue
        haskey(definitions, block_id) || _semantic_fail(:missing_clipboard_block, "Referenced block definition is missing.")
        push!(captured, block_id)
        push!(blocks, definitions[block_id])
        for member in get(members, block_id, CanonicalDrawingRecord[])
            length(records) < 10_000 || _semantic_fail(:invalid_drafting_clipboard, "Block closure exceeds 10000 records.")
            push!(records, member)
            push!(layer_ids, member.layer)
            isnothing(member.style) || push!(style_ids, member.style)
        end
    end
    sort!(records; by = record -> record.identity.id.value)
    sort!(blocks; by = block -> block.identity.id.value)
    layers = DrawingLayer[layer for layer in project.drawings.layers if layer.identity.id in layer_ids]
    styles = DrawingStyle[style for style in project.drawings.styles if style.identity.id in style_ids]
    captured_ids = Set(record.identity.id for record in records)
    links = DrawingLink[link for link in project.drawings.links if link.owner in captured_ids]
    return _validate_drafting_clipboard(DraftingClipboard(origin, CanonicalList{CanonicalDrawingRecord}(records),
        CanonicalList{DrawingLayer}(layers), CanonicalList{DrawingStyle}(styles),
        CanonicalList{DrawingBlockDefinition}(blocks), CanonicalList{DrawingLink}(links)))
end

"""Paste a drafting snapshot with fresh identities; destination layer definitions win name collisions."""
function plan_drafting_paste(project::CanonicalProject, action::ProjectId, view_id::ProjectId,
    clipboard::DraftingClipboard, destination::DrawingCoordinate)
    _validate_drafting_clipboard(clipboard)
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_view, "Paste requires a drawing view.")
    delta = DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-clipboard.origin.x.coefficient, clipboard.origin.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-clipboard.origin.y.coefficient, clipboard.origin.y.exponent)))
    additions = CanonicalDrawingRecord[]
    layers = Dict{ProjectId,ProjectId}()
    available_layers = DrawingLayer[layer for layer in project.drawings.layers if layer.document == view.document]
    for original in clipboard.layers
        index = findfirst(layer -> lowercase(layer.name) == lowercase(original.name), available_layers)
        if isnothing(index)
            identity = ObjectIdentity(ProjectId(action.value * ".layer" * string(length(layers) + 1)))
            layer = DrawingLayer(identity, view.document, original.name, original.provenance;
                visible = original.visible, printable = original.printable)
            push!(additions, layer)
            push!(available_layers, layer)
            layers[original.identity.id] = identity.id
        else
            layers[original.identity.id] = available_layers[index].identity.id
        end
    end
    styles = Dict{ProjectId,ProjectId}()
    available_styles = DrawingStyle[style for style in project.drawings.styles if style.document == view.document]
    for original in clipboard.styles
        index = findfirst(style -> style.kind == original.kind && style.properties == original.properties &&
            style.provenance == original.provenance, available_styles)
        if isnothing(index)
            identity = ObjectIdentity(ProjectId(action.value * ".style" * string(length(styles) + 1)))
            style = DrawingStyle(identity, view.document, original.name, original.kind,
                collect(original.properties), original.provenance)
            push!(additions, style)
            push!(available_styles, style)
            styles[original.identity.id] = identity.id
        else
            styles[original.identity.id] = available_styles[index].identity.id
        end
    end
    blocks = Dict{ProjectId,ProjectId}()
    block_names = Set{String}(lowercase(block.name) for block in project.drawings.blocks if block.document == view.document)
    for original in clipboard.blocks
        identity = ObjectIdentity(ProjectId(action.value * ".block" * string(length(blocks) + 1)))
        name = original.name
        suffix = 1
        while lowercase(name) in block_names
            name = original.name * " (copy " * string(suffix) * ")"
            suffix += 1
        end
        push!(block_names, lowercase(name))
        blocks[original.identity.id] = identity.id
        push!(additions, DrawingBlockDefinition(identity, view.document, name, original.base_point, original.provenance))
    end
    copied_ids = Dict{ProjectId,ProjectId}()
    for (index, original) in enumerate(clipboard.records)
        source_container = original isa DrawingEntity ? original.container : original.view
        member = haskey(blocks, source_container)
        record = member ? original : _translated_drafting_record(original, delta)
        identity = ObjectIdentity(ProjectId(action.value * ".paste" * string(index)))
        copied_ids[original.identity.id] = identity.id
        layer = layers[record.layer]
        style = isnothing(record.style) ? nothing : styles[record.style]
        pasted = if record isa DrawingEntity
            DrawingEntity(identity, member ? blocks[source_container] : view_id, layer, record.kind,
                collect(record.points), record.provenance; style,
                block_definition = isnothing(record.block_definition) ? nothing : blocks[record.block_definition])
        elseif record isa DrawingRoute
            DrawingRoute(identity, view_id, layer, collect(record.points), record.provenance; style)
        else
            DrawingLabel(identity, member ? blocks[source_container] : view_id, layer,
                record.anchor, record.text, record.provenance; style)
        end
        push!(additions, pasted)
    end
    for (index, original) in enumerate(clipboard.links)
        owner = get(copied_ids, original.owner, nothing)
        isnothing(owner) && _semantic_fail(:clipboard_link_owner_missing,
            "Clipboard link owner was not copied.")
        push!(additions, DrawingLink(
            ObjectIdentity(ProjectId(action.value * ".link" * string(index))),
            view.document, owner, original.target, original.provenance))
    end
    return plan_drafting_edit(project, action; additions, allow_layer_changes = true,
        allow_style_changes = true, allow_block_changes = true, allow_link_changes = true)
end
