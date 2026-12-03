export drafting_clipboard_payload, drafting_clipboard_from_payload

# This is a portable drawing fragment, never an alternate project envelope.
function _check_clipboard_payload_budget(payload)
    nodes = Ref(0)
    bytes = Ref(0)
    function visit(value, depth)
        depth <= 32 || throw(ArgumentError("clipboard nesting exceeds 32 levels"))
        nodes[] += 1
        nodes[] <= 1_000_000 || throw(ArgumentError("clipboard value count exceeds limit"))
        if value isa AbstractString
            bytes[] += ncodeunits(value)
            bytes[] <= 16 * 1024 * 1024 || throw(ArgumentError("clipboard text exceeds 16 MiB"))
        elseif value isa AbstractDict
            length(value) <= 64 || throw(ArgumentError("clipboard map exceeds field limit"))
            for (key, item) in value
                key isa AbstractString || throw(ArgumentError("clipboard keys must be strings"))
                visit(key, depth + 1)
                visit(item, depth + 1)
            end
        elseif value isa AbstractVector
            length(value) <= 100_000 || throw(ArgumentError("clipboard array exceeds limit"))
            for item in value
                visit(item, depth + 1)
            end
        elseif !(value === nothing || value isa Bool || value isa Integer)
            throw(ArgumentError("clipboard contains an unsupported scalar"))
        end
        return nothing
    end
    visit(payload, 0)
    return nothing
end

"""Encode a bounded drafting-only fragment with lossless decimal coordinates."""
function drafting_clipboard_payload(clipboard::DraftingClipboard)
    _validate_drafting_clipboard(clipboard)
    workspace = DrawingWorkspace(
        layers = collect(clipboard.layers),
        styles = collect(clipboard.styles),
        blocks = collect(clipboard.blocks),
        entities = DrawingEntity[item for item in clipboard.records if item isa DrawingEntity],
        routes = DrawingRoute[item for item in clipboard.records if item isa DrawingRoute],
        labels = DrawingLabel[item for item in clipboard.records if item isa DrawingLabel],
        links = collect(clipboard.links),
    )
    fragment = _drawing_workspace_data(workspace)
    delete!(fragment, "groups")
    delete!(fragment, "selection_sets")
    payload = Dict{String,Any}(
        "format" => "aimora.drafting-clipboard",
        "version" => !isempty(clipboard.links) ? 3 : isempty(clipboard.blocks) ? 1 : 2,
        "origin" => _drawing_coordinate(clipboard.origin),
        "fragment" => fragment,
    )
    _check_clipboard_payload_budget(payload)
    return payload
end

"""Decode an untrusted fragment; byte framing remains the transport's responsibility."""
function drafting_clipboard_from_payload(payload)
    _check_clipboard_payload_budget(payload)
    envelope = _drawing_map(payload, ("format", "version", "origin", "fragment"), "drafting clipboard")
    envelope["format"] == "aimora.drafting-clipboard" ||
        throw(ArgumentError("unsupported clipboard format"))
    version = envelope["version"]
    version isa Integer && !(version isa Bool) && version in (1, 2, 3) ||
        throw(ArgumentError("unsupported clipboard version"))
    fragment_names = ["documents", "views", "sheets", "viewports", "layers", "styles", "blocks",
        "entities", "projections", "routes", "labels", "locks"]
    envelope["fragment"] isa AbstractDict && haskey(envelope["fragment"], "links") &&
        push!(fragment_names, "links")
    fragment = _drawing_map(envelope["fragment"], fragment_names, "clipboard fragment")
    block_rows = _drawing_array(fragment["blocks"], "clipboard blocks")
    (version == 1 ? isempty(block_rows) : version == 2 ? !isempty(block_rows) : true) ||
        throw(ArgumentError("clipboard version does not match its block content"))
    link_rows = _drawing_array(get(fragment, "links", Any[]), "clipboard links")
    (version == 3 ? !isempty(link_rows) : isempty(link_rows)) ||
        throw(ArgumentError("clipboard version does not match its link content"))
    length(link_rows) <= 10_000 || throw(ArgumentError("clipboard exceeds 10000 links"))
    for name in ("documents", "views", "sheets", "viewports", "projections", "locks")
        isempty(_drawing_array(fragment[name], "clipboard " * name)) ||
            throw(ArgumentError("clipboard cannot contain " * name))
    end
    count = 0
    points = 0
    for name in ("entities", "routes", "labels")
        rows = _drawing_array(fragment[name], "clipboard " * name)
        count += length(rows)
        count <= 10_000 || throw(ArgumentError("clipboard exceeds 10000 records"))
        for row in rows
            row isa AbstractDict || throw(ArgumentError("clipboard record must be a map"))
            version == 1 && get(row, "block_definition", nothing) !== nothing &&
                throw(ArgumentError("version 1 clipboard cannot contain blocks"))
            for binding in ("semantic_connection", "bound_owner", "bound_field")
                get(row, binding, nothing) === nothing ||
                    throw(ArgumentError("clipboard cannot contain bindings"))
            end
            points += name == "labels" ? 1 : length(_drawing_array(get(row, "points", nothing), "clipboard points"))
            points <= 100_000 || throw(ArgumentError("clipboard exceeds 100000 points"))
        end
    end
    count > 0 || throw(ArgumentError("clipboard must contain drafting records"))
    for name in ("layers", "styles", "blocks")
        length(_drawing_array(fragment[name], "clipboard " * name)) <= count ||
            throw(ArgumentError("clipboard has excess " * name))
    end
    workspace = _parse_drawing_workspace(fragment)
    records = CanonicalDrawingRecord[workspace.entities...; workspace.routes...; workspace.labels...]
    sort!(records; by = item -> item.identity.id.value)
    clipboard = DraftingClipboard(
        _parse_drawing_coordinate(envelope["origin"]),
        CanonicalList{CanonicalDrawingRecord}(records),
        workspace.layers,
        workspace.styles,
        workspace.blocks,
        workspace.links,
    )
    return _validate_drafting_clipboard(clipboard)
end
