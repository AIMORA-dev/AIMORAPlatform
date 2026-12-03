# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _plan_block_aware_transform(session, request, action, points, selection)
    length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "A transform requires one pivot point."))
    project = session.revision.project
    block_ids = AIMORAProject.ProjectId[]
    geometry_ids = AIMORAProject.ProjectId[]
    for id in selection
        record = AIMORAProject.drawing_record(project.drawings, id)
        container = record isa AIMORAProject.DrawingEntity ? record.container :
            record isa Union{AIMORAProject.DrawingRoute,AIMORAProject.DrawingLabel} ? record.view : nothing
        container == session.view || throw(ServiceError("INVALID_REQUEST", "Transform objects in the active view only."))
        if record isa AIMORAProject.DrawingEntity && !isnothing(record.block_definition)
            push!(block_ids, id)
        else
            push!(geometry_ids, id)
        end
    end
    operation = request["operation"]
    pivot = only(points)
    attributes = request["attributes"]
    has_horizontal_scale = haskey(attributes, "factor_x")
    has_vertical_scale = haskey(attributes, "factor_y")
    axis_scale = has_horizontal_scale || has_vertical_scale
    axis_scale && !(has_horizontal_scale && has_vertical_scale) && throw(ServiceError(
        "INVALID_REQUEST", "Axis scaling requires both factor_x and factor_y."))
    unit_scale = AIMORAProject.parse_exact_decimal("1")
    factor = operation == "modify.scale" && !axis_scale ? AIMORAProject.parse_exact_decimal(
        _required_string(attributes, "factor"; maximum_bytes = 4096)) : unit_scale
    factor_x = axis_scale ? AIMORAProject.parse_exact_decimal(
        _required_string(attributes, "factor_x"; maximum_bytes = 4096)) : nothing
    factor_y = axis_scale ? AIMORAProject.parse_exact_decimal(
        _required_string(attributes, "factor_y"; maximum_bytes = 4096)) : nothing
    rotation_degrees = operation == "modify.rotate" ? AIMORAProject.parse_exact_decimal(
        _required_string(attributes, "angle_degrees"; maximum_bytes = 4096)) :
        AIMORAProject.parse_exact_decimal("0")
    mirror = operation == "modify.mirror_horizontal" ? :horizontal :
        operation == "modify.mirror_vertical" ? :vertical : :none
    block_plan = AIMORAProject.plan_drafting_block_transform(project, action, session.view, block_ids, pivot;
        quarter_turns = operation == "modify.rotate_quarter" ? 1 : 0, scale = factor,
        scale_x = factor_x, scale_y = factor_y, rotation_degrees, mirror)
    commands = collect(block_plan.commands)
    if !isempty(geometry_ids)
        geometry_factor = axis_scale ? (factor_x, factor_y) : factor
        geometry_plan = if operation == "modify.scale"
            AIMORAProject.plan_drafting_scale(project, action, geometry_ids, pivot, geometry_factor)
        elseif operation == "modify.rotate"
            AIMORAProject.plan_drafting_rotation(project, action, geometry_ids, pivot, rotation_degrees)
        elseif operation == "modify.rotate_quarter"
            AIMORAProject.plan_drafting_quarter_rotation(project, action, geometry_ids, pivot)
        else
            AIMORAProject.plan_drafting_axis_mirror(project, action, geometry_ids, mirror,
                mirror == :vertical ? pivot.x : pivot.y)
        end
        append!(commands, geometry_plan.commands)
    end
    return AIMORAProject.plan_drafting_command_replay(project, action, commands)
end
