export plan_drafting_selection_set_creation
export plan_drafting_selection_set_deletion
export plan_drafting_selection_set_rename

function _require_selection_set_view(project, view_id::ProjectId)
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_selection_set_view,
        "selection sets require a drawing view")
    return view
end

function _selection_set_member(project, view::DrawingView, id::ProjectId)
    record = _require_drafting_record(drawing_record(project.drawings, id))
    if record isa DrawingEntity
        record.container == view.identity.id || _semantic_fail(
            :drawing_selection_set_member_view_mismatch,
            "selection set members must belong to its view")
        isnothing(record.block_definition) || _semantic_fail(
            :drawing_selection_set_block_member,
            "selection sets cannot contain block instances")
    elseif record isa DrawingRoute || record isa DrawingLabel
        record.view == view.identity.id || _semantic_fail(
            :drawing_selection_set_member_view_mismatch,
            "selection set members must belong to its view")
    else
        _semantic_fail(:invalid_drawing_selection_set_member,
            "selection sets contain direct drafting records only")
    end
    return record
end

"""Create one named persistent selection set without changing its selected records."""
function plan_drafting_selection_set_creation(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    selection::AbstractVector{ProjectId},
    name::AbstractString,
)
    view = _require_selection_set_view(project, view_id)
    0 < length(selection) <= 10_000 || _semantic_fail(
        :invalid_drawing_selection_set_members,
        "selection set requires one to 10000 members")
    length(unique(selection)) == length(selection) || _semantic_fail(
        :duplicate_drawing_selection_set_member,
        "selection set repeats a member ID")
    all(id -> !isnothing(_selection_set_member(project, view, id)), selection)
    any(set -> set.view == view_id && lowercase(set.name) == lowercase(String(name)),
        project.drawings.selection_sets) && _semantic_fail(
            :duplicate_drawing_selection_set_name,
            "selection set name already exists in this view")
    set = DrawingSelectionSet(
        ObjectIdentity(ProjectId(action.value * ".selection_set")),
        view_id,
        name,
        selection,
        view.provenance,
    )
    return plan_drafting_edit(project, action;
        additions = [set], allow_selection_set_changes = true)
end

"""Delete one named persistent selection set from a drawing view."""
function plan_drafting_selection_set_deletion(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    name::AbstractString,
)
    _require_selection_set_view(project, view_id)
    matches = [set for set in project.drawings.selection_sets if
        set.view == view_id && lowercase(set.name) == lowercase(String(name))]
    length(matches) == 1 || _semantic_fail(
        :drawing_selection_set_missing,
        "selection set does not exist in this view")
    return plan_drafting_edit(project, action;
        removals = [only(matches).identity.id], allow_selection_set_changes = true)
end

"""Rename a persistent selection set without changing its identity or members."""
function plan_drafting_selection_set_rename(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    name::AbstractString,
    replacement::AbstractString,
)
    _require_selection_set_view(project, view_id)
    matches = [set for set in project.drawings.selection_sets if
        set.view == view_id && lowercase(set.name) == lowercase(strip(name))]
    length(matches) == 1 || _semantic_fail(
        :drawing_selection_set_missing, "selection set does not exist in this view")
    set = only(matches)
    normalized = strip(replacement)
    0 < ncodeunits(normalized) <= 1024 || _semantic_fail(
        :invalid_drawing_selection_set_name, "selection set name requires one to 1024 bytes")
    normalized != set.name || _semantic_fail(:no_effect_command,
        "selection set already has this name")
    any(other -> other.view == view_id && other.identity.id != set.identity.id &&
        lowercase(other.name) == lowercase(normalized), project.drawings.selection_sets) &&
        _semantic_fail(:duplicate_drawing_selection_set_name,
            "selection set name already exists in this view")
    renamed = DrawingSelectionSet(set.identity, set.view, normalized,
        collect(set.members), set.provenance)
    return plan_drafting_edit(project, action;
        replacements = [renamed], allow_selection_set_changes = true)
end
