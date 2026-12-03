function _validate_clipboard_block_closure(clipboard::DraftingClipboard)
    length(clipboard.blocks) <= length(clipboard.records) ||
        _semantic_fail(:invalid_clipboard_dependencies, "Clipboard has excess block definitions.")
    blocks = Dict(block.identity.id => block for block in clipboard.blocks)
    documents = Set(layer.document for layer in clipboard.layers)
    union!(documents, (style.document for style in clipboard.styles))
    union!(documents, (block.document for block in clipboard.blocks))
    length(documents) == 1 || _semantic_fail(:cross_document_clipboard, "Clipboard dependencies must share one source document.")
    members = Dict(id => CanonicalDrawingRecord[] for id in keys(blocks))
    roots = CanonicalDrawingRecord[]
    root_views = Set{ProjectId}()
    for record in clipboard.records
        container = record isa DrawingEntity ? record.container : record.view
        if haskey(blocks, container)
            (record isa DrawingEntity || (record isa DrawingLabel && isnothing(record.bound_owner))) ||
                _semantic_fail(:invalid_clipboard_block_member, "Block members must be geometry or unbound labels.")
            push!(members[container], record)
        else
            push!(roots, record)
            push!(root_views, container)
        end
        if record isa DrawingEntity && !isnothing(record.block_definition)
            haskey(blocks, record.block_definition) ||
                _semantic_fail(:missing_clipboard_block, "Every block instance requires its definition.")
            _block_instance_transform(record)
        end
    end
    !isempty(roots) && length(root_views) == 1 ||
        _semantic_fail(:cross_view_clipboard, "Clipboard roots must belong to one source view.")
    state = Dict{ProjectId,UInt8}()
    function visit(id, depth)
        depth <= 32 || _semantic_fail(:clipboard_block_depth, "Clipboard block nesting exceeds 32 levels.")
        get(state, id, 0x00) == 0x01 && _semantic_fail(:recursive_clipboard_block, "Clipboard block definitions contain a cycle.")
        get(state, id, 0x00) == 0x02 && return
        state[id] = 0x01
        isempty(members[id]) && _semantic_fail(:empty_clipboard_block, "Clipboard block definition has no members.")
        for member in members[id]
            member isa DrawingEntity && !isnothing(member.block_definition) && visit(member.block_definition, depth + 1)
        end
        state[id] = 0x02
    end
    for root in roots
        root isa DrawingEntity && !isnothing(root.block_definition) && visit(root.block_definition, 1)
    end
    length(state) == length(blocks) || _semantic_fail(:unreachable_clipboard_block, "Clipboard contains unreferenced block definitions.")
    return clipboard
end
