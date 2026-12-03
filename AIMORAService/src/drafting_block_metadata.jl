# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _drafting_block_descriptions(project, view_id, limits)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    rows = Dict{String,Any}[]
    remaining_ids = limits.max_semantic_ids
    for block in project.drawings.blocks
        block.document == view.document || continue
        remaining_ids -= 1
        remaining_ids >= 0 || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "Block metadata exceeds the session item budget."))
        member_ids = String[]
        member_details = Dict{String,Any}[]
        for entity in project.drawings.entities
            entity.container == block.identity.id || continue
            remaining_ids -= 1
            remaining_ids >= 0 || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "Block metadata exceeds the session item budget."))
            push!(member_ids, entity.identity.id.value)
            push!(member_details, Dict("id" => entity.identity.id.value,
                "kind" => entity.kind.value, "layer_id" => entity.layer.value))
        end
        for label in project.drawings.labels
            label.view == block.identity.id || continue
            remaining_ids -= 1
            remaining_ids >= 0 || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "Block metadata exceeds the session item budget."))
            push!(member_ids, label.identity.id.value)
            push!(member_details, Dict("id" => label.identity.id.value,
                "kind" => "text", "layer_id" => label.layer.value, "text" => label.text))
        end
        sort!(member_ids)
        sort!(member_details; by = row -> row["id"])
        push!(rows, Dict("id" => block.identity.id.value, "name" => block.name,
            "member_ids" => member_ids, "member_details" => member_details,
            "member_count" => length(member_ids)))
    end
    return rows
end

function _drafting_group_descriptions(project, view_id, limits)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    rows = [Dict("id" => group.identity.id.value, "name" => group.name,
        "member_ids" => [id.value for id in group.members])
        for group in project.drawings.groups if group.view == view.identity.id]
    length(rows) <= limits.max_semantic_ids || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Group metadata exceeds the session item budget."))
    return rows
end

function _drafting_selection_set_descriptions(project, view_id, limits)
    rows = [Dict("id" => set.identity.id.value, "name" => set.name,
        "member_ids" => [id.value for id in set.members])
        for set in project.drawings.selection_sets if set.view == view_id]
    length(rows) <= limits.max_semantic_ids || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Selection-set metadata exceeds the session item budget."))
    return rows
end
