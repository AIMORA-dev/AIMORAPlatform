# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# Studio drawing coordinates increase down the sheet. DXF model space is Y-up.
_dxf_point(point) = (parse(Float64, string(point.x)), -parse(Float64, string(point.y)))

# The principal radii are the singular values of the matrix of conjugate
# radius vectors. The eigenvectors of M*M' are the directions in DXF space.
function _dxf_ellipse_axes(u, v)
    scale = maximum(abs, (u..., v...))
    isfinite(scale) && scale > 0 || throw(ArgumentError("Unresolved ellipse axes."))
    a, b = u ./ scale
    c, d = v ./ scale
    xx, xy, yy = a*a + c*c, a*b + c*d, b*b + d*d
    squared = (xx + yy + hypot(xx - yy, 2xy)) / 2
    ratio = abs(a*d - b*c) / squared
    radius = scale * sqrt(squared)
    direction = iszero(xy) ? (xx >= yy ? (1.0, 0.0) : (0.0, 1.0)) :
        reverse(sincos(atan(2xy, xx - yy) / 2))
    return radius .* direction, min(ratio, 1.0)
end

function _dxf_curve(entity, identity)
    formats = AIMORAProject.AIMORAFormats
    if entity.kind.value == "entity.arc"
        basis = AIMORAProject.drawing_arc_display_geometry(entity.points...)
        # Y reversal swaps orientation. DXF always traverses counterclockwise.
        a, b = basis.clockwise ? (basis.start_angle, basis.finish_angle) :
            (basis.finish_angle, basis.start_angle)
        degrees(angle) = mod(-rad2deg(angle), 360.0)
        return formats.DxfArc(identity..., (basis.center_x, -basis.center_y),
            basis.radius, degrees(a), degrees(b))
    end
    first_point, second_point = _dxf_point(entity.points[1]), _dxf_point(entity.points[2])
    if entity.kind.value == "entity.circle"
        return formats.DxfCircle(identity..., first_point, hypot((second_point .- first_point)...))
    end
    if length(entity.points) == 2
        center = first_point ./ 2 .+ second_point ./ 2
        rx, ry = second_point .- center
        major, ratio = _dxf_ellipse_axes((rx, 0.0), (0.0, ry))
    else
        center = first_point
        major, ratio = _dxf_ellipse_axes(second_point .- center, _dxf_point(entity.points[3]) .- center)
    end
    return formats.DxfEllipse(identity..., center, major, ratio)
end

function _dxf_stroke(style, guide)
    pattern = guide ? "dash" : "solid"
    weight = nothing
    if !isnothing(style)
        style.kind == AIMORAProject.DrawingLineStyle || throw(ArgumentError("Expected a line style."))
        for property in style.properties
            if property.name.value == "property.line_pattern"
                property.value in ("solid", "dash", "dot", "dash_dot") ||
                    throw(ArgumentError("Unsupported stroke pattern."))
                pattern = property.value
            elseif property.name.value == "property.plot_lineweight" &&
                    property.value isa AIMORAProject.ExactDecimal
                width = AIMORAProject.exact_rational(property.value)
                units, remainder = divrem(100 * width.numerator, width.denominator)
                iszero(remainder) && 0 < units <= typemax(Int) ||
                    throw(ArgumentError("The plot weight is not exact in hundredths of a millimetre."))
                weight = Int(units)
            else
                # The screen width and the plot weight are separate properties.
                throw(ArgumentError("Unsupported DXF stroke property."))
            end
        end
    end
    return AIMORAProject.AIMORAFormats.DxfStroke(Symbol(pattern), weight)
end

function _describe_dxf(session::DraftingSession, parameters, revision)
    project = session.revision.project
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    _required_string(parameters, "dxf_view"; maximum_bytes = 1024) == session.view.value &&
        view.space == AIMORAProject.DrawingModelSpace &&
        !haskey(parameters, "plot_view") && !haskey(parameters, "sheet_range") ||
        throw(ServiceError("INVALID_REQUEST", "Choose the current model view for DXF export."))
    drawings = project.drawings
    # Older clients cannot tell the user that hidden geometry will be included.
    include_layer_states = get(parameters, "dxf_layer_states", false)
    include_layer_states isa Bool || throw(ServiceError("INVALID_REQUEST", "Expected a Boolean layer option."))
    include_blocks = get(parameters, "dxf_blocks", false)
    include_blocks isa Bool || throw(ServiceError("INVALID_REQUEST", "Expected a Boolean block option."))
    formats = AIMORAProject.AIMORAFormats
    layers = Dict(layer.identity.id => layer for layer in drawings.layers if layer.document == view.document)
    styles = Dict(style.identity.id => style for style in drawings.styles if style.document == view.document)
    layer_states = Dict{String,formats.DxfLayerState}()
    strokes = Dict{String,formats.DxfStroke}()
    entities = formats.DxfEntity[]
    members = Dict{AIMORAProject.ProjectId,Vector{formats.DxfMember}}()
    blocks = formats.DxfBlock[]
    rejected = String[]
    limit = session.limits.max_semantic_ids
    reserved = 0
    function reserve_item()
        reserved < limit ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "Too many drawing items for DXF export."))
        reserved += 1
    end
    # Discover placements first. A definition's records may precede the insertion
    # and hidden members are absent from the expanded display scene.
    if include_blocks
        for item in drawings.entities
            item.container == session.view && !isnothing(item.block_definition) || continue
            haskey(members, item.block_definition) && continue
            reserve_item()
            members[item.block_definition] = formats.DxfMember[]
        end
    end
    for entity in drawings.entities
        target = entity.container == session.view ? entities : get(members, entity.container, nothing)
        isnothing(target) && continue
        reserve_item()
        layer = layers[entity.layer]
        if !isnothing(entity.block_definition)
            if include_blocks && entity.container == session.view && entity.kind.value == "entity.block" &&
                    length(entity.points) == 1 && isnothing(entity.style) &&
                    (include_layer_states || (layer.visible && layer.printable))
                layer_states[entity.layer.value] = formats.DxfLayerState(layer.visible, layer.printable)
                push!(entities, formats.DxfInsert(entity.identity.id.value, entity.layer.value,
                    layer.name, entity.block_definition.value, _dxf_point(only(entity.points))))
            else
                push!(rejected, entity.identity.id.value)
            end
            continue
        end
        is_line = entity.kind.value == "entity.line" && length(entity.points) == 2
        is_path = entity.kind.value == "entity.polyline" && 2 <= length(entity.points) <= 65535
        is_curve = (entity.kind.value == "entity.circle" && length(entity.points) == 2) ||
            (entity.kind.value == "entity.arc" && length(entity.points) == 3) ||
            (entity.kind.value == "entity.ellipse" && length(entity.points) in (2, 3))
        if !(is_line || is_path || is_curve) ||
                (!include_layer_states && !(layer.visible && layer.printable))
            push!(rejected, entity.identity.id.value)
            continue
        end
        layer_states[entity.layer.value] = formats.DxfLayerState(layer.visible, layer.printable)
        guide = is_line && !layer.printable
        if !isnothing(entity.style) || guide
            style = isnothing(entity.style) ? nothing : styles[entity.style]
            try
                strokes[entity.identity.id.value] = _dxf_stroke(style, guide)
            catch err
                err isa ArgumentError || rethrow()
                push!(rejected, entity.identity.id.value)
                continue
            end
        end
        identity = (entity.identity.id.value, entity.layer.value, layer.name)
        if is_line
            push!(target, formats.DxfLine(identity...,
                _dxf_point(entity.points[1]), _dxf_point(entity.points[2])))
        elseif is_curve
            try
                push!(target, _dxf_curve(entity, identity))
            catch err
                err isa Union{ArgumentError,AIMORAProject.SemanticValidationError} || rethrow()
                push!(rejected, entity.identity.id.value)
            end
        else
            points = [_dxf_point(point) for point in entity.points]
            if (first(points) == last(points)) != (first(entity.points) == last(entity.points))
                push!(rejected, entity.identity.id.value)
                continue
            end
            push!(target, formats.DxfPolyline(identity..., points))
        end
    end
    for label in drawings.labels
        target = label.view == session.view ? entities : get(members, label.view, nothing)
        isnothing(target) && continue
        reserve_item()
        layer = layers[label.layer]
        if !isnothing(label.style) || !isnothing(label.bound_owner) || !formats.dxf_plain_text(label.text) ||
                (!include_layer_states && !(layer.visible && layer.printable))
            push!(rejected, label.identity.id.value)
            continue
        end
        layer_states[label.layer.value] = formats.DxfLayerState(layer.visible, layer.printable)
        # Studio's default 10 pt expressed as nominal millimetres, independent of screen DPI.
        push!(target, formats.DxfText(label.identity.id.value, label.layer.value, layer.name,
            _dxf_point(label.anchor), 10 * 25.4 / 72, label.text))
    end
    for block in drawings.blocks
        id = block.identity.id
        haskey(members, id) || continue
        push!(blocks, formats.DxfBlock(id.value, block.name, _dxf_point(block.base_point), members[id]))
    end
    for collection in (drawings.routes, drawings.projections,
        drawings.groups, drawings.selection_sets)
        for record in collection
            record.view == session.view || haskey(members, record.view) || continue
            reserve_item()
            push!(rejected, record.identity.id.value)
        end
    end
    records = Iterators.flatten((entities, Iterators.flatten(values(members))))
    owners = Set(entity.id for entity in records)
    union!(owners, (block.id for block in blocks))
    for collection in (drawings.links, drawings.locks)
        for record in collection
            record.owner.value in owners || continue
            reserve_item()
            push!(rejected, record.identity.id.value)
        end
    end
    labels = count(entity -> entity isa formats.DxfText, records)
    lines = count(entity -> entity isa formats.DxfLine, records)
    paths = count(entity -> entity isa formats.DxfPolyline, records)
    inserts = count(entity -> entity isa formats.DxfInsert, entities)
    result = Dict{String,Any}("revision" => revision, "view" => session.view.value,
        "line_count" => lines, "polyline_count" => paths,
        "curve_count" => length(owners) - length(blocks) - inserts - lines - paths - labels, "text_count" => labels,
        "unsupported" => sort!(rejected))
    if include_blocks
        result["block_count"] = length(blocks)
        result["insert_count"] = inserts
    end
    if include_layer_states
        result["hidden_layer_count"] = count(state -> !state.visible, values(layer_states))
        result["nonprinting_layer_count"] = count(state -> !state.printable, values(layer_states))
    end
    if isempty(rejected) && !isempty(entities)
        result["dxf"] = try
            formats.write_dxf_entities(entities, session.view.value, session.revision.id.sha256;
                layer_states, strokes, blocks,
                max_bytes = session.limits.max_control_frame_bytes - 1024)
        catch err
            err isa ArgumentError || rethrow()
            throw(ServiceError("INVALID_REQUEST", err.msg))
        end
    end
    return _bounded_drafting_response(session, result)
end
