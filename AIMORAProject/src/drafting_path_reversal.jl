# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_path_reversal

"""Reverse drafting path direction without changing its geometry or electrical ownership."""
function plan_drafting_path_reversal(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId})
    0 < length(selection) <= 100_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drafting_selection, "Choose one to 100000 distinct drafting paths.")
    replacements = CanonicalDrawingRecord[]
    for id in selection
        record = _require_drafting_record(drawing_record(project.drawings, id))
        supported = record isa DrawingRoute || (record isa DrawingEntity &&
            record.kind.value in ("entity.line", "entity.polyline") && isnothing(record.block_definition))
        supported || _semantic_fail(:unsupported_path_reversal, "Reverse accepts independent lines, polylines, and unbound routes.")
        container = record isa DrawingEntity ? record.container : record.view
        container == view_id || _semantic_fail(:cross_view_path_reversal, "Reverse paths in the active drawing view only.")
        points = reverse(collect(record.points))
        points == collect(record.points) && continue
        replacement = record isa DrawingEntity ?
            DrawingEntity(record.identity, record.container, record.layer, record.kind, points,
                record.provenance; style = record.style) :
            DrawingRoute(record.identity, record.view, record.layer, points, record.provenance; style = record.style)
        push!(replacements, replacement)
    end
    isempty(replacements) && _semantic_fail(:no_effect_command, "Reversing these paths has no effect.")
    return plan_drafting_edit(project, action; replacements)
end
