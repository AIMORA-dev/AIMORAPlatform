# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_line_split

function _strict_line_interior(start::DrawingCoordinate, finish::DrawingCoordinate, point::DrawingCoordinate)
    coordinates = (start.x, start.y, finish.x, finish.y, point.x, point.y)
    exponent = minimum(value.exponent for value in coordinates)
    integer(value) = value.coefficient * big(10)^(value.exponent - exponent)
    ax, ay, bx, by, px, py = integer.(coordinates)
    dx, dy = bx - ax, by - ay
    offset_x, offset_y = px - ax, py - ay
    dx * offset_y == dy * offset_x || return false
    distance_squared = dx * dx + dy * dy
    projection = offset_x * dx + offset_y * dy
    return 0 < projection < distance_squared
end

"""Split independent drafting lines at an exact common interior point in one reversible batch."""
function plan_drafting_line_split(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, point::DrawingCoordinate)
    0 < length(selection) <= 33_333 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drafting_selection, "Choose one to 33333 distinct drafting lines.")
    additions = DrawingEntity[]
    removals = ProjectId[]
    for (index, id) in enumerate(sort(collect(selection); by = id -> id.value))
        line = _require_drafting_record(drawing_record(project.drawings, id))
        line isa DrawingEntity && line.kind == ProjectId("entity.line") &&
            isnothing(line.block_definition) && length(line.points) == 2 ||
            _semantic_fail(:unsupported_line_split, "Split at point accepts independent two-point drafting lines only.")
        line.container == view_id || _semantic_fail(:cross_view_line_split, "Split lines in the active drawing view only.")
        start, finish = line.points
        _strict_line_interior(start, finish, point) ||
            _semantic_fail(:invalid_line_split_point, "The split point must lie exactly inside every selected line.")
        for (part, points) in enumerate(([start, point], [point, finish]))
            identity = ObjectIdentity(ProjectId(action.value * ".segment" * string(2 * (index - 1) + part)))
            push!(additions, DrawingEntity(identity, line.container, line.layer, line.kind,
                points, line.provenance; style = line.style))
        end
        push!(removals, id)
    end
    return plan_drafting_edit(project, action; additions, removals)
end
