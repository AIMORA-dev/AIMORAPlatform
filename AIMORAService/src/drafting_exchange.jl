# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# Studio drawing coordinates increase down the sheet. DXF model space is Y-up.
_dxf_point(point) = (parse(Float64, string(point.x)), -parse(Float64, string(point.y)))

function _describe_dxf(session::DraftingSession, parameters, revision)
    project = session.revision.project
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    _required_string(parameters, "dxf_view"; maximum_bytes = 1024) == session.view.value &&
        view.space == AIMORAProject.DrawingModelSpace &&
        !haskey(parameters, "plot_view") && !haskey(parameters, "sheet_range") ||
        throw(ServiceError("INVALID_REQUEST", "Choose the current model view for DXF export."))
    drawings = project.drawings
    formats = AIMORAProject.AIMORAFormats
    layers = Dict(layer.identity.id => layer for layer in drawings.layers if layer.document == view.document)
    entities = formats.DxfEntity[]
    rejected = String[]
    limit = session.limits.max_semantic_ids
    function reserve_item()
        length(entities) + length(rejected) < limit ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "Too many drawing items for DXF export."))
    end
    for entity in drawings.entities
        entity.container == session.view || continue
        reserve_item()
        layer = layers[entity.layer]
        is_line = entity.kind.value == "entity.line" && length(entity.points) == 2
        is_path = entity.kind.value == "entity.polyline" && 2 <= length(entity.points) <= 65535
        if !(is_line || is_path) ||
            !isnothing(entity.style) || !isnothing(entity.block_definition) ||
            !layer.visible || !layer.printable
            push!(rejected, entity.identity.id.value)
            continue
        end
        identity = (entity.identity.id.value, entity.layer.value, layer.name)
        if is_line
            push!(entities, formats.DxfLine(identity...,
                _dxf_point(entity.points[1]), _dxf_point(entity.points[2])))
        else
            points = [_dxf_point(point) for point in entity.points]
            if (first(points) == last(points)) != (first(entity.points) == last(entity.points))
                push!(rejected, entity.identity.id.value)
                continue
            end
            push!(entities, formats.DxfPolyline(identity..., points))
        end
    end
    for collection in (drawings.routes, drawings.projections, drawings.labels,
        drawings.groups, drawings.selection_sets)
        for record in collection
            record.view == session.view || continue
            reserve_item()
            push!(rejected, record.identity.id.value)
        end
    end
    owners = Set(entity.id for entity in entities)
    for collection in (drawings.links, drawings.locks)
        for record in collection
            record.owner.value in owners || continue
            reserve_item()
            push!(rejected, record.identity.id.value)
        end
    end
    lines = count(entity -> entity isa formats.DxfLine, entities)
    result = Dict{String,Any}("revision" => revision, "view" => session.view.value,
        "line_count" => lines, "polyline_count" => length(entities) - lines,
        "unsupported" => sort!(rejected))
    if isempty(rejected) && !isempty(entities)
        result["dxf"] = try
            formats.write_dxf_entities(entities, session.view.value, session.revision.id.sha256;
                max_bytes = session.limits.max_control_frame_bytes - 1024)
        catch err
            err isa ArgumentError || rethrow()
            throw(ServiceError("INVALID_REQUEST", err.msg))
        end
    end
    return _bounded_drafting_response(session, result)
end
