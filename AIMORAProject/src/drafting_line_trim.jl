# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_line_trim, plan_drafting_line_extend
export plan_drafting_line_endpoint
export plan_drafting_path_vertex, plan_drafting_path_insertion
export plan_drafting_path_segment

"""Translate one path segment and its endpoints, leaving the other vertices fixed."""
function plan_drafting_path_segment(project::CanonicalProject, action::ProjectId,
    view::ProjectId, selection::AbstractVector{ProjectId}, index::Int,
    origin::DrawingCoordinate, destination::DrawingCoordinate)
    path = _independent_drafting_path(project, view, selection)
    points = collect(path.points)
    1 <= index < length(points) ||
        _semantic_fail(:invalid_path_segment, "Choose an existing path segment.")
    origin != destination || _semantic_fail(:unchanged_drafting_path, "Choose a changed segment position.")
    delta = DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-origin.x.coefficient, origin.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-origin.y.coefficient, origin.y.exponent)))
    closed = first(points) == last(points)
    points[index] = _translated_drafting_point(points[index], delta)
    points[index + 1] = _translated_drafting_point(points[index + 1], delta)
    if closed && index == 1
        points[end] = first(points)
    elseif closed && index + 1 == length(points)
        points[1] = last(points)
    end
    all(vertex -> points[vertex] != points[vertex + 1], 1:(length(points) - 1)) ||
        _semantic_fail(:degenerate_drafting_path, "Adjacent path vertices must remain distinct.")
    replacement = DrawingEntity(path.identity, path.container, path.layer, path.kind,
        points, path.provenance; style = path.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

"""Remove only consecutive coincident vertices, retaining a valid open or closed path."""
function _merged_path_vertices(points::Vector{DrawingCoordinate}, closed::Bool)
    merged = DrawingCoordinate[]
    for point in points
        if isempty(merged) || last(merged) != point
            push!(merged, point)
        end
    end
    length(merged) >= (closed ? 4 : 2) || _semantic_fail(:degenerate_drafting_path,
        "Merging vertices must retain a valid path; a whole line or closed triangle cannot collapse.")
    return merged
end

function _independent_drafting_path(project::CanonicalProject, view_id::ProjectId,
    selection::AbstractVector{ProjectId})
    length(selection) == 1 || _semantic_fail(:invalid_drafting_selection,
        "Path editing requires one independent drafting path.")
    path = _require_drafting_record(drawing_record(project.drawings, only(selection)))
    path isa DrawingEntity && path.kind in (ProjectId("entity.line"), ProjectId("entity.polyline")) &&
        isnothing(path.block_definition) && length(path.points) >= 2 &&
        path.container == view_id || _semantic_fail(:unsupported_drafting_path_edit,
            "Path editing accepts an independent line or polyline in the active view only.")
    return path
end

"""Reshape one exact path vertex while retaining identity, style, and closed-path continuity."""
function plan_drafting_path_vertex(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, vertex_index::Int,
    destination::DrawingCoordinate; merge_adjacent::Bool = false)
    path = _independent_drafting_path(project, view_id, selection)
    1 <= vertex_index <= length(path.points) || _semantic_fail(:invalid_path_vertex_index,
        "Choose an existing path vertex.")
    points = collect(path.points)
    destination == points[vertex_index] && _semantic_fail(:no_effect_command,
        "The selected path vertex is unchanged.")
    closed = first(points) == last(points)
    points[vertex_index] = destination
    if closed && vertex_index in (1, length(points))
        points[1] = points[end] = destination
    end
    if merge_adjacent
        points = _merged_path_vertices(points, closed)
    end
    all(index -> points[index] != points[index + 1], 1:(length(points) - 1)) ||
        _semantic_fail(:degenerate_drafting_path, "Path editing cannot collapse a segment.")
    replacement = DrawingEntity(path.identity, path.container, path.layer, path.kind,
        points, path.provenance; style = path.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

"""Insert an exact routing vertex after one segment start, converting a line to a polyline."""
function plan_drafting_path_insertion(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, segment_index::Int,
    destination::DrawingCoordinate)
    path = _independent_drafting_path(project, view_id, selection)
    1 <= segment_index < length(path.points) || _semantic_fail(:invalid_path_segment_index,
        "Choose an existing path segment.")
    points = collect(path.points)
    destination in (points[segment_index], points[segment_index + 1]) &&
        _semantic_fail(:degenerate_drafting_path, "An inserted vertex must differ from its neighbours.")
    insert!(points, segment_index + 1, destination)
    replacement = DrawingEntity(path.identity, path.container, path.layer, ProjectId("entity.polyline"),
        points, path.provenance; style = path.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

"""Reshape one independent line endpoint, preserving its identity and appearance."""
function plan_drafting_line_endpoint(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, endpoint_index::Int,
    destination::DrawingCoordinate)
    length(selection) == 1 || _semantic_fail(:invalid_drafting_selection,
        "Endpoint editing requires one independent drafting line.")
    endpoint_index in (1, 2) || _semantic_fail(:invalid_line_endpoint_index,
        "Choose the first or second line endpoint.")
    line = _require_drafting_record(drawing_record(project.drawings, only(selection)))
    line isa DrawingEntity && line.kind in (ProjectId("entity.line"), ProjectId("entity.polyline")) &&
        isnothing(line.block_definition) && length(line.points) == 2 &&
        line.container == view_id || _semantic_fail(:unsupported_line_endpoint_edit,
            "Endpoint editing accepts an independent two-point line in the active view only.")
    destination == line.points[endpoint_index] && _semantic_fail(:no_effect_command,
        "The selected endpoint is unchanged.")
    destination == line.points[3 - endpoint_index] && _semantic_fail(:degenerate_drafting_line,
        "A line requires two distinct endpoints.")
    points = collect(line.points)
    points[endpoint_index] = destination
    replacement = DrawingEntity(line.identity, line.container, line.layer, line.kind,
        points, line.provenance; style = line.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

function _drafting_line_contains(start::DrawingCoordinate, finish::DrawingCoordinate,
    point::DrawingCoordinate)
    return point == start || point == finish || _strict_line_interior(start, finish, point)
end

function _drafting_line_parameter(start::DrawingCoordinate, finish::DrawingCoordinate,
    point::DrawingCoordinate)
    dx = exact_rational(finish.x) - exact_rational(start.x)
    dy = exact_rational(finish.y) - exact_rational(start.y)
    px = exact_rational(point.x) - exact_rational(start.x)
    py = exact_rational(point.y) - exact_rational(start.y)
    return px * dx + py * dy
end

"""Trim one of two crossing independent lines at an exact cut, keeping the side picked by a second point."""
function plan_drafting_line_trim(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, cut::DrawingCoordinate,
    retained_side::DrawingCoordinate)
    length(selection) == 2 && length(unique(selection)) == 2 ||
        _semantic_fail(:invalid_drafting_selection, "Trim requires two distinct drafting lines.")
    lines = DrawingEntity[]
    for id in selection
        record = _require_drafting_record(drawing_record(project.drawings, id))
        record isa DrawingEntity && record.kind == ProjectId("entity.line") &&
            isnothing(record.block_definition) && length(record.points) == 2 &&
            record.container == view_id || _semantic_fail(:unsupported_line_trim,
                "Trim accepts independent two-point lines in the active drawing view only.")
        push!(lines, record)
    end
    target_index = findall(line -> _strict_line_interior(line.points[1], line.points[2], retained_side),
        lines)
    length(target_index) == 1 || _semantic_fail(:ambiguous_line_trim,
        "The retained-side point must lie inside exactly one selected line.")
    target = lines[only(target_index)]
    boundary = lines[3 - only(target_index)]
    start, finish = target.points
    _strict_line_interior(start, finish, cut) &&
        _drafting_line_contains(boundary.points[1], boundary.points[2], cut) ||
        _semantic_fail(:invalid_line_trim_cut,
            "The cut must lie inside the target line and on the selected boundary line.")
    retained_side != cut || _semantic_fail(:invalid_line_trim_side,
        "Choose a retained-side point away from the cut.")
    points = _drafting_line_parameter(start, finish, retained_side) <
             _drafting_line_parameter(start, finish, cut) ? [start, cut] : [cut, finish]
    replacement = DrawingEntity(target.identity, target.container, target.layer, target.kind,
        points, target.provenance; style = target.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

"""Extend one selected line to an exact point on a second boundary, without changing that boundary."""
function plan_drafting_line_extend(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, endpoint::DrawingCoordinate,
    source_side::DrawingCoordinate)
    length(selection) == 2 && length(unique(selection)) == 2 ||
        _semantic_fail(:invalid_drafting_selection, "Extend requires two distinct drafting lines.")
    lines = DrawingEntity[]
    for id in selection
        record = _require_drafting_record(drawing_record(project.drawings, id))
        record isa DrawingEntity && record.kind == ProjectId("entity.line") &&
            isnothing(record.block_definition) && length(record.points) == 2 &&
            record.container == view_id || _semantic_fail(:unsupported_line_extend,
                "Extend accepts independent two-point lines in the active drawing view only.")
        push!(lines, record)
    end
    source_indices = findall(line -> _strict_line_interior(line.points[1], line.points[2], source_side),
        lines)
    length(source_indices) == 1 || _semantic_fail(:ambiguous_line_extend,
        "The source-side point must lie inside exactly one selected line.")
    target = lines[only(source_indices)]
    boundary = lines[3 - only(source_indices)]
    start, finish = target.points
    _drafting_line_contains(boundary.points[1], boundary.points[2], endpoint) ||
        _semantic_fail(:invalid_line_extend_boundary, "The new endpoint must lie on the boundary line.")
    dx = exact_rational(finish.x) - exact_rational(start.x)
    dy = exact_rational(finish.y) - exact_rational(start.y)
    px = exact_rational(endpoint.x) - exact_rational(start.x)
    py = exact_rational(endpoint.y) - exact_rational(start.y)
    px * dy == py * dx || _semantic_fail(:noncollinear_line_extend,
        "The new endpoint must continue the selected line exactly.")
    position = _drafting_line_parameter(start, finish, endpoint)
    length_squared = _drafting_line_parameter(start, finish, finish)
    points = if position < ExactRational(0)
        [endpoint, finish]
    elseif position > length_squared
        [start, endpoint]
    else
        _semantic_fail(:nonextending_line_endpoint,
            "The new endpoint must be beyond one end of the selected line.")
    end
    replacement = DrawingEntity(target.identity, target.container, target.layer, target.kind,
        points, target.provenance; style = target.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end
