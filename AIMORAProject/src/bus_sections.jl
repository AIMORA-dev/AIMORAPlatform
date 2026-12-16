# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_bus_section_conversion, plan_bus_section_taps

function _section_line(line, view)
    line isa DrawingEntity && line.container == view && isnothing(line.block_definition) &&
        line.kind == ProjectId("entity.line") && length(line.points) == 2 &&
        first(line.points).y == last(line.points).y && first(line.points) != last(line.points) ||
        _semantic_fail(:invalid_bus_section, "Choose one horizontal board line in the active model.")
    return line
end

function _on_section(line, point)
    a, b = line.points
    x = exact_rational(point.x)
    left, right = minmax(exact_rational(a.x), exact_rational(b.x))
    return point.y == a.y && left <= x <= right
end

function _validate_bus_sections(project, workspace, projections)
    any(p -> !isnothing(p.bus_section), workspace.projections) || return
    entities = _drawing_record_map(workspace.entities)
    nodes = _drawing_record_map(project.graphs.nodes)
    owners = Dict{ProjectId,ProjectId}()
    positions = Set{Tuple{ProjectId,DrawingCoordinate}}()
    for tap in workspace.projections
        isnothing(tap.bus_section) && continue
        line = _section_line(get(entities, tap.bus_section, nothing), tap.view)
        link = get(projections, tap.semantic_projection, nothing)
        node = isnothing(link) ? nothing : get(nodes, link.semantic_owner, nothing)
        !isnothing(node) && node.domain == electrical_ac_domain() && isempty(tap.terminal_bindings) &&
            get!(owners, tap.bus_section, node.identity.id) == node.identity.id ||
            _semantic_fail(:invalid_section_node, "All board taps must project the same AC node.")
        line.layer == tap.layer && _on_section(line, tap.position) ||
            _semantic_fail(:detached_section_tap, "Keep every tap on its board line and layer.")
        key = (tap.view, tap.position)
        key in positions && _semantic_fail(:duplicate_section_tap, "Choose an unoccupied tap position.")
        push!(positions, key)
    end
end

function _editable_section(project, view_id, line_id)
    workspace = project.drawings
    view = drawing_record(workspace, view_id)
    view isa DrawingView && !isnothing(view.semantic_view) && view.space == DrawingModelSpace ||
        _semantic_fail(:invalid_section_view, "Choose a model with a semantic view.")
    line = _section_line(drawing_record(workspace, line_id), view_id)
    drawing_record(workspace, line.layer).visible &&
        !any(lock -> lock.owner == line_id, workspace.locks) ||
        _semantic_fail(:locked_section, "Show and unlock the board line first.")
    return view, line
end

function _section_plan(project, action, view, line, node_id, points; replace_unused = false)
    1 <= length(points) <= 64 && allunique(points) ||
        _semantic_fail(:invalid_section_count, "Choose between one and 64 distinct tap positions.")
    commands = ProjectCommand[]
    retained = Set{DrawingCoordinate}()
    if replace_unused
        connections = Set(c.identity.id for c in project.graphs.physical_connections if c.node == node_id)
        occupied = Set(last(route.points) for route in project.drawings.routes if
            route.view == view.identity.id && route.semantic_connection in connections)
        for tap in project.drawings.projections
            tap.bus_section == line.identity.id || continue
            tap.position in occupied && continue
            if tap.position in points
                push!(retained, tap.position)
                continue
            end
            push!(commands, _semantic_sld_command(action, length(commands)+1, "remove_tap",
                RemoveDrawingRecordPatch(tap.identity.id)))
            push!(commands, _semantic_sld_command(action, length(commands)+1, "remove_contact",
                RemoveGraphElementPatch(GraphViewProjectionElement, tap.semantic_projection)))
        end
    end
    for (i, point) in enumerate(points)
        point in retained && continue
        _on_section(line, point) || _semantic_fail(:detached_section_tap, "Choose a point on the board line.")
        semantic = ViewProjection(ObjectIdentity(ProjectId(action.value * ".contact$i")),
            view.semantic_view, node_id, view.provenance)
        tap = DrawingProjection(ObjectIdentity(ProjectId(action.value * ".tap$i")), view.identity.id,
            semantic.identity.id, line.layer, point, parse_exact_decimal("0"), parse_exact_decimal("1"),
            view.provenance; bus_section = line.identity.id)
        push!(commands, _semantic_sld_command(action, i, "contact", AddGraphElementPatch(semantic)))
        push!(commands, _semantic_sld_command(action, i, "tap", AddDrawingRecordPatch(tap)))
    end
    isempty(commands) && _semantic_fail(:unchanged_section, "The board already has these taps.")
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end

"""Register an existing AC node on a graphic stroke using an explicitly chosen lead.
Only the node ends of its own routes contribute contacts. No physical connections change.
"""
function plan_bus_section_conversion(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, lead_id::ProjectId)
    view, line = _editable_section(project, view_id, line_id)
    any(t -> t.bus_section == line_id, project.drawings.projections) &&
        _semantic_fail(:existing_bus_section, "The board already has taps. Use Add taps.")
    lead = drawing_record(project.drawings, lead_id)
    connections = Dict(c.identity.id => c.node for c in project.graphs.physical_connections)
    lead isa DrawingRoute && lead.view == view_id && haskey(connections, lead.semantic_connection) &&
        drawing_record(project.drawings, lead.layer).visible && _on_section(line, last(lead.points)) ||
        _semantic_fail(:invalid_section_lead, "Choose a visible physical lead ending on this board.")
    node = connections[lead.semantic_connection]
    points = DrawingCoordinate[]
    for route in project.drawings.routes
        route.view == view_id && get(connections, route.semantic_connection, nothing) == node &&
            _on_section(line, last(route.points)) || continue
        push!(points, last(route.points))
    end
    return _section_plan(project, action, view, line, node, unique(points))
end

"""Add explicit tap projections without inferring any connection from a crossing."""
function plan_bus_section_taps(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, points::AbstractVector{DrawingCoordinate}; replace_unused::Bool = false)
    view, line = _editable_section(project, view_id, line_id)
    index = findfirst(t -> t.bus_section == line_id, project.drawings.projections)
    isnothing(index) && _semantic_fail(:missing_bus_section, "Convert the board line before adding taps.")
    tap = project.drawings.projections[index]
    node = only(p.semantic_owner for p in project.graphs.view_projections if p.identity.id == tap.semantic_projection)
    return _section_plan(project, action, view, line, node, points; replace_unused)
end

"""Place an evenly spaced run of taps in exact drawing coordinates."""
function plan_bus_section_taps(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, x::ExactDecimal, count::Int, spacing::ExactDecimal; replace_unused::Bool = false)
    1 <= count <= 64 && (count == 1 || spacing.coefficient > 0) ||
        _semantic_fail(:invalid_section_spacing, "Choose 1–64 taps and positive spacing for multiple taps.")
    _, line = _editable_section(project, view_id, line_id)
    points = DrawingCoordinate[]
    for i in 1:count
        push!(points, DrawingCoordinate(x, first(line.points).y))
        i < count && (x = _drafting_coordinate_sum(x, spacing))
    end
    return plan_bus_section_taps(project, action, view_id, line_id, points; replace_unused)
end
