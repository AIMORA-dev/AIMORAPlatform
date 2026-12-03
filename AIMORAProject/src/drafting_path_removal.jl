# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_path_vertex_removal

"""Remove one intermediate drafting vertex without changing engineering state."""
function plan_drafting_path_vertex_removal(project::CanonicalProject, action::ProjectId,
        view_id::ProjectId, selection::AbstractVector{ProjectId}, vertex_index::Int)
    entity = _independent_drafting_path(project, view_id, selection)
    points = collect(entity.points)
    1 < vertex_index < length(points) || throw(SemanticValidationError(
        :invalid_path_vertex, "Only intermediate route vertices can be removed."))
    closed = first(points) == last(points)
    closed && length(points) <= 4 && throw(SemanticValidationError(
        :invalid_path_vertex, "A closed route must retain at least three distinct vertices."))
    deleteat!(points, vertex_index)
    any(points[index] == points[index + 1] for index in 1:(length(points) - 1)) &&
        throw(SemanticValidationError(:invalid_path_vertex,
            "Removing this vertex would collapse a route segment."))
    replacement = DrawingEntity(entity.identity, entity.container, entity.layer, entity.kind,
        points, entity.provenance; style = entity.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end
