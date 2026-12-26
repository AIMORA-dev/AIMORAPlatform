"""A validated, replayable semantic SLD edit against one exact project state."""
struct SemanticSldEditPlan
    base_hash::ContentDigest
    commands::CanonicalList{ProjectCommand}
    changed_owners::CanonicalList{ProjectId}
    invalidations::CanonicalList{DependencyInvalidation}
    physical_topology_changed::Bool
end

function _semantic_sld_command(
    action::ProjectId,
    index::Integer,
    role::AbstractString,
    patch::ProjectPatch,
)
    suffix = lpad(string(index), 2, '0')
    return ProjectCommand(ProjectId("$(action.value).$(role)$(suffix)"), patch)
end

function _semantic_sld_plan(
    project::CanonicalProject,
    commands::Vector{ProjectCommand};
    physical_topology_changed::Bool,
)
    isempty(commands) &&
        _semantic_fail(:empty_semantic_sld_edit, "semantic SLD edit requires at least one command")
    working = project
    effects = CommandEffect[]
    for command in commands
        working, effect = _apply_command(working, command)
        push!(effects, effect)
    end
    verified_project(working)
    return SemanticSldEditPlan(
        project_resolved_hash(project),
        CanonicalList{ProjectCommand}(commands),
        CanonicalList{ProjectId}(_unique_changed_owners(effects)),
        CanonicalList{DependencyInvalidation}(_unique_invalidations(effects)),
        physical_topology_changed,
    )
end

export plan_layout_drawing_edit, plan_layout_drawing_replay

const LayoutDrawingRecord = Union{DrawingDocument,DrawingView,DrawingSheet,DrawingViewport,
    DrawingEntity,DrawingProjection,DrawingRoute,DrawingLabel}

"""Turn a canonical layout's view changes into one revisioned drawing edit."""
function plan_layout_drawing_edit(project::CanonicalProject, action::ProjectId,
    target::DrawingWorkspace)
    before = _drawing_record_map(_drawing_records(project.drawings))
    after = _drawing_record_map(_drawing_records(target))
    patches = ProjectPatch[]
    for id in sort!(collect(union(keys(before), keys(after))); by = id -> id.value)
        old = get(before, id, nothing)
        new = get(after, id, nothing)
        old == new && continue
        record = isnothing(new) ? old : new
        record isa LayoutDrawingRecord || _semantic_fail(:unsupported_layout_record,
            "Layout must preserve authored drawing records outside its presentation scope.")
        patch = if isnothing(old)
            AddDrawingRecordPatch(new)
        elseif isnothing(new)
            RemoveDrawingRecordPatch(id)
        else
            ReplaceDrawingRecordPatch(new)
        end
        push!(patches, patch)
    end
    isempty(patches) && return nothing
    return _semantic_sld_plan(project, [
        _semantic_sld_command(action, index, "layout", patch)
        for (index, patch) in enumerate(patches)
    ]; physical_topology_changed = false)
end

"""Replay a retained layout edit through the canonical drawing patches."""
function plan_layout_drawing_replay(project::CanonicalProject, action::ProjectId, commands)
    replay = ProjectCommand[]
    for command in commands
        patch = command.patch
        record = if patch isa Union{AddDrawingRecordPatch,ReplaceDrawingRecordPatch}
            patch.record
        elseif patch isa RemoveDrawingRecordPatch
            drawing_record(project.drawings, patch.owner)
        else
            nothing
        end
        record isa LayoutDrawingRecord || _semantic_fail(:invalid_layout_history,
            "Layout history may only replay drawing records in the layout scope.")
        push!(replay, _semantic_sld_command(action, length(replay) + 1, "layout_history", patch))
    end
    return _semantic_sld_plan(project, replay; physical_topology_changed = false)
end

# Introduction of a type belongs to the first placement transaction. Undo must
# remove its declaration only after the last dependent record has gone.
struct EquipmentSchemaPatch <: ProjectPatch
    owner::ProjectId
    schema::SemanticSchema
    install::Bool
end
_inverse_patch(p::EquipmentSchemaPatch, ::CanonicalProject) = EquipmentSchemaPatch(p.owner, p.schema, !p.install)
_patch_signature(p::EquipmentSchemaPatch) = "equipment-schema:$(p.owner.value):$(p.schema.identity.uuid):$(p.install)"
_declared_patch_effect(::CanonicalProject, p::EquipmentSchemaPatch) = _record_effect(p.owner)

function _apply_patch(project::CanonicalProject, patch::EquipmentSchemaPatch)
    existing = project.registry
    schema = patch.schema
    if patch.install
        any(item -> item.identity == schema.identity, existing.schemas) &&
            _semantic_fail(:duplicate_equipment_schema, "The equipment declaration already exists.")
        registry = register_schema(existing, schema)
    else
        schema in existing.schemas && !any(record -> record.schema == schema.identity, project.records) ||
            _semantic_fail(:equipment_schema_in_use, "Only an unused placement declaration can be removed.")
        registry = SemanticSchemaRegistry(collect(existing.namespaces),
            SemanticSchema[item for item in existing.schemas if item != schema])
    end
    updated = CanonicalProject(project.metadata, registry, project.units, collect(project.records),
        project.graphs, project.asset_library, project.hierarchy, project.control_system,
        project.event_scenarios, project.orchestration, ProjectUnverified, project.drawings)
    return updated, _record_effect(patch.owner)
end

"""Plan placement of one Julia-owned asset and its view projection without deriving topology."""
function plan_equipment_placement(
    project::CanonicalProject,
    action::ProjectId,
    asset::CanonicalAsset,
    ports::AbstractVector{SemanticPort},
    semantic_projection::ViewProjection,
    drawing_projection::DrawingProjection;
    record::Union{Nothing,CanonicalRecord} = nothing,
    declaration::Union{Nothing,SemanticSchema} = nothing,
)
    isempty(ports) && _semantic_fail(
        :equipment_without_ports,
        "semantic equipment placement requires at least one explicit typed port",
    )
    all(port -> port.owner == asset.identity.id, ports) || _semantic_fail(
        :equipment_port_owner_mismatch,
        "placed equipment ports must explicitly name the placed asset",
    )
    semantic_projection.semantic_owner == asset.identity.id || _semantic_fail(
        :equipment_projection_owner_mismatch,
        "equipment view projection must explicitly name the placed asset",
    )
    drawing_projection.semantic_projection == semantic_projection.identity.id || _semantic_fail(
        :drawing_projection_owner_mismatch,
        "drawing projection must explicitly name the semantic view projection",
    )
    commands = ProjectCommand[]
    if !isnothing(declaration)
        !isnothing(record) && record.schema == declaration.identity ||
            _semantic_fail(:equipment_schema_mismatch, "The declaration must describe the placed record.")
        push!(commands, _semantic_sld_command(action, 1, "schema",
            EquipmentSchemaPatch(asset.identity.id, declaration, true)))
    end
    if !isnothing(record)
        record.identity.id == asset.identity.id ||
            _semantic_fail(:equipment_record_identity_mismatch, "The equipment record must belong to the placed asset.")
        push!(commands, _semantic_sld_command(action, 1, "record", AddRecordPatch(record)))
    end
    push!(commands, _semantic_sld_command(action, length(commands) + 1, "asset", AddAssetPatch(asset)))
    for (index, port) in enumerate(ports)
        push!(commands, _semantic_sld_command(action, index + 1, "port", AddGraphElementPatch(port)))
    end
    projection_index = length(commands) + 1
    push!(commands, _semantic_sld_command(
        action,
        projection_index,
        "semantic_projection",
        AddGraphElementPatch(semantic_projection),
    ))
    push!(commands, _semantic_sld_command(
        action,
        projection_index + 1,
        "drawing_projection",
        AddDrawingRecordPatch(drawing_projection),
    ))
    return _semantic_sld_plan(project, commands; physical_topology_changed = true)
end

const _APPARENT_POWER_NAMEPLATE_PATH = FieldPath("nameplate.rating")

function _editable_engineering_field(asset::CanonicalAsset, property::AssetProperty)
    value = property.value
    value isa PhysicalValue{ScalarQuantity} && isnothing(value.uncertainty) &&
        value.quantity.value isa ExactDecimal && isnothing(value.quantity.base) &&
        value.quantity.orientation == OrientationScalar || return nothing
    if property.path == _APPARENT_POWER_NAMEPLATE_PATH && value.quantity.unit == UnitId("MVA")
        return (label = "Rated apparent power (MVA)", description = "apparent power rating",
            invalid = :invalid_apparent_power_rating)
    end
    if asset.asset_type in (_series_rlc_type(_SERIES_RLC_TYPES.branch), _series_rlc_type("asset.resistor")) &&
        property.path == _SERIES_RESISTANCE_PATH && value.quantity.unit == UnitId("ohm")
        return (label = "Series resistance (Ω)", description = "series resistance",
            invalid = :invalid_series_resistance)
    end
    if asset.asset_type == _series_rlc_type("asset.ac_induction_motor") &&
        property.path == FieldPath("nameplate.output") && value.quantity.unit == UnitId("W")
        return (label = "Rated shaft output (W)", description = "rated shaft output", invalid = :invalid_motor_output)
    end
    if asset.asset_type in (_series_rlc_type("asset.power_cable"), _series_rlc_type("asset.ac_power_cable"),
            _series_rlc_type("equipment.network.cable")) &&
        property.path == FieldPath("electrical.length") && value.quantity.unit == UnitId("m")
        return (label = "Cable length (m)", description = "cable length", invalid = :invalid_cable_length)
    end
    return nothing
end

function _plan_equipment_placement_replay(project::CanonicalProject, action::ProjectId, commands)
    replay = ProjectCommand[]
    for command in commands
        patch = command.patch
        allowed = if patch isa Union{EquipmentSchemaPatch,AddRecordPatch,RemoveRecordPatch,AddAssetPatch,RemoveAssetPatch}
            true
        elseif patch isa AddGraphElementPatch
            patch.element isa Union{SemanticPort,ViewProjection}
        elseif patch isa RemoveGraphElementPatch
            patch.kind in (GraphPortElement, GraphViewProjectionElement)
        elseif patch isa ConnectGraphPatch
            patch.connection isa PhysicalConnection
        elseif patch isa DisconnectGraphPatch
            patch.kind == PhysicalConnectionElement
        elseif patch isa AddDrawingRecordPatch
            patch.record isa Union{DrawingProjection,DrawingRoute,DrawingLabel}
        elseif patch isa RemoveDrawingRecordPatch
            drawing_record(project.drawings, patch.owner) isa Union{DrawingProjection,DrawingRoute,DrawingLabel}
        else
            false
        end
        allowed || _semantic_fail(:invalid_equipment_history, "History may only replay the retained placement.")
        push!(replay, _semantic_sld_command(action, length(replay) + 1, "equipment_history", patch))
    end
    return _semantic_sld_plan(project, replay; physical_topology_changed = true)
end

function _has_designator(project::CanonicalProject, owner::ProjectId)
    record = project_record(project, owner)
    return any(field -> field.name == "name" && field.value isa String, record.fields)
end

function _checked_equipment_name(text::AbstractString)
    name = String(text)
    1 <= ncodeunits(name) <= 64 && strip(name) == name && !any(iscntrl, name) &&
        !occursin('\\', name) || _semantic_fail(:invalid_designator,
            "Enter a single plain designator of up to 64 bytes without edge spaces.")
    return name
end

function _plan_designator_edit(project::CanonicalProject, action::ProjectId,
    owner::ProjectId, text::AbstractString; display_name::Bool = false)
    asset = canonical_asset(project, owner)
    _has_designator(project, owner) || _semantic_fail(:missing_designator,
        "This equipment has no editable designator.")
    name = _checked_equipment_name(text)
    if display_name
        previous = _field_by_name(project_record(project, owner), "display_name")
        !isnothing(previous) && previous.value isa String ||
            _semantic_fail(:missing_display_name, "This equipment does not declare a display name.")
        previous.value == name && return nothing
        command = _semantic_sld_command(action, 1, "display_name",
            SetRecordFieldPatch(owner, CanonicalField("display_name", name)))
        return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
    end
    name == _circuit_device_name(project, asset) && return nothing
    any(other -> other.identity.id != owner &&
        lowercase(_circuit_device_name(project, other)) == lowercase(name),
        project.asset_library.assets) && _semantic_fail(:duplicate_designator,
            "Choose a designator that is not already in use.")
    command = _semantic_sld_command(action, 1, "designator",
        SetRecordFieldPatch(owner, CanonicalField("name", name)))
    return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
end

function _plan_engineering_field_edit(project::CanonicalProject, action::ProjectId,
    owner::ProjectId, path::FieldPath, text::AbstractString)
    asset = canonical_asset(project, owner)
    index = findfirst(property -> property.path == path, asset.common)
    spec = isnothing(index) ? nothing : _editable_engineering_field(asset, asset.common[index])
    isnothing(spec) && _semantic_fail(:unsupported_engineering_field,
        "This asset does not declare the requested editable field in its supported unit.")
    previous = asset.common[index].value
    exact = parse_exact_decimal(strip(text))
    exact.coefficient > 0 || _semantic_fail(spec.invalid,
        "The $(spec.description) must be greater than zero.")
    exact == previous.quantity.value && return nothing
    provenance = ProvenanceSource(ProjectId(action.value * ".input"),
        "User-entered $(spec.description)", previous.provenance.licence)
    quantity = ScalarQuantity(exact, previous.quantity.unit, previous.quantity.orientation)
    property = AssetProperty(path, PhysicalValue(quantity, provenance), provenance)
    command = _semantic_sld_command(action, 1, "engineering_value", SetAssetCommonPropertyPatch(owner, property))
    return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
end

function _plan_engineering_field_replay(project::CanonicalProject, action::ProjectId, commands)
    length(commands) == 1 || _semantic_fail(:invalid_rating_history, "Expected one retained engineering edit.")
    patch = only(commands).patch
    if patch isa SetRecordFieldPatch && patch.field.name in ("name", "display_name") && patch.field.value isa String
        canonical_asset(project, patch.owner)
        _has_designator(project, patch.owner) || _semantic_fail(:invalid_rating_history,
            "The retained designator has no equipment field.")
        command = _semantic_sld_command(action, 1, "designator_history", patch)
        return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
    end
    patch isa SetAssetCommonPropertyPatch &&
        !isnothing(_editable_engineering_field(canonical_asset(project, patch.owner), patch.property)) ||
        _semantic_fail(:invalid_rating_history, "History may only replay the retained engineering edit.")
    command = _semantic_sld_command(action, 1, "engineering_history", patch)
    return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
end

"""Plan explicit port-to-node connections and display routes; coordinates never imply connectivity."""
function plan_typed_conductor(
    project::CanonicalProject,
    action::ProjectId,
    node::GraphNode,
    connections::AbstractVector{PhysicalConnection},
    routes::AbstractVector{DrawingRoute};
    junction_projection::Union{Nothing,Tuple{ViewProjection,DrawingProjection}} = nothing,
)
    existing_node = findfirst(item -> item.identity.id == node.identity.id, project.graphs.nodes)
    length(connections) >= (isnothing(existing_node) ? 2 : 1) || _semantic_fail(
        :insufficient_conductor_connections,
        "A new conductor requires two terminals and an existing junction requires one new terminal.",
    )
    all(connection -> connection.node == node.identity.id, connections) || _semantic_fail(
        :conductor_node_mismatch,
        "every conductor connection must explicitly name the supplied node",
    )
    port_ids = getfield.(connections, :port)
    length(port_ids) == length(unique(port_ids)) || _semantic_fail(
        :duplicate_conductor_port,
        "a conductor edit repeats a semantic port",
    )
    connection_ids = Set(getfield.(getfield.(connections, :identity), :id))
    route_connections = ProjectId[]
    for route in routes
        isnothing(route.semantic_connection) && _semantic_fail(
            :drafting_route_without_connection,
            "semantic conductor routes require explicit physical connection identities",
        )
        push!(route_connections, route.semantic_connection)
    end
    (Set(route_connections) == connection_ids &&
     length(route_connections) == length(connection_ids)) || _semantic_fail(
        :conductor_route_mismatch,
        "each explicit physical connection requires exactly one display route",
    )

    commands = ProjectCommand[]
    if isnothing(existing_node)
        push!(commands, _semantic_sld_command(action, 1, "node", AddGraphElementPatch(node)))
    elseif project.graphs.nodes[existing_node] != node
        _semantic_fail(
            :junction_identity_conflict,
            "junction identity already resolves to a different physical node",
        )
    end
    if !isnothing(junction_projection)
        semantic_projection, drawing_projection = junction_projection
        semantic_projection.semantic_owner == node.identity.id &&
            drawing_projection.semantic_projection == semantic_projection.identity.id ||
            _semantic_fail(:conductor_projection_mismatch, "junction projections must identify the conductor node")
        push!(commands, _semantic_sld_command(action, length(commands) + 1,
            "junction_projection", AddGraphElementPatch(semantic_projection)))
        push!(commands, _semantic_sld_command(action, length(commands) + 1,
            "junction_drawing", AddDrawingRecordPatch(drawing_projection)))
    end
    for connection in connections
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "connection",
            ConnectGraphPatch(connection),
        ))
    end
    for route in routes
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "route",
            AddDrawingRecordPatch(route),
        ))
    end
    return _semantic_sld_plan(project, commands; physical_topology_changed = true)
end

"""Plan an ordinary direct conductor from two explicit compatible physical ports."""
function _plan_direct_conductor(project::CanonicalProject, action::ProjectId, view::DrawingView,
    layer::ProjectId, port_ids::AbstractVector{ProjectId}, points::AbstractVector{DrawingCoordinate};
    common_contacts::AbstractVector{ProjectId} = ProjectId[])
    length(port_ids) == 2 && length(unique(port_ids)) == 2 ||
        _semantic_fail(:invalid_direct_conductor_ports, "Choose two distinct registered terminals.")
    length(points) >= 2 && all(left != right for (left, right) in zip(points, Iterators.drop(points, 1))) ||
        _semantic_fail(:invalid_direct_conductor_geometry, "Choose distinct consecutive conductor points.")
    junctions = Dict(node.identity.id => node for node in project.graphs.nodes)
    # A resolved busbar exposes several independently routed contacts of one
    # electrical node. Only an explicit selected contact can extend that node.
    shared = nothing
    if !isempty(common_contacts)
        selected = intersect(port_ids,common_contacts)
        length(selected) == 1 && length(common_contacts) > 1 && allunique(common_contacts) ||
            _semantic_fail(:invalid_bus_contacts, "Choose one named busbar tap and a separate terminal.")
        contact = _find_port(project.graphs,only(selected))
        owned = [p for p in project.graphs.ports if p.owner == contact.owner && p.domain.family == PhysicalGraph]
        Set(p.identity.id for p in owned) == Set(common_contacts) &&
            all(p -> p.domain == contact.domain && p.carriers == contact.carriers, owned) ||
            _semantic_fail(:invalid_bus_contacts,"Resolve the busbar terminal associations first.")
        existing = Set(c.node for c in project.graphs.physical_connections if c.port in common_contacts)
        length(existing) <= 1 || _semantic_fail(:ambiguous_bus_node,
            "The taps of this busbar have different nodes. Resolve the connections before wiring.")
        isempty(existing) || (shared = junctions[only(existing)])
    end
    if count(id -> haskey(junctions, id), port_ids) == 1
        node_first = haskey(junctions, first(port_ids))
        junction = junctions[port_ids[node_first ? 1 : 2]]
        isnothing(shared) || shared.identity == junction.identity ||
            _semantic_fail(:different_bus_node,"This junction belongs to another node. Choose an open terminal.")
        port = _find_port(project.graphs, port_ids[node_first ? 2 : 1])
        port.domain == junction.domain && port.carriers == junction.carriers ||
            _semantic_fail(:incompatible_direct_conductor_ports, "Choose a terminal compatible with the junction.")
        any(connection -> connection.port == port.identity.id, project.graphs.physical_connections) &&
            _semantic_fail(:connected_direct_conductor_port, "The selected terminal already has a connection.")
        connection = PhysicalConnection(ObjectIdentity(ProjectId(action.value * ".connection")),
            port.identity.id, junction.identity.id, [CarrierMapping(carrier, carrier) for carrier in port.carriers],
            view.provenance)
        route = DrawingRoute(ObjectIdentity(ProjectId(action.value * ".route")),
            view.identity.id, layer, node_first ? reverse(collect(points)) : collect(points),
            view.provenance; semantic_connection = connection.identity.id)
        return plan_typed_conductor(project, action, junction, [connection], [route])
    end
    from, to = [_find_port(project.graphs, id) for id in port_ids]
    from.domain in (electrical_ac_domain(), electrical_dc_domain()) &&
        from.domain == to.domain && from.carriers == to.carriers ||
        _semantic_fail(:incompatible_direct_conductor_ports,
            "A direct conductor requires terminals with the same electrical domain and carrier identities.")
    any(connection -> connection.port in port_ids, project.graphs.physical_connections) &&
        _semantic_fail(:connected_direct_conductor_port,
            "Choose unconnected terminals. Joining an existing node requires a separate operation.")
    isnothing(view.semantic_view) && _semantic_fail(:missing_direct_conductor_view,
        "This drawing view has no registered semantic view for electrical topology.")
    domain, carriers = from.domain, collect(from.carriers)
    provenance = view.provenance
    node_id = isnothing(shared) ? ProjectId(action.value * ".node") : shared.identity.id
    nominal_level = isnothing(from.nominal_level) ? to.nominal_level : from.nominal_level
    node = isnothing(shared) ? GraphNode(ObjectIdentity(node_id), domain, carriers, provenance; nominal_level) : shared
    if length(points) == 2
        from_x, to_x = exact_rational(first(points).x), exact_rational(last(points).x)
        from_y, to_y = exact_rational(first(points).y), exact_rational(last(points).y)
        x, y = from_x + to_x, from_y + to_y
        midpoint = DrawingCoordinate(x.numerator // (2 * x.denominator),
            y.numerator // (2 * y.denominator))
        route_points = ([first(points), midpoint], [last(points), midpoint])
    else
        route_points = (collect(points[1:2]), reverse(collect(points[2:end])))
    end
    junction = last(first(route_points))
    semantic_projection = ViewProjection(ObjectIdentity(ProjectId(action.value * ".junction_projection")),
        view.semantic_view, node_id, provenance)
    drawing_projection = DrawingProjection(ObjectIdentity(ProjectId(action.value * ".junction_drawing")),
        view.identity.id, semantic_projection.identity.id, layer, junction,
        parse_exact_decimal("0"), parse_exact_decimal("1"), provenance)
    connections = [PhysicalConnection(ObjectIdentity(ProjectId(action.value * ".connection" * string(index))),
        port, node_id, [CarrierMapping(carrier, carrier) for carrier in carriers], provenance)
        for (index, port) in enumerate(port_ids)]
    routes = [DrawingRoute(ObjectIdentity(ProjectId(action.value * ".route" * string(index))),
        view.identity.id, layer, route_points[index], provenance;
        semantic_connection = connection.identity.id) for (index, connection) in enumerate(connections)]
    return plan_typed_conductor(project, action, node, connections, routes;
        junction_projection = isempty(common_contacts) ? (semantic_projection, drawing_projection) : nothing)
end

function _plan_direct_conductor_replay(project::CanonicalProject, action::ProjectId, commands; projection_only = false)
    replay = ProjectCommand[]
    for command in commands
        patch = command.patch
        allowed = if patch isa AddGraphElementPatch
            patch.element isa Union{GraphNode,ViewProjection}
        elseif patch isa RemoveGraphElementPatch
            patch.kind in (GraphNodeElement, GraphViewProjectionElement)
        elseif patch isa ConnectGraphPatch
            patch.connection isa PhysicalConnection
        elseif patch isa DisconnectGraphPatch
            patch.kind == PhysicalConnectionElement
        elseif patch isa AddDrawingRecordPatch
            patch.record isa Union{DrawingRoute,DrawingProjection}
        elseif patch isa RemoveDrawingRecordPatch
            drawing_record(project.drawings, patch.owner) isa Union{DrawingRoute,DrawingProjection}
        else
            false
        end
        if projection_only
            allowed = (patch isa AddGraphElementPatch && patch.element isa ViewProjection) ||
                (patch isa RemoveGraphElementPatch && patch.kind == GraphViewProjectionElement) ||
                (patch isa AddDrawingRecordPatch && patch.record isa DrawingProjection) ||
                (patch isa RemoveDrawingRecordPatch && drawing_record(project.drawings, patch.owner) isa DrawingProjection) ||
                (patch isa ReplaceDrawingRecordPatch && patch.record isa DrawingEntity &&
                    _section_resize_history(project, patch.record, commands))
        end
        allowed || _semantic_fail(:invalid_conductor_history, "History may only replay the retained conductor edit.")
        push!(replay, _semantic_sld_command(action, length(replay) + 1, "conductor_history", patch))
    end
    return _semantic_sld_plan(project, replay; physical_topology_changed = !projection_only)
end


function _plan_drawing_replacement(
    project::CanonicalProject,
    action::ProjectId,
    role::String,
    replacement::CanonicalDrawingRecord,
)
    return _semantic_sld_plan(
        project,
        [_semantic_sld_command(action, 1, role, ReplaceDrawingRecordPatch(replacement))];
        physical_topology_changed = false,
    )
end

"""Plan a view-only equipment or busbar projection edit."""
plan_projection_edit(
    project::CanonicalProject,
    action::ProjectId,
    replacement::DrawingProjection,
) = _plan_drawing_replacement(project, action, "projection", replacement)

# Only the approach changes. Adjacent segments can meet at their shared
# vertex, but no new segment may retrace or touch the rest of the same route.
function _clear_terminal_approach(points, automatic_elbow)
    for i in 1:(automatic_elbow ? 2 : 1)
        a, b = points[i], points[i + 1]
        for j in (i + 1):(length(points) - 1)
            c, d = points[j], points[j + 1]
            if j == i + 1
                (_drafting_point_on_segment(d, a, b) ||
                    _drafting_point_on_segment(a, c, d)) && return false
            elseif _drafting_segments_contact(a, b, c, d)
                return false
            end
        end
    end
    return true
end

function _route_with_moved_terminal(route::DrawingRoute, terminal::DrawingCoordinate)
    points = collect(route.points)
    previous = points[1]
    # Rebuild only the approach created by the previous move. A grip edit
    # creates an authored route, even when it resembles an automatic elbow.
    lead = points[2]
    route.automatic_elbow && deleteat!(points, 2)
    next = points[2]
    terminal == next && _semantic_fail(:degenerate_conductor_route,
        "Moving the terminal would collapse its route into the adjacent point.")
    vertical = previous.x == lead.x
    automatic_elbow = (vertical || previous.y == lead.y) &&
        terminal.x != next.x && terminal.y != next.y
    points[1] = terminal
    if automatic_elbow
        vertical_first = DrawingCoordinate(terminal.x, next.y)
        horizontal_first = DrawingCoordinate(next.x, terminal.y)
        insert!(points, 2, vertical ? vertical_first : horizontal_first)
        if !_clear_terminal_approach(points, true)
            points[2] = vertical ? horizontal_first : vertical_first
        end
    end
    _clear_terminal_approach(points, automatic_elbow) ||
        _semantic_fail(:conductor_route_self_contact,
            "Moving this terminal would cross or retrace its own lead. Choose another position or move the route bends first.")
    return DrawingRoute(route.identity, route.view, route.layer, points, route.provenance;
        semantic_connection = route.semantic_connection, style = route.style, automatic_elbow)
end

function _projection_terminal_connections(project::CanonicalProject, projection::DrawingProjection)
    terminals = Set(binding.terminal for binding in projection.terminal_bindings)
    return Dict(connection.identity.id => connection.port
        for connection in project.graphs.physical_connections if connection.port in terminals)
end

function _same_route_binding(original::DrawingRoute, replacement::DrawingRoute)
    return original.identity == replacement.identity && original.view == replacement.view &&
        original.layer == replacement.layer && original.style == replacement.style &&
        original.provenance == replacement.provenance &&
        original.semantic_connection == replacement.semantic_connection
end

"""Translate an equipment projection and its explicitly bound conductor endpoints."""
function plan_projection_edit(project::CanonicalProject, action::ProjectId,
    projection::DrawingProjection, start::DrawingCoordinate, destination::DrawingCoordinate;
    terminal_offsets::AbstractDict{ProjectId,DrawingCoordinate} = Dict{ProjectId,DrawingCoordinate}())
    start == destination && _semantic_fail(:noop_projection_edit,
        "projection movement requires a changed destination")
    delta = DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-start.x.coefficient, start.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-start.y.coefficient, start.y.exponent)),
    )
    replacement = DrawingProjection(projection.identity, projection.view,
        projection.semantic_projection, projection.layer,
        translate_drawing_coordinate(projection.position, delta), projection.rotation_degrees,
        projection.scale, projection.provenance; terminal_bindings = collect(projection.terminal_bindings))
    return _plan_attached_projection(project, action, projection, replacement, terminal_offsets)
end

"""Rotate equipment about a drawing pivot using the registered anchors for its new orientation."""
function plan_projection_rotation(project::CanonicalProject, action::ProjectId,
    projection::DrawingProjection, pivot::DrawingCoordinate, degrees::ExactDecimal, resolve_offsets)
    angle = exact_rational(degrees)
    isone(angle.denominator) && iszero(mod(angle.numerator, 90)) ||
        _semantic_fail(:unsupported_projection_rotation, "Equipment requires a registered quarter-turn rotation.")
    turns = Int(mod(angle.numerator, 360)) ÷ 90
    iszero(turns) && _semantic_fail(:noop_projection_edit, "Rotation angle has no effect.")
    position = projection.position
    for _ in 1:turns
        position = _quarter_rotated_drafting_point(position, pivot)
    end
    current = exact_rational(projection.rotation_degrees)
    isone(current.denominator) || _semantic_fail(:unsupported_projection_rotation,
        "The current equipment orientation is not a registered quarter turn.")
    rotation = parse_exact_decimal(string(mod(current.numerator + 90 * turns, 360)))
    replacement = DrawingProjection(projection.identity, projection.view,
        projection.semantic_projection, projection.layer, position, rotation,
        projection.scale, projection.provenance; terminal_bindings = collect(projection.terminal_bindings))
    return _plan_attached_projection(project, action, projection, replacement, resolve_offsets(project, replacement))
end

"""Resize one drawing representation and its attached leads without changing the equipment."""
function plan_projection_scale(project::CanonicalProject, action::ProjectId,
    projection::DrawingProjection, pivot::DrawingCoordinate, factor::ExactDecimal, resolve_offsets)
    factor.coefficient > 0 || _semantic_fail(:invalid_projection_scale, "Symbol size requires a positive factor.")
    exact_rational(factor) == ExactRational(1) && _semantic_fail(:noop_projection_edit, "The size is unchanged.")
    scale = _drafting_decimal_product(projection.scale,factor)
    replacement = DrawingProjection(projection.identity,projection.view,projection.semantic_projection,
        projection.layer,_scaled_drafting_point(projection.position,pivot,factor),projection.rotation_degrees,
        scale,projection.provenance; terminal_bindings=collect(projection.terminal_bindings))
    return _plan_attached_projection(project,action,projection,replacement,resolve_offsets(project,replacement))
end

# Bound equipment captions follow the symbol. Off-sheet references stay at the sheet edge.
function _attached_captions(project, projection, replacement)
    projection.position == replacement.position && projection.scale == replacement.scale && return DrawingLabel[]
    owners = [item.semantic_owner for item in project.graphs.view_projections
        if item.identity.id == projection.semantic_projection]
    length(owners) == 1 || return DrawingLabel[]
    owner = only(owners)
    terminal = any(asset -> asset.identity.id == owner && !isnothing(terminal_kind(asset)),
        project.asset_library.assets)
    labels = [label for label in project.drawings.labels if label.view == projection.view &&
        label.bound_owner == owner && (label.bound_field in ("designator", "nameplate", "electrical_values") ||
            (terminal && label.bound_field in ("terminal_caption", "conductor_result")))]
    isempty(labels) && return DrawingLabel[]
    representations = Set(item.identity.id for item in project.graphs.view_projections
        if item.semantic_owner == owner)
    any(other -> other.view == projection.view && other.identity.id != projection.identity.id &&
        other.semantic_projection in representations, project.drawings.projections) &&
        _semantic_fail(:ambiguous_projection_caption,
            "The same equipment appears twice in this view. Resolve the shared captions before moving or sizing it.")
    function number(value)
        q = exact_rational(value)
        return q.numerator // q.denominator
    end
    ratio = number(replacement.scale) / number(projection.scale)
    anchored(x,old,new) = number(new) + (number(x) - number(old)) * ratio
    anchor(point) = DrawingCoordinate(anchored(point.x,projection.position.x,replacement.position.x),
        anchored(point.y,projection.position.y,replacement.position.y))
    return [DrawingLabel(label.identity, label.view, label.layer,
        anchor(label.anchor), label.text, label.provenance;
        style = label.style, bound_owner = owner, bound_field = label.bound_field)
        for label in labels]
end

function _plan_attached_projection(project, action, projection, replacement, terminal_offsets)
    isempty(projection.terminal_bindings) && return plan_projection_edit(project, action, replacement)
    connections = _projection_terminal_connections(project, projection)
    other_terminals = Set(binding.terminal
        for other in project.drawings.projections
        if other.view == projection.view && other.identity.id != projection.identity.id
        for binding in other.terminal_bindings)
    commands = [_semantic_sld_command(action, 1, "projection", ReplaceDrawingRecordPatch(replacement))]
    for caption in _attached_captions(project, projection, replacement)
        push!(commands, _semantic_sld_command(action, length(commands) + 1,
            "caption", ReplaceDrawingRecordPatch(caption)))
    end
    for route in project.drawings.routes
        route.view == projection.view && haskey(connections, route.semantic_connection) || continue
        terminal_id = connections[route.semantic_connection]
        terminal_id in other_terminals && _semantic_fail(:ambiguous_projection_terminal,
            "Terminal $(terminal_id.value) has more than one visual projection in this view.")
        offset = get(terminal_offsets, terminal_id, nothing)
        isnothing(offset) && _semantic_fail(:projection_terminal_anchor_required,
            "The registered visual anchor for terminal $(terminal_id.value) is required to move its route.")
        terminal = translate_drawing_coordinate(replacement.position, offset)
        first(route.points) == terminal && continue
        if replacement.scale != projection.scale
            # Keep the first lead on its original side of the adjacent bend or junction.
            previous, adjacent = route.points[1], route.points[2]
            component(a,b,c) = (exact_rational(b) - exact_rational(a)) *
                (exact_rational(b) - exact_rational(c))
            travel = component(previous.x, adjacent.x, terminal.x) +
                component(previous.y, adjacent.y, terminal.y)
            travel.numerator > 0 || _semantic_fail(:invalid_scaled_lead,
                "Sizing would collapse or reverse the lead at $(terminal_id.value). Choose a smaller factor or move its bend first.")
        end
        updated_route = _route_with_moved_terminal(route, terminal)
        push!(commands, _semantic_sld_command(action, length(commands) + 1,
            "route", ReplaceDrawingRecordPatch(updated_route)))
    end
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end

function _plan_projection_history(project::CanonicalProject, action::ProjectId, commands, projection)
    connections = _projection_terminal_connections(project, projection)
    current = drawing_record(project.drawings, projection.identity.id)
    captions = _attached_captions(project, current, projection)
    replay = ProjectCommand[]
    for command in commands
        patch = command.patch
        patch isa ReplaceDrawingRecordPatch || _semantic_fail(:invalid_projection_history,
            "Projection history may only replace the moved projection and its attached routes.")
        replacement = patch.record
        if replacement isa DrawingProjection
            replacement.identity == projection.identity || _semantic_fail(:invalid_projection_history,
                "Projection history requires one moved projection.")
        elseif replacement isa DrawingLabel
            replacement in captions || _semantic_fail(:invalid_projection_history,
                "Projection history may only translate bound captions with the symbol.")
        else
            replacement isa DrawingRoute && replacement.view == projection.view &&
                haskey(connections, replacement.semantic_connection) ||
                _semantic_fail(:invalid_projection_history,
                    "Projection history may only restore routes attached to the moved projection.")
            original = drawing_record(project.drawings, replacement.identity.id)
            original isa DrawingRoute && _same_route_binding(original, replacement) ||
                _semantic_fail(:invalid_projection_history,
                    "Projection history may not change route ownership or connectivity.")
        end
        push!(replay, _semantic_sld_command(action, length(replay) + 1, "projection_history", patch))
    end
    return _semantic_sld_plan(project, replay; physical_topology_changed = false)
end

"""Plan a view-only conductor-handle edit without changing its bound connection."""
plan_conductor_route_edit(
    project::CanonicalProject,
    action::ProjectId,
    replacement::DrawingRoute,
) = _plan_drawing_replacement(project, action, "route", replacement)

export plan_conductor_route_grip

"""Validate a route-shape replacement without detaching terminals or changing bindings."""
function _plan_conductor_route_shape(project::CanonicalProject, action::ProjectId,
    replacement::DrawingRoute)
    original = drawing_record(project.drawings, replacement.identity.id)
    original isa DrawingRoute && !isnothing(original.semantic_connection) ||
        _semantic_fail(:unsupported_conductor_route, "Choose an existing model-bound connection route.")
    original.identity == replacement.identity && original.view == replacement.view &&
        original.layer == replacement.layer && original.style == replacement.style &&
        original.provenance == replacement.provenance &&
        original.semantic_connection == replacement.semantic_connection ||
        _semantic_fail(:conductor_route_binding_change,
            "Route-shape editing must preserve identity, view, layer, style and connection ownership.")
    first(original.points) == first(replacement.points) &&
        last(original.points) == last(replacement.points) ||
        _semantic_fail(:conductor_route_terminal_move,
            "Connection endpoints are attached to terminals; edit intermediate route bends instead.")
    original.points != replacement.points ||
        _semantic_fail(:unchanged_conductor_route, "Choose a changed route shape.")
    all(index -> replacement.points[index] != replacement.points[index + 1],
        1:(length(replacement.points) - 1)) ||
        _semantic_fail(:degenerate_conductor_route, "Adjacent route vertices must remain distinct.")
    plan = plan_conductor_route_edit(project, action, replacement)
    edited = replay_commands(project, collect(plan.commands))
    project_physics_hash(edited) == project_physics_hash(project) ||
        _semantic_fail(:conductor_route_physics_change, "Route editing cannot change the physical model.")
    return plan
end

"""Edit one connection bend with exact coordinates, preserving attached endpoints."""
function plan_conductor_route_grip(project::CanonicalProject, action::ProjectId,
    view::ProjectId, owner::ProjectId, operation::Symbol, index::Int,
    destination::DrawingCoordinate, origin::Union{Nothing,DrawingCoordinate} = nothing;
    merge_adjacent::Bool = false)
    route = drawing_record(project.drawings, owner)
    route isa DrawingRoute && !isnothing(route.semantic_connection) && route.view == view ||
        _semantic_fail(:unsupported_conductor_route, "Choose a model-bound route in the active view.")
    points = collect(route.points)
    if operation == :insert
        1 <= index < length(points) ||
            _semantic_fail(:invalid_route_segment, "Choose an existing route segment.")
        insert!(points, index + 1, destination)
    elseif operation == :segment
        1 < index && index + 1 < length(points) ||
            _semantic_fail(:conductor_route_terminal_move,
                "Move an interior segment; terminal-attached segments cannot detach their endpoints.")
        isnothing(origin) && _semantic_fail(:missing_route_origin, "Segment movement requires its original position.")
        delta = DrawingCoordinate(
            _drafting_coordinate_sum(destination.x, ExactDecimal(-origin.x.coefficient, origin.x.exponent)),
            _drafting_coordinate_sum(destination.y, ExactDecimal(-origin.y.coefficient, origin.y.exponent)))
        points[index] = _translated_drafting_point(points[index], delta)
        points[index + 1] = _translated_drafting_point(points[index + 1], delta)
    elseif operation in (:move, :remove)
        1 < index < length(points) ||
            _semantic_fail(:conductor_route_terminal_move,
                "Connection endpoints are attached to terminals; edit intermediate route bends instead.")
        if operation == :move
            points[index] = destination
        else
            deleteat!(points, index)
        end
    else
        _semantic_fail(:unsupported_route_grip, "Choose bend movement, insertion or removal.")
    end
    if merge_adjacent && operation == :move
        points = _merged_path_vertices(points, first(route.points) == last(route.points))
    end
    replacement = DrawingRoute(route.identity, route.view, route.layer, points,
        route.provenance; semantic_connection = route.semantic_connection, style = route.style)
    return _plan_conductor_route_shape(project, action, replacement)
end

"""Plan an explicit semantic cross-reference label addition or update."""
function plan_cross_reference_label(
    project::CanonicalProject,
    action::ProjectId,
    label::DrawingLabel,
)
    isnothing(label.bound_owner) && _semantic_fail(
        :unbound_cross_reference_label,
        "semantic cross-reference labels require an explicit owner and field",
    )
    exists = label.identity.id in drawing_workspace_ids(project.drawings)
    patch = exists ? ReplaceDrawingRecordPatch(label) : AddDrawingRecordPatch(label)
    return _semantic_sld_plan(
        project,
        [_semantic_sld_command(action, 1, "cross_reference", patch)];
        physical_topology_changed = false,
    )
end

"""Plan detaching one associative annotation while retaining its visible drafting label."""
function plan_cross_reference_detachment(
    project::CanonicalProject,
    action::ProjectId,
    label_id::ProjectId,
)
    label = drawing_record(project.drawings, label_id)
    label isa DrawingLabel && !isnothing(label.bound_owner) || _semantic_fail(
        :cross_reference_detachment_target,
        "cross-reference detachment requires a bound drawing label",
    )
    detached = DrawingLabel(
        label.identity,
        label.view,
        label.layer,
        label.anchor,
        label.text,
        label.provenance;
        style = label.style,
    )
    return _plan_drawing_replacement(project, action, "cross_reference", detached)
end

"""Remove one drawing/view projection while preserving its physical semantic owner."""
function plan_projection_removal(
    project::CanonicalProject,
    action::ProjectId,
    drawing_projection_id::ProjectId,
)
    record = drawing_record(project.drawings, drawing_projection_id)
    record isa DrawingProjection || _semantic_fail(
        :projection_removal_type_mismatch,
        "projection removal requires a drawing projection identity",
    )
    semantic_projection_id = record.semantic_projection
    any(
        projection -> projection.identity.id == semantic_projection_id,
        project.graphs.view_projections,
    ) || _semantic_fail(
        :unknown_view_projection,
        "drawing projection does not resolve to a semantic view projection",
    )
    commands = [
        _semantic_sld_command(
            action,
            1,
            "drawing_projection",
            RemoveDrawingRecordPatch(drawing_projection_id),
        ),
        _semantic_sld_command(
            action,
            2,
            "semantic_projection",
            RemoveGraphElementPatch(GraphViewProjectionElement, semantic_projection_id),
        ),
    ]
    return _semantic_sld_plan(project, commands; physical_topology_changed = false)
end

"""Plan explicit physical deletion and report every dependent identity invalidated by it."""
function plan_physical_asset_deletion(
    project::CanonicalProject,
    action::ProjectId,
    asset_id::ProjectId,
)
    canonical_asset(project, asset_id)
    port_ids = Set(
        port.identity.id for port in project.graphs.ports if port.owner == asset_id
    )
    connection_ids = Set(
        connection.identity.id for connection in project.graphs.physical_connections
        if connection.port in port_ids
    )
    signal_connection_ids = Set(
        connection.identity.id for connection in project.graphs.signal_connections
        if connection.source_port in port_ids || connection.target_port in port_ids
    )
    dependent_ids = union(
        Set([asset_id]),
        port_ids,
        connection_ids,
        signal_connection_ids,
    )
    view_projection_ids = Set(
        projection.identity.id for projection in project.graphs.view_projections
        if projection.semantic_owner in dependent_ids
    )
    drawing_projection_ids = Set(
        projection.identity.id for projection in project.drawings.projections
        if projection.semantic_projection in view_projection_ids
    )
    route_ids = Set(
        route.identity.id for route in project.drawings.routes
        if !isnothing(route.semantic_connection) && route.semantic_connection in connection_ids
    )
    label_ids = Set(
        label.identity.id for label in project.drawings.labels
        if !isnothing(label.bound_owner) && label.bound_owner in dependent_ids
    )

    commands = ProjectCommand[]
    for id in sort!(collect(union(route_ids, label_ids, drawing_projection_ids)); by = item -> item.value)
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "drawing_dependent",
            RemoveDrawingRecordPatch(id),
        ))
    end
    for id in sort!(collect(view_projection_ids); by = item -> item.value)
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "view_projection",
            RemoveGraphElementPatch(GraphViewProjectionElement, id),
        ))
    end
    for id in sort!(collect(connection_ids); by = item -> item.value)
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "connection",
            DisconnectGraphPatch(PhysicalConnectionElement, id),
        ))
    end
    for id in sort!(collect(signal_connection_ids); by = item -> item.value)
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "signal_connection",
            DisconnectGraphPatch(SignalConnectionElement, id),
        ))
    end
    for id in sort!(collect(port_ids); by = item -> item.value)
        push!(commands, _semantic_sld_command(
            action,
            length(commands) + 1,
            "port",
            RemoveGraphElementPatch(GraphPortElement, id),
        ))
    end
    push!(commands, _semantic_sld_command(
        action,
        length(commands) + 1,
        "asset",
        RemoveAssetPatch(asset_id),
    ))
    return _semantic_sld_plan(project, commands; physical_topology_changed = true)
end

"""Apply an already validated plan only to its exact base state."""
function apply_semantic_sld_edit!(
    transaction::ProjectTransaction,
    plan::SemanticSldEditPlan,
)
    project_resolved_hash(transaction.working) == plan.base_hash || _semantic_fail(
        :semantic_edit_base_mismatch,
        "semantic SLD edit plan does not match the transaction working state",
    )
    for command in plan.commands
        apply!(transaction, command)
    end
    validate!(transaction)
    return transaction
end
