# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export plan_bus_section_conversion, plan_bus_section_taps, plan_bus_section_tap_move, plan_bus_section_tap_removal

# Signed zero is meaningful in stored quantities, but coincides on the drawing.
function _section_axis(value)
    q = exact_rational(value)
    return q.numerator // q.denominator
end
_section_point(p) = (_section_axis(p.x), _section_axis(p.y))

function _section_line(line, view)
    line isa DrawingEntity && line.container == view && isnothing(line.block_definition) &&
        line.kind == ProjectId("entity.line") && length(line.points) == 2 &&
        first(line.points).y == last(line.points).y && _section_point(first(line.points)) != _section_point(last(line.points)) ||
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
    positions = Set{Tuple{ProjectId,NTuple{2,Rational{BigInt}}}}()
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
        key = (tap.view, _section_point(tap.position))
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

# Only an interior crossing of two strokes is unambiguous. Never add a tap
# there, cover a conductor endpoint, or extend along a coincident stroke.
function _section_with_taps(project, line, points, terminal_offsets; extend_board, replace_unused, moving = nothing)
    a, b = line.points
    x(p) = exact_rational(p.x)
    all(p -> p.y == a.y, points) ||
        _semantic_fail(:detached_section_tap, "Keep new taps at the height of the board.")
    left, right = x(a) < x(b) ? (a,b) : (b,a)
    low = reduce((p,q) -> x(p) <= x(q) ? p : q, points; init=left)
    high = reduce((p,q) -> x(p) >= x(q) ? p : q, points; init=right)
    grows = low != left || high != right
    grows && !extend_board && _semantic_fail(:detached_section_tap,
        "Choose a point on the board line or enable board extension.")
    existing = Set(_section_point(t.position) for t in project.drawings.projections
        if t.bus_section == line.identity.id)
    fresh = filter(p -> !replace_unused || !(_section_point(p) in existing), points)
    isempty(fresh) && return line
    positions = Set(_section_point(p) for p in fresh)
    added(p) = _section_axis(p.y) == _section_axis(a.y) && (x(low) <= x(p) < x(left) || x(right) < x(p) <= x(high))
    touches(p) = added(p) || _section_point(p) in positions
    conflict() = _semantic_fail(:ambiguous_section_extension,
        "A tap or board extension conflicts with another contact or stroke. Choose a clear span and separate tap positions.")
    function check(path)
        for i in 2:length(path)
            u,v = path[i-1],path[i]
            (added(u) || added(v)) && conflict()
            if _section_axis(u.y) == _section_axis(v.y) == _section_axis(a.y)
                l,r = minmax(x(u),x(v))
                ((x(low) < x(left) && l <= x(low) && r >= x(left)) ||
                 (x(right) < x(high) && l <= x(right) && r >= x(high))) && conflict()
            end
            any(t -> _drafting_point_on_segment(t,u,v), fresh) && conflict()
        end
    end
    for entity in project.drawings.entities
        entity.container == line.container && entity.identity.id != line.identity.id &&
            entity.kind.value in ("entity.line","entity.polyline") && check(entity.points)
    end
    for route in project.drawings.routes
        route.view == line.container && check(route.points)
    end
    for projection in project.drawings.projections
        projection.view == line.container || continue
        projection.identity.id == moving && continue
        touches(projection.position) && conflict()
        isempty(projection.terminal_bindings) && continue
        isnothing(terminal_offsets) && _semantic_fail(:missing_terminal_geometry,
            "Resolve equipment terminal positions before adding taps.")
        offsets = terminal_offsets(project,projection)
        for binding in projection.terminal_bindings
            offset = offsets[binding.terminal]
            touches(DrawingCoordinate(_drafting_coordinate_sum(projection.position.x,offset.x),
                _drafting_coordinate_sum(projection.position.y,offset.y))) && conflict()
        end
    end
    grows || return line
    ends = x(a) < x(b) ? [low,high] : [high,low]
    return DrawingEntity(line.identity,line.container,line.layer,line.kind,ends,
        line.provenance; style=line.style)
end

# Only replay a resize together with the taps defining its outer endpoints.
function _section_resize_history(project, line::DrawingEntity, commands)
    id = line.identity.id
    _, current = _editable_section(project, line.container, id)
    _section_line(line, current.container)
    any(t -> t.bus_section == id, project.drawings.projections) || return false
    line.identity == current.identity && line.layer == current.layer &&
        line.provenance == current.provenance && line.style == current.style || return false
    grows = all(p -> _on_section(line, p), current.points)
    inner, outer = grows ? (current, line) : (line, current)
    all(p -> _on_section(outer, p), inner.points) || return false
    forward(stroke) = exact_rational(first(stroke.points).x) < exact_rational(last(stroke.points).x)
    forward(inner) == forward(outer) || return false
    contacts = Set{DrawingCoordinate}()
    for command in commands
        patch = command.patch
        if grows && patch isa AddDrawingRecordPatch
            tap = patch.record
        elseif !grows && patch isa RemoveDrawingRecordPatch
            tap = drawing_record(project.drawings, patch.owner)
        else
            continue
        end
        tap isa DrawingProjection && tap.bus_section == id || return false
        push!(contacts, tap.position)
    end
    return inner.points != outer.points &&
        all(p -> p in inner.points || p in contacts, outer.points)
end

function _section_plan(project, action, view, line, node_id, points;
    replace_unused = false, extend_board = false, terminal_offsets = nothing, convert = false)
    1 <= length(points) <= 64 && allunique(_section_point, points) ||
        _semantic_fail(:invalid_section_count, "Choose between one and 64 distinct tap positions.")
    commands = ProjectCommand[]
    if !convert
        replacement = _section_with_taps(project, line, points, terminal_offsets; extend_board, replace_unused)
        if replacement != line
            push!(commands, _semantic_sld_command(action,1,"extend",ReplaceDrawingRecordPatch(replacement)))
            line = replacement
        end
    end
    retained = Set{NTuple{2,Rational{BigInt}}}()
    if replace_unused
        occupied = _section_endpoints(project, view.identity.id)
        for tap in project.drawings.projections
            tap.bus_section == line.identity.id || continue
            _section_point(tap.position) in occupied && continue
            if any(p -> _section_point(p) == _section_point(tap.position), points)
                push!(retained, _section_point(tap.position))
                continue
            end
            push!(commands, _semantic_sld_command(action, length(commands)+1, "remove_tap",
                RemoveDrawingRecordPatch(tap.identity.id)))
            push!(commands, _semantic_sld_command(action, length(commands)+1, "remove_contact",
                RemoveGraphElementPatch(GraphViewProjectionElement, tap.semantic_projection)))
        end
    end
    for (i, point) in enumerate(points)
        _section_point(point) in retained && continue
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
    return _section_plan(project, action, view, line, node, unique(_section_point, points); convert = true)
end

"""Add explicit tap projections without inferring any connection from a crossing."""
function plan_bus_section_taps(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, points::AbstractVector{DrawingCoordinate};
    replace_unused::Bool = false, extend_board::Bool = false, terminal_offsets = nothing)
    view, line = _editable_section(project, view_id, line_id)
    index = findfirst(t -> t.bus_section == line_id, project.drawings.projections)
    isnothing(index) && _semantic_fail(:missing_bus_section, "Convert the board line before adding taps.")
    tap = project.drawings.projections[index]
    node = only(p.semantic_owner for p in project.graphs.view_projections if p.identity.id == tap.semantic_projection)
    return _section_plan(project, action, view, line, node, points; replace_unused, extend_board, terminal_offsets)
end

"""Place an evenly spaced run of taps in exact drawing coordinates."""
function plan_bus_section_taps(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, x::ExactDecimal, count::Int, spacing::ExactDecimal;
    replace_unused::Bool = false, extend_board::Bool = false, terminal_offsets = nothing)
    1 <= count <= 64 && (count == 1 || spacing.coefficient > 0) ||
        _semantic_fail(:invalid_section_spacing, "Choose 1–64 taps and positive spacing for multiple taps.")
    _, line = _editable_section(project, view_id, line_id)
    points = DrawingCoordinate[]
    for i in 1:count
        push!(points, DrawingCoordinate(x, first(line.points).y))
        i < count && (x = _drafting_coordinate_sum(x, spacing))
    end
    return plan_bus_section_taps(project, action, view_id, line_id, points; replace_unused, extend_board, terminal_offsets)
end

# Keep authored route endpoints fixed even when no electrical node owns the stroke.
function _section_endpoints(project, view)
    return Set(_section_point(p) for route in project.drawings.routes if route.view == view
        for p in (first(route.points), last(route.points)))
end

function _movable_section_tap(tap, endpoints, locks)
    return !isnothing(tap.bus_section) && !(_section_point(tap.position) in endpoints) &&
        !(tap.identity.id in locks) && !(tap.bus_section in locks)
end

function _editable_section_tap(project, view_id, line_id, tap_id)
    _, line = _editable_section(project, view_id, line_id)
    tap = drawing_record(project.drawings, tap_id)
    tap isa DrawingProjection && tap.view == view_id && tap.bus_section == line_id ||
        _semantic_fail(:invalid_section_tap, "Choose an unused tap on this board.")
    locks = Set(lock.owner for lock in project.drawings.locks)
    tap_id in locks && _semantic_fail(:locked_section_tap, "Unlock this tap before editing it.")
    _movable_section_tap(tap, _section_endpoints(project, view_id), locks) ||
        _semantic_fail(:occupied_section_tap, "A lead ends on this tap. Choose an unused tap.")
    return line, tap
end

"""Move one named, unoccupied board contact in its original view without changing its node.

Supply terminal_offsets(project, projection) to check bound equipment in the view.
The destination must lie on the current span and clear all other contacts and strokes.
"""
function plan_bus_section_tap_move(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, tap_id::ProjectId, x::ExactDecimal;
    terminal_offsets = nothing)
    line, tap = _editable_section_tap(project, view_id, line_id, tap_id)
    start = _section_point(tap.position)
    destination = DrawingCoordinate(x, tap.position.y)
    _section_point(destination) != start ||
        _semantic_fail(:unchanged_section_tap, "Choose a different X position.")
    _on_section(line, destination) ||
        _semantic_fail(:detached_section_tap, "Keep the new X within the existing board.")
    # Check the source too. A later stroke over a free tap must not make
    # the inverse move ambiguous.
    _section_with_taps(project, line, [tap.position, destination], terminal_offsets;
        extend_board = false, replace_unused = false, moving = tap_id)
    replacement = DrawingProjection(tap.identity, tap.view, tap.semantic_projection,
        tap.layer, destination, tap.rotation_degrees, tap.scale, tap.provenance;
        bus_section = line_id)
    # Generic replacement forbids moving a registered contact. Keep both patches
    # in a single transaction, with one inverse and no change to the graph.
    commands = [
        _semantic_sld_command(action, 1, "remove_tap", RemoveDrawingRecordPatch(tap_id)),
        _semantic_sld_command(action, 2, "restore_tap", AddDrawingRecordPatch(replacement)),
    ]
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end

function _section_tap_replay(project, action, commands, terminal_offsets)
    invalid() = _semantic_fail(:invalid_section_history, "Expected one retained board tap move.")
    length(commands) == 2 || invalid()
    remove, add = first(commands).patch, last(commands).patch
    remove isa RemoveDrawingRecordPatch && add isa AddDrawingRecordPatch &&
        add.record isa DrawingProjection || invalid()
    target = add.record
    target.identity.id == remove.owner && !isnothing(target.bus_section) || invalid()
    plan = plan_bus_section_tap_move(project, action, target.view, target.bus_section,
        remove.owner, target.position.x; terminal_offsets)
    last(plan.commands).patch.record == target || invalid()
    return plan
end

"""Remove only the drawing and view projections of one unused board tap.

Keep the board and its AC node. Supply terminal_offsets for bound equipment.
"""
function plan_bus_section_tap_removal(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, line_id::ProjectId, tap_id::ProjectId; terminal_offsets = nothing)
    line, tap = _editable_section_tap(project, view_id, line_id, tap_id)
    projections = project.drawings.projections
    any(p -> p.bus_section == line_id && p.identity.id != tap_id, projections) ||
        _semantic_fail(:last_section_tap, "Keep at least one tap on the board.")
    count(p -> p.semantic_projection == tap.semantic_projection, projections) == 1 ||
        _semantic_fail(:shared_section_tap, "This contact is shared by another projection.")
    _section_with_taps(project, line, [tap.position], terminal_offsets;
        extend_board = false, replace_unused = false, moving = tap_id)
    commands = [
        _semantic_sld_command(action, 1, "remove_tap", RemoveDrawingRecordPatch(tap_id)),
        _semantic_sld_command(action, 2, "remove_contact",
            RemoveGraphElementPatch(GraphViewProjectionElement, tap.semantic_projection)),
    ]
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end

function _section_removal_replay(project, action, forward, backward, undo, terminal_offsets)
    invalid() = _semantic_fail(:invalid_section_history, "Expected the original board tap and its contact.")
    length(forward) == length(backward) == 2 || invalid()
    contact, drawing = first(backward).patch, last(backward).patch
    contact isa AddGraphElementPatch && contact.element isa ViewProjection &&
        drawing isa AddDrawingRecordPatch && drawing.record isa DrawingProjection || invalid()
    tap = drawing.record
    !isnothing(tap.bus_section) && tap.semantic_projection == contact.element.identity.id || invalid()
    first(forward).patch == RemoveDrawingRecordPatch(tap.identity.id) &&
        last(forward).patch == RemoveGraphElementPatch(GraphViewProjectionElement, tap.semantic_projection) || invalid()

    # Check the same removal against the restored immutable snapshot for undo,
    # or the actual current pair for redo. Never accept arbitrary graph edits.
    restored = project
    if undo
        restored, _ = _apply_patch(restored, contact)
        restored, _ = _apply_patch(restored, drawing)
        verified_project(restored)
    else
        drawing_record(project.drawings, tap.identity.id) == tap &&
            contact.element in project.graphs.view_projections || invalid()
    end
    plan = plan_bus_section_tap_removal(restored, action, tap.view, tap.bus_section,
        tap.identity.id; terminal_offsets)
    undo || return plan
    commands = [
        _semantic_sld_command(action, 1, "restore_contact", contact),
        _semantic_sld_command(action, 2, "restore_tap", drawing),
    ]
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end
