struct SchematicRepresentationDiagnostic
    owner::ProjectId
    model_type::String
    code::Symbol
    message::String
end

function _symbol_coordinate_decimal(value::Rational)
    divisor = denominator(value)
    twos = 0
    fives = 0
    while iseven(divisor)
        divisor = div(divisor, 2)
        twos += 1
    end
    while divisor % 5 == 0
        divisor = div(divisor, 5)
        fives += 1
    end
    divisor == 1 || throw(ArgumentError("Symbol terminal coordinate has no exact finite-decimal drawing representation."))
    digits = max(twos, fives)
    coefficient = numerator(value) * big(2)^(digits - twos) * big(5)^(digits - fives)
    return parse_exact_decimal(string(coefficient, "e", -digits))
end

"""Bind an explicit canonical terminal to a registered visual port without inferring connectivity."""
function registered_terminal_anchor(terminal::ProjectId, symbol::AIMORASymbols.SymbolDefinition,
    symbol_port::AbstractString; rotation_degrees::Integer = 0,
    scale::ExactDecimal = parse_exact_decimal("1"))
    ratio = scale.exponent >= 0 ?
        (scale.coefficient * big(10)^scale.exponent) // big(1) :
        scale.coefficient // big(10)^(-scale.exponent)
    anchor = AIMORASymbols.symbol_terminal_anchor(symbol, symbol_port; rotation_degrees, scale = ratio)
    return terminal => DrawingCoordinate(_symbol_coordinate_decimal(anchor.position.x.value),
        _symbol_coordinate_decimal(anchor.position.y.value))
end

function _exact_route_endpoints(points, source::DrawingCoordinate, target::DrawingCoordinate)
    if length(points) <= 2
        source.x == target.x || source.y == target.y || return DrawingCoordinate[
            source, DrawingCoordinate(target.x, source.y), target]
        return DrawingCoordinate[source, target]
    end
    exact = collect(points)
    first_vertical = exact[1].x == exact[2].x
    last_vertical = exact[end - 1].x == exact[end].x
    exact[1] = source
    exact[end] = target
    exact[2] = first_vertical ? DrawingCoordinate(source.x, exact[2].y) :
        DrawingCoordinate(exact[2].x, source.y)
    exact[end - 1] = last_vertical ? DrawingCoordinate(target.x, exact[end - 1].y) :
        DrawingCoordinate(exact[end - 1].x, target.y)
    repaired = DrawingCoordinate[exact[1]]
    for index in 1:(length(exact) - 1)
        first_point = exact[index]
        last_point = exact[index + 1]
        if first_point.x != last_point.x && first_point.y != last_point.y
            original_vertical = points[index].x == points[index + 1].x
            corner = original_vertical ? DrawingCoordinate(first_point.x, last_point.y) :
                DrawingCoordinate(last_point.x, first_point.y)
            push!(repaired, corner)
        end
        previous = repaired[end]
        (previous.x == last_point.x && previous.y == last_point.y) || push!(repaired, last_point)
    end
    return repaired
end

"""Identify unresolved electrical representations without dropping canonical owners.

Catalogue presence alone does not prove registered-symbol selection or terminal mapping.
These diagnostics describe the current generation boundary, not numerical availability.
"""
function schematic_representation_diagnostics(project::CanonicalProject;
    resolved = resolve_schematic_symbols(project), view = nothing,
    terminal_bindings = DrawingTerminalBinding[])
    assets = Dict(asset.identity.id => asset for asset in project.asset_library.assets)
    nodes = Dict(node.identity.id => node for node in project.graphs.nodes)
    diagnostics = SchematicRepresentationDiagnostic[]
    selected = Set(first.(resolved.symbols))
    failures = Dict(diagnostic.owner => diagnostic for diagnostic in resolved.diagnostics)
    declared = Set(binding.terminal for binding in terminal_bindings)
    if !isnothing(view)
        for projection in project.drawings.projections
            projection.view == view || continue
            union!(declared, (binding.terminal for binding in projection.terminal_bindings))
        end
    end
    physical_owners = Set(port.owner for port in project.graphs.ports if port.domain.family == PhysicalGraph)
    unbound_owners = Set(port.owner for port in project.graphs.ports
        if port.domain.family == PhysicalGraph && port.identity.id ∉ declared)
    for owner in schematic_component_inventory(project)
        asset = get(assets, owner, nothing)
        if !isnothing(asset)
            if haskey(failures, owner)
                push!(diagnostics, failures[owner])
                continue
            end
            owner in selected && owner in physical_owners && owner ∉ unbound_owners && continue
            model_type = string(asset.asset_type.namespace, ":", asset.asset_type.name,
                "@", asset.asset_type.version)
            code = isnothing(asset.catalog) ? :missing_catalogue_symbol_binding :
                owner in selected ? :unverified_terminal_mapping : :unverified_registered_symbol_selection
            message = isnothing(asset.catalog) ?
                "No catalogue symbol binding is declared for this canonical asset." :
                "Registered symbol selection is resolved; one or more canonical terminals have no explicit visual port."
        elseif haskey(nodes, owner)
            owner in selected && continue
            model_type = "GraphNode"
            code = :unregistered_graph_node_representation
            message = "Graph-node identity is preserved; a registered visual representation and terminal mapping are not established."
        else
            model_type = string("canonical schema ", project_record(project, owner).schema)
            code = :unregistered_record_representation
            message = "Connected canonical record and its exact schema identity are preserved; its registered visual representation is unresolved."
        end
        push!(diagnostics, SchematicRepresentationDiagnostic(owner, model_type, code, message))
    end
    return diagnostics
end

"""Return deterministic canonical physical owners, independently of drawing projections."""
function schematic_component_inventory(project::CanonicalProject)
    owners = Set{ProjectId}(asset.identity.id for asset in project.asset_library.assets)
    union!(owners, (node.identity.id for node in project.graphs.nodes))
    ports = Dict(port.identity.id => port for port in project.graphs.ports)
    for connection in project.graphs.physical_connections
        port = get(ports, connection.port, nothing)
        isnothing(port) && throw(ArgumentError(
            "Connection $(connection.identity.id.value) references missing terminal $(connection.port.value)."))
        push!(owners, port.owner)
    end
    return sort!(collect(owners); by = owner -> owner.value)
end

function _schematic_inventory_project(project::CanonicalProject, request::LayoutRequest)
    # Local arrangement retains its existing selected-view scope.
    request.mode == LayoutLocal && return project
    view, _, existing = _view_projection_data(project, request)
    commands = ProjectCommand[]
    for owner in schematic_component_inventory(project)
        haskey(existing, owner) && continue
        projection = ViewProjection(ObjectIdentity(_generated_id(request, "semantic_projection", owner)),
            view.semantic_view, owner, request.provenance)
        push!(commands, ProjectCommand(_generated_id(request, "inventory_command", owner),
            AddGraphElementPatch(projection)))
    end
    isempty(commands) && return project
    return replay_commands(project, commands)
end

"""Discover physical owners and generate editable geometry through the shared layout engine.

Inventory does not qualify symbol-family bindings, engineering models or numerical execution.
"""
function validate_schematic_route_coverage(project::CanonicalProject, plan::LayoutPlan)
    owners = Set(placement.semantic_owner for placement in plan.placements)
    ports = Dict(port.identity.id => port for port in project.graphs.ports)
    connections = Dict(connection.identity.id => connection for connection in project.graphs.physical_connections)
    planned = [route.semantic_connection for route in plan.routes]
    length(unique(planned)) == length(planned) ||
        throw(ArgumentError("Generated schematic contains duplicate canonical connection routes."))
    all(id -> haskey(connections, id), planned) ||
        throw(ArgumentError("Generated schematic route references an unknown canonical connection."))
    routed = Set(planned)
    for connection in sort!(collect(project.graphs.physical_connections); by = item -> item.identity.id.value)
        port = get(ports, connection.port, nothing)
        isnothing(port) && throw(ArgumentError("Canonical connection $(connection.identity.id.value) has missing terminal $(connection.port.value)."))
        port.owner in owners && connection.node in owners || continue
        connection.identity.id in routed || throw(ArgumentError(
            "Unsupported schematic route: canonical connection $(connection.identity.id.value), terminal $(connection.port.value), owner $(port.owner.value), node $(connection.node.value). No route was generated; the project has not been published."))
    end
    return nothing
end

function generate_schematic(project::CanonicalProject, request::LayoutRequest)
    validate_project(project)
    resolved = resolve_schematic_symbols(project)
    effective_request = _registered_symbol_layout_request(request, resolved.symbols; project)
    for diagnostic in schematic_representation_diagnostics(project; resolved, view = request.view,
        terminal_bindings = request.terminal_bindings)
        @warn "Schematic electrical representation is unresolved" canonical_id = diagnostic.owner.value model_type = diagnostic.model_type code = diagnostic.code reason = diagnostic.message
    end
    inventoried = _schematic_inventory_project(project, request)
    project_physics_hash(inventoried) == project_physics_hash(project) ||
        throw(ArgumentError("Schematic inventory must not change the canonical physical model."))
    result = _layout_project(inventoried, effective_request, Dict(resolved.symbols))
    validate_schematic_route_coverage(inventoried, result.plan)
    validate_project(result.project)
    return result
end
