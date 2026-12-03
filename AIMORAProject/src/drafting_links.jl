# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_drafting_link_update

"""Attach, update, or remove one canonical HTTPS link without changing drawing geometry."""
function plan_drafting_link_update(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, target::Union{Nothing,AbstractString})
    length(selection) == 1 || _semantic_fail(:invalid_drafting_selection,
        "Link editing requires exactly one selected drafting object.")
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_view,
        "Link editing requires an active drawing view.")
    owner = _require_drafting_record(drawing_record(project.drawings, only(selection)))
    container = owner isa DrawingEntity ? owner.container : owner.view
    if container != view_id
        block = drawing_record(project.drawings, container)
        block isa DrawingBlockDefinition && block.document == view.document ||
            _semantic_fail(:cross_document_drawing_link,
                "Link owners must belong to the active drawing document.")
    end
    matches = [link for link in project.drawings.links if link.owner == owner.identity.id]
    length(matches) <= 1 || _semantic_fail(:duplicate_drawing_link_owner,
        "The drawing object has multiple external links.")
    if isnothing(target)
        isempty(matches) && _semantic_fail(:drawing_link_missing,
            "The selected object has no external link to remove.")
        return plan_drafting_edit(project, action;
            removals = [only(matches).identity.id], allow_link_changes = true)
    end
    identity = isempty(matches) ? ObjectIdentity(ProjectId(action.value * ".link")) :
        only(matches).identity
    link = DrawingLink(identity, view.document, owner.identity.id, target, owner.provenance)
    if isempty(matches)
        return plan_drafting_edit(project, action;
            additions = [link], allow_link_changes = true)
    end
    link == only(matches) && _semantic_fail(:no_effect_command,
        "The selected object already has that external link.")
    return plan_drafting_edit(project, action;
        replacements = [link], allow_link_changes = true)
end
