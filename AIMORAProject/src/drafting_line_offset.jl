# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_line_offset_through

"""Create one parallel independent line of equal length through an exact off-line point."""
function plan_drafting_line_offset_through(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, through::DrawingCoordinate)
    length(selection) == 1 || _semantic_fail(:invalid_drafting_selection,
        "Offset Through Point requires exactly one selected line.")
    source = _require_drafting_record(drawing_record(project.drawings, only(selection)))
    source isa DrawingEntity && source.kind == ProjectId("entity.line") &&
        isnothing(source.block_definition) && length(source.points) == 2 &&
        source.container == view_id || _semantic_fail(:unsupported_line_offset,
            "Offset Through Point accepts one independent two-point line in the active view.")
    start, finish = source.points
    start != finish || _semantic_fail(:invalid_line_offset_source, "The source line has zero length.")
    dx = _drafting_coordinate_sum(finish.x, ExactDecimal(-start.x.coefficient, start.x.exponent))
    dy = _drafting_coordinate_sum(finish.y, ExactDecimal(-start.y.coefficient, start.y.exponent))
    px = exact_rational(through.x) - exact_rational(start.x)
    py = exact_rational(through.y) - exact_rational(start.y)
    px * exact_rational(dy) != py * exact_rational(dx) ||
        _semantic_fail(:zero_line_offset, "Choose a point off the source line.")
    other = DrawingCoordinate(_drafting_coordinate_sum(through.x, dx),
        _drafting_coordinate_sum(through.y, dy))
    copy = DrawingEntity(ObjectIdentity(ProjectId(action.value * ".offset")), source.container,
        source.layer, source.kind, [through, other], source.provenance; style = source.style)
    return plan_drafting_edit(project, action; additions = [copy])
end
