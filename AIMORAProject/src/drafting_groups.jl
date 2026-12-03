export plan_drafting_group_creation, plan_drafting_group_rename, plan_drafting_group_ungroup

function _require_group_view(project::CanonicalProject, view_id::ProjectId)
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_group_view, "grouping requires a drawing view")
    return view
end

function _group_member(project::CanonicalProject, view_id::ProjectId, id::ProjectId)
    record = drawing_record(project.drawings, id)
    if record isa DrawingEntity
        record.container == view_id && isnothing(record.block_definition) ||
            _semantic_fail(:invalid_drawing_group_member, "select direct drafting geometry in the active view")
    elseif record isa DrawingRoute || record isa DrawingLabel
        record.view == view_id ||
            _semantic_fail(:invalid_drawing_group_member, "select drafting records in the active view")
    else
        _semantic_fail(:invalid_drawing_group_member, "select direct drafting records in the active view")
    end
    return record
end

function plan_drafting_group_creation(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    selection::AbstractVector{ProjectId},
    name::AbstractString,
)
    view = _require_group_view(project, view_id)
    1 <= length(selection) <= 10_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drawing_group_selection, "choose one to 10000 distinct drafting records")
    members = sort!(collect(selection); by = id -> id.value)
    foreach(id -> _group_member(project, view_id, id), members)
    normalized = strip(name)
    0 < ncodeunits(normalized) <= 1024 ||
        _semantic_fail(:invalid_drawing_group_name, "group name requires one to 1024 bytes")
    any(group -> group.view == view_id && lowercase(group.name) == lowercase(normalized),
        project.drawings.groups) &&
        _semantic_fail(:duplicate_drawing_group_name, "group name already exists in this view")
    group = DrawingGroup(ObjectIdentity(ProjectId(action.value * ".group")), view.identity.id,
        normalized, members, view.provenance)
    return plan_drafting_edit(project, action; additions = [group], allow_group_changes = true)
end

function plan_drafting_group_ungroup(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    name::AbstractString,
)
    view = _require_group_view(project, view_id)
    normalized = strip(name)
    matches = [group for group in project.drawings.groups if group.view == view.identity.id &&
        lowercase(group.name) == lowercase(normalized)]
    length(matches) == 1 || _semantic_fail(:unknown_drawing_group, "choose one existing group in this view")
    return plan_drafting_edit(project, action; removals = [only(matches).identity.id], allow_group_changes = true)
end

function plan_drafting_group_rename(
    project::CanonicalProject,
    action::ProjectId,
    view_id::ProjectId,
    name::AbstractString,
    replacement::AbstractString,
)
    view = _require_group_view(project, view_id)
    current_name = strip(name)
    matches = [group for group in project.drawings.groups if group.view == view.identity.id &&
        lowercase(group.name) == lowercase(current_name)]
    length(matches) == 1 || _semantic_fail(:unknown_drawing_group, "choose one existing group in this view")
    group = only(matches)
    normalized = strip(replacement)
    0 < ncodeunits(normalized) <= 1024 ||
        _semantic_fail(:invalid_drawing_group_name, "group name requires one to 1024 bytes")
    normalized != group.name || _semantic_fail(:no_effect_command, "group already has this name")
    any(other -> other.view == view_id && other.identity.id != group.identity.id &&
        lowercase(other.name) == lowercase(normalized), project.drawings.groups) &&
        _semantic_fail(:duplicate_drawing_group_name, "group name already exists in this view")
    renamed = DrawingGroup(group.identity, group.view, normalized, collect(group.members), group.provenance)
    return plan_drafting_edit(project, action; replacements = [renamed], allow_group_changes = true)
end
