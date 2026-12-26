# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export DraftingSession, register_drafting_session!, drafting_revision

include("drafting_history.jl")

const _DRAFTING_LAYOUT_MODES = Dict(
    "layout.initial" => AIMORALayout.LayoutInitial,
    "layout.full" => AIMORALayout.LayoutFull,
    "layout.local" => AIMORALayout.LayoutLocal,
    "layout.incremental" => AIMORALayout.LayoutIncremental,
)

# Only presentation strings are retained. The immutable project owns inputs,
# and changing its revision makes these captions ineligible for every view.
struct FeederDisplay
    revision::String
    scenario::String
    signature::String
    captions::Dict{String,String}
    receiving::Dict{String,Tuple{String,String}}
end

"""Canonical Julia drawing state owned by one open service project."""
mutable struct DraftingSession
    revision::AIMORAProject.ProjectRevision
    view::AIMORAProject.ProjectId
    layer::AIMORAProject.ProjectId
    limits::ServiceLimits
    saved_revision::String
    history::DraftingHistory
    inline_updates::Bool
    saved_resolved_hash::AIMORAProject.ContentDigest
    revision_number::UInt64
    symbol_conventions::Dict{String,String}
    feeder_display::Union{Nothing,FeederDisplay}
end

DraftingSession(revision::AIMORAProject.ProjectRevision, view::AIMORAProject.ProjectId,
    layer::AIMORAProject.ProjectId, limits::ServiceLimits, saved_revision::String;
    inline_updates::Bool = false) =
    DraftingSession(revision, view, layer, limits, saved_revision, DraftingHistory(),
        inline_updates, revision.resolved_hash, UInt64(1), Dict{String,String}(), nothing)

include("drafting_inspection.jl")

drafting_revision(session::DraftingSession) = "sha256:" * session.revision.id.sha256
function _current_feeder_display(session)
    result = session.feeder_display
    return !isnothing(result) && result.revision == drafting_revision(session) ? result : nothing
end

function register_drafting_session!(
    state::ServiceState, project_id::AbstractString,
    revision::AIMORAProject.ProjectRevision,
    view_id::AIMORAProject.ProjectId, layer_id::AIMORAProject.ProjectId;
    inline_updates::Bool = false,
)
    haskey(state.semantic_edit_providers, String(project_id)) && throw(ServiceError(
        "INVALID_REQUEST", "The project already has a canonical edit provider.",
    ))
    project = AIMORAProject.verified_project(revision.project)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    layer = AIMORAProject.drawing_record(project.drawings, layer_id)
    view isa AIMORAProject.DrawingView && layer isa AIMORAProject.DrawingLayer &&
        view.document == layer.document || throw(ServiceError(
            "INVALID_REQUEST", "Drafting view and layer must belong to the same document.",
        ))
    session = DraftingSession(revision, view_id, layer_id, state.configuration.limits,
        "sha256:" * revision.id.sha256; inline_updates)
    registered_path = state.projects[String(project_id)].canonical_path
    _drafting_description(session)
    provider = SemanticEditProvider(
        commit = request -> _commit_drafting!(session, request),
        describe_sheets = parameters -> _describe_drafting_sheets(session, parameters),
        describe = () -> merge(_drafting_description(session),
            Dict("can_save" => endswith(lowercase(registered_path), ".aimora.yaml"),
                "equipment_catalog" => AIMORACatalogs.native_equipment_library_document(; authoring = true),
                "equipment_library" => _drafting_equipment_library(session))),
        save = parameters -> _save_drafting_session!(state, String(project_id), session, registered_path, parameters),
        preview_calculation = parameters -> _preview_calculation(session,parameters),
        run_study = parameters -> _run_drafting_study(session, parameters),
    )
    register_semantic_edit_provider!(state, project_id, provider)
    if !haskey(state.inspection_providers, String(project_id))
        register_inspection_provider!(state, project_id, _drafting_inspection_provider(session))
    end
    return session
end

function _bounded_drafting_response(session::DraftingSession, result)
    for key in ("changed_owner_ids", "affected_view_ids", "invalidations", "issues")
        values = get(result, key, Any[])
        values isa AbstractVector ||
            throw(ServiceError("INTERNAL_ERROR", "Drafting impact fields must be arrays."))
        length(values) <= session.limits.max_semantic_ids ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "Drafting impact limit was exceeded."))
    end
    ncodeunits(JSON3.write(result)) <= session.limits.max_control_frame_bytes - 1024 ||
        throw(ServiceError("RESOURCE_TOO_LARGE", "The drawing display exceeds the control-frame budget."))
    return result
end

const _DRAFTING_SYMBOL_ROOT = normpath(joinpath(dirname(pathof(AIMORASymbols)), ".."))
const _DRAFTING_SYMBOL_LIBRARY = AIMORASymbols.load_library(_DRAFTING_SYMBOL_ROOT)
const _DRAFTING_EQUIPMENT_CATALOG_PATH = normpath(joinpath(
    dirname(pathof(AIMORACatalogs)), "..", "equipment", "system.toml"))
const _DRAFTING_EQUIPMENT_CATALOG_HASH = bytes2hex(
    SHA.sha256(read(_DRAFTING_EQUIPMENT_CATALOG_PATH)))
const _DRAFTING_EQUIPMENT_SYMBOLS = Dict(
    entry.catalogue_id => entry.symbol_id
    for entry in AIMORACatalogs.equipment_terminal_inventory()
)

const _DRAFTING_MODEL_SYMBOLS = Dict(
    AIMORAProject.conductor_asset_type(:boundary) => "power.grid_supply",
    AIMORAProject.conductor_asset_type(:impedance) => "network.overhead_line",
    AIMORAProject.conductor_asset_type(:line) => "network.overhead_line",
    AIMORAProject.conductor_asset_type(:link) => "switching.circuit_breaker",
    AIMORAProject.conductor_asset_type(:regulator) => "transformer.two_winding",
    AIMORAProject.conductor_asset_type(:transformer) => "transformer.two_winding",
    AIMORAProject.conductor_asset_type(:capacitor) => "passive.shunt_capacitor",
    AIMORAProject.conductor_asset_type(:zip) => "load.static",
    AIMORAProject.conductor_asset_type(:grid) => "power.grid_supply",
    AIMORAProject.conductor_asset_type(:overhead) => "network.overhead_line",
    AIMORAProject.conductor_asset_type(:leg) => "load.static",
    AIMORAProject._series_rlc_type(AIMORAProject._SERIES_RLC_TYPES.source) => "power.step_voltage_source",
    AIMORAProject._series_rlc_type(AIMORAProject._SERIES_RLC_TYPES.branch) => "passive.series_rl_branch",
    AIMORAProject._series_rlc_type(AIMORAProject._SERIES_RLC_TYPES.capacitor) => "passive.shunt_capacitor",
)

function _drafting_projection_symbol_id(asset, node)
    if !isnothing(node) &&
            node.domain in (AIMORAProject.electrical_ac_domain(), AIMORAProject.electrical_dc_domain())
        return AIMORASymbols.ELECTRICAL_GRAPH_NODE_SYMBOL
    end
    isnothing(asset) && return nothing
    binding = asset.catalog
    isnothing(binding) && return get(_DRAFTING_MODEL_SYMBOLS, asset.asset_type, nothing)
    target = binding.catalog.target
    target isa AIMORAProject.GlobalReferenceTarget || return nothing
    authored = get(_AC_SPECIFICATIONS, target.id.uri, nothing)
    if isnothing(authored) || asset.asset_type != _authoring_type(authored.model)
        authored = get(_AUTHORING_SPECIFICATIONS, target.id.uri, nothing)
    end
    form = get(_BUSBAR_FORMS,asset.asset_type,nothing)
    if !isnothing(form)
        target.id.uri == form.spec.id || return nothing
        authored = form.spec
    end
    if !isnothing(authored) && binding.version == v"1.0.0" &&
        binding.content_hash == _authoring_digest(authored) && asset.asset_type == _authoring_type(authored.model)
        return authored.symbol == _TWO_WINDING ? _transformer_model(asset)["symbol"] : authored.symbol
    end
    binding.version == v"1.0.0" &&
        binding.content_hash.sha256 == _DRAFTING_EQUIPMENT_CATALOG_HASH &&
        endswith(target.id.uri, "@" * string(binding.version)) || return nothing
    symbol = get(_DRAFTING_EQUIPMENT_SYMBOLS, target.id.uri, nothing)
    return symbol == _TWO_WINDING && asset.asset_type in _TRANSFORMER_TYPES ?
        _transformer_model(asset)["symbol"] : symbol
end

function _drafting_projection_terminal_offsets(project, projection)
    isempty(projection.terminal_bindings) &&
        return Dict{AIMORAProject.ProjectId,AIMORAProject.DrawingCoordinate}()
    owner = only(record.semantic_owner for record in project.graphs.view_projections
        if record.identity.id == projection.semantic_projection)
    asset = findfirst(record -> record.identity.id == owner, project.asset_library.assets)
    if !isnothing(asset)
        item = project.asset_library.assets[asset]
        form = get(_BUSBAR_FORMS,item.asset_type,nothing)
        if !isnothing(form) && get(form.model,"common_node",false)
            _fixed_port_model(project,item,[form.model])
        end
    end
    node = findfirst(record -> record.identity.id == owner, project.graphs.nodes)
    symbol_id = _drafting_projection_symbol_id(
        isnothing(asset) ? nothing : project.asset_library.assets[asset],
        isnothing(node) ? nothing : project.graphs.nodes[node])
    symbol = isnothing(symbol_id) ? nothing : get(_DRAFTING_SYMBOL_LIBRARY.symbols, symbol_id, nothing)
    isnothing(symbol) && throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "This projection has no registered symbol for its declared terminals."))
    return _drafting_symbol_terminal_offsets(projection, symbol)
end

function _drafting_symbol_terminal_offsets(projection, symbol)
    offsets = Dict{AIMORAProject.ProjectId,AIMORAProject.DrawingCoordinate}()
    isempty(projection.terminal_bindings) && return offsets
    rotation = AIMORAProject.exact_rational(projection.rotation_degrees)
    scale = AIMORAProject.exact_rational(projection.scale)
    isone(rotation.denominator) || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "A projection with declared terminals requires a registered quarter-turn rotation."))
    for binding in projection.terminal_bindings
        binding.symbol == symbol.id || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
            "Terminal $(binding.terminal.value) does not match the projection's registered symbol."))
        anchor = try
            AIMORASymbols.symbol_terminal_anchor(symbol, binding.visual_port;
                rotation_degrees = Int(mod(rotation.numerator, 360)),
                scale = scale.numerator // scale.denominator)
        catch error
            error isa ArgumentError || rethrow()
            throw(ServiceError("SEMANTIC_EDIT_REJECTED", error.msg))
        end
        offsets[binding.terminal] = AIMORAProject.DrawingCoordinate(anchor.position.x.value,
            anchor.position.y.value)
    end
    return offsets
end

function _drafting_terminal_anchor(projection, offset)
    origin_x = AIMORAProject.exact_rational(projection.position.x)
    origin_y = AIMORAProject.exact_rational(projection.position.y)
    x = origin_x + AIMORAProject.exact_rational(offset.x)
    y = origin_y + AIMORAProject.exact_rational(offset.y)
    return AIMORAProject.DrawingCoordinate(x.numerator // x.denominator, y.numerator // y.denominator)
end

function _drawing_symbol_number(value::AbstractString)
    parts = split(value, '/'; limit = 2)
    numerator = parse(BigInt, parts[1])
    denominator = length(parts) == 2 ? parse(BigInt, parts[2]) : BigInt(1)
    denominator > 0 || throw(ServiceError("INVALID_PROJECT", "Symbol coordinates have an invalid denominator."))
    result = Float64(numerator // denominator)
    isfinite(result) || throw(ServiceError("RESOURCE_TOO_LARGE", "Symbol coordinates exceed the display range."))
    return result
end

function _drawing_symbol_matrix(scale_x, scale_y, rotation_degrees, translation_x, translation_y)
    angle = deg2rad(Float64(rotation_degrees))
    cosine, sine = cos(angle), sin(angle)
    return (scale_x * cosine, scale_x * sine, -scale_y * sine, scale_y * cosine,
        Float64(translation_x), Float64(translation_y))
end

function _drawing_symbol_local_matrix(variant)
    local_transform = variant.transform
    return _drawing_symbol_matrix(
        Float64(local_transform.scale_x.value), Float64(local_transform.scale_y.value),
        local_transform.rotation_degrees, Float64(local_transform.translation.x.value),
        Float64(local_transform.translation.y.value))
end

function _drawing_symbol_projection_matrix(projection, variant; marker_scale = 1.0)
    local_matrix = _drawing_symbol_local_matrix(variant)
    scale = parse(Float64, string(projection.scale)) * marker_scale
    projected = _drawing_symbol_matrix(
        scale, scale,
        parse(Float64, string(projection.rotation_degrees)),
        parse(Float64, string(projection.position.x)), parse(Float64, string(projection.position.y)))
    a, b, c, d, x, y = local_matrix
    p, q, r, s, tx, ty = projected
    matrix = (p * a + r * b, q * a + s * b, p * c + r * d, q * c + s * d,
        p * x + r * y + tx, q * x + s * y + ty)
    all(isfinite, matrix) || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Semantic symbol transform exceeds the display range."))
    return collect(matrix)
end

function _drawing_symbol_geometry(symbol, state, level_of_detail, geometry_key)
    variant = AIMORASymbols.select_variant(symbol; state, level_of_detail)
    compiled = AIMORASymbols.compile_symbol(symbol, AIMORASymbols.RetainedSceneTarget();
        state, level_of_detail)
    primitives = Any[]
    for (index, command) in enumerate(compiled.commands)
        style = get(symbol.styles, command.style, nothing)
        isnothing(style) && throw(ServiceError(
            "INVALID_PROJECT", "A semantic symbol references an unknown drawing style."))
        points = Any[Any[_drawing_symbol_number(point.x), _drawing_symbol_number(point.y)]
            for point in command.points]
        radii = Any[_drawing_symbol_number(radius) for radius in command.radii]
        angles = Int.(command.angles)
        stroke_width = Float64(style.stroke_width.value)
        isfinite(stroke_width) && 0 < stroke_width <= 1000 || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "Semantic symbol stroke width exceeds the display range."))
        occursin(r"^#[0-9a-fA-F]{6}$", style.stroke) || throw(ServiceError(
            "INVALID_PROJECT", "Semantic symbol stroke must be an opaque #RRGGBB value."))
        fill = style.fill == "none" ? "#00000000" : style.fill
        (fill == "#00000000" || occursin(r"^#[0-9a-fA-F]{6}$", fill)) || throw(ServiceError(
            "INVALID_PROJECT", "Semantic symbol fill must be none or an opaque #RRGGBB value."))
        primitive_id = parse(UInt64,
            bytes2hex(SHA.sha256(codeunits(string(geometry_key, ":", index))))[1:16]; base = 16)
        primitive_id == 0 && (primitive_id = UInt64(index))
        push!(primitives, Dict{String,Any}(
            "id" => string(primitive_id), "kind" => String(command.kind), "points" => points,
            "radii" => radii, "angles" => angles, "stroke_color" => lowercase(style.stroke),
            "fill_color" => lowercase(fill), "stroke_width" => stroke_width))
    end
    return Dict{String,Any}(
        "geometry_id" => string(geometry_key), "symbol_id" => symbol.id,
        "content_sha256" => symbol.canonical_hash, "primitives" => primitives),
        variant
end

# Retained canvas and plot render symbols as strokes. A circle stroked to
# its centre gives a solid contact even on a monochrome plot. Match named
# ports in local coordinates so rotation and binding order cannot swap taps.
function _board_contact_geometry!(geometry, symbol, connected, signature)
    for mark in geometry["primitives"]
        mark["kind"] == "circle" || continue
        occupied = if symbol.id == "power.busbar_span"
            x, y = only(mark["points"])
            port = only(port for port in symbol.ports if
                port.position.x.value == x && port.position.y.value == y)
            port.id in connected
        else
            true
        end
        mark["radii"] = [occupied ? 1.5 : 5.0]
        mark["stroke_width"] = occupied ? 3.0 : 1.5
        mark["fill_color"] = occupied ? mark["stroke_color"] : "#00000000"
    end
    geometry["content_sha256"] = bytes2hex(SHA.sha256(codeunits(signature)))
end

function _drafting_equipment_caption(name, asset; electrical_only = false)
    # Keep supplemental nameplate limits in the Inspector. In particular, two
    # unlabelled kV values cannot distinguish conductor-earth and line ratings.
    fixed = !isempty(_fixed_port_models(asset))
    values = [_drafting_engineering_value(property.value.quantity)
        for property in asset.common
        if property.value isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
            ((!electrical_only && (!fixed || string(property.path) == "nameplate.output")) ||
                startswith(string(property.path), "electrical."))]
    isempty(values) && return name
    return isempty(name) ? join(values, ", ") : name * " · " * join(values, ", ")
end

function _sheet_legend_scene(marks, point_count, limits)
    geometries, instances = Any[], Any[]
    keys = Dict{String,UInt64}()
    for (index, ((x, y, width, height), id)) in enumerate(marks)
        symbol = get(_DRAFTING_SYMBOL_LIBRARY.symbols, id, nothing)
        isnothing(symbol) && throw(ArgumentError("Unresolved legend symbol $id."))
        key = get!(keys, id) do
            identity = UInt64(index)
            geometry, _ = _drawing_symbol_geometry(symbol, symbol.default_state, "detail", identity)
            point_count[] += sum(length(primitive["points"]) for primitive in geometry["primitives"])
            point_count[] <= limits.max_semantic_points || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "The legend exceeds the drawing point budget."))
            push!(geometries, geometry)
            identity
        end
        bounds = AIMORASymbols.symbol_projection_bounds(symbol)
        x0, x1 = Float64(bounds.minimum.x.value), Float64(bounds.maximum.x.value)
        y0, y1 = Float64(bounds.minimum.y.value), Float64(bounds.maximum.y.value)
        scale = min(width / (x1 - x0), height / (y1 - y0))
        isfinite(scale) && scale > 0 || throw(ArgumentError("Invalid legend bounds for $id."))
        variant = AIMORASymbols.select_variant(symbol; state = symbol.default_state, level_of_detail = "detail")
        a, b, c, d, tx, ty = _drawing_symbol_local_matrix(variant)
        matrix = [a * scale, b * scale, c * scale, d * scale,
            x + width / 2 + scale * (tx - (x0 + x1) / 2),
            y + height / 2 + scale * (ty - (y0 + y1) / 2)]
        push!(instances, Dict{String,Any}("item_id" => string(index), "owner_id" => id,
            "geometry_id" => string(key), "transform" => matrix))
    end
    return Dict{String,Any}("items" => Any[], "unsupported_owner_ids" => String[],
        "symbol_geometries" => geometries, "symbol_instances" => instances)
end

# Resolve the same projected insertion points, layer mask and viewport transform as the canvas.
_display_layer(layer, plotting) = layer.visible && (!plotting || layer.printable)

function _sheet_equipment_bindings(project, document, limits; plotting = false)
    drawings = project.drawings
    owners = Dict(record.identity.id => record.semantic_owner for record in project.graphs.view_projections)
    visible = Set(layer.identity.id for layer in drawings.layers if _display_layer(layer, plotting))
    by_view = Dict{AIMORAProject.ProjectId,Vector{AIMORAProject.DrawingProjection}}()
    for projection in drawings.projections
        projection.layer in visible || continue
        push!(get!(by_view, projection.view, AIMORAProject.DrawingProjection[]), projection)
    end
    pages = Dict{AIMORAProject.ProjectId,Vector{String}}()
    number(value) = parse(Float64, string(value))
    order = Dict(id => index for (index, id) in enumerate(document.sheets))
    visits = 0
    for viewport in sort!(collect(drawings.viewports); by = v -> get(order, v.sheet, 0))
        haskey(order, viewport.sheet) || continue
        paper = AIMORAProject.drawing_record(drawings, viewport.sheet)
        corner, width, height = AIMORAProject.drawing_viewport_frame(paper, viewport)
        layers = Set(viewport.visible_layers)
        scale = number(viewport.scale)
        sine, cosine = sincosd(number(viewport.rotation_degrees))
        for projection in get(by_view, viewport.view, AIMORAProject.DrawingProjection[])
            visits += 1
            visits <= limits.max_semantic_points || throw(ServiceError("RESOURCE_TOO_LARGE",
                "The schedule exceeds the viewport reference budget."))
            projection.layer in layers || continue
            owner = get(owners, projection.semantic_projection, nothing)
            isnothing(owner) && continue
            u, v = number(projection.position.x), number(projection.position.y)
            x = number(viewport.origin.x) + scale * (cosine * u - sine * v)
            y = number(viewport.origin.y) + scale * (sine * u + cosine * v)
            number(corner.x) <= x <= number(corner.x) + number(width) &&
                number(corner.y) <= y <= number(corner.y) + number(height) || continue
            locator = string(order[viewport.sheet])
            if !isnothing(paper.frame)
                frame = paper.frame
                m = number(frame.margin)
                w, h = number(paper.width) - 2m, number(paper.height) - 2m
                if m <= x <= w + m && m <= y <= h + m
                    column = min(frame.columns, 1 + floor(Int, (x - m) * frame.columns / w))
                    row = min(frame.rows - 1, floor(Int, (y - m) * frame.rows / h))
                    locator *= "/" * string('A' + row, column)
                end
            end
            refs = get!(pages, owner, String[])
            locator in refs || push!(refs, locator)
        end
    end
    rows = AIMORAReporting.SheetEquipmentBinding[]
    for asset in project.asset_library.assets
        id = asset.identity.id
        symbol = something(_drafting_projection_symbol_id(asset, nothing), "")
        push!(rows, AIMORAReporting.SheetEquipmentBinding(id.value,
            AIMORAProject._circuit_device_name(project, asset), asset.asset_type.name.value,
            symbol, _drafting_equipment_caption("", asset), get(pages, id, plotting ? ["Not plotted"] : String[])))
    end
    return rows
end

function _drafting_scene(project, view_id, limits; layer_filter = nothing, plotting = false, feeder = nothing, for_clearance = false,
    conventions = Dict{String,String}(),
    point_count = Ref(0), port_count = Ref(0))
    items = Any[]
    styles = Dict(style.identity.id => style for style in project.drawings.styles)
    unsupported = String[]
    symbol_geometries = Any[]
    symbol_instances = Any[]
    symbol_geometry_ids = Dict{String,UInt64}()
    geometry_signatures = Dict{UInt64,String}()
    graph_projections = Dict(item.identity.id => item for item in project.graphs.view_projections)
    semantic_assets = Dict(item.identity.id => item for item in project.asset_library.assets)
    semantic_nodes = Dict(item.identity.id => item for item in project.graphs.nodes)
    circuit_drafting = any(asset -> !isnothing(asset.catalog) &&
        any(spec -> asset.asset_type == _authoring_type(spec.model), values(_AUTHORING_SPECIFICATIONS)),
        project.asset_library.assets)
    connection_counts = Dict{AIMORAProject.ProjectId,Int}()
    wired_ports = Set(connection.port for connection in project.graphs.physical_connections)
    route_nodes = Dict(connection.identity.id => connection.node for connection in project.graphs.physical_connections)
    for connection in project.graphs.physical_connections
        connection_counts[connection.node] = get(connection_counts, connection.node, 0) + 1
    end
    physical_ports = Set(port.identity.id for port in project.graphs.ports
        if port.domain.family == AIMORAProject.PhysicalGraph)
    item_ids = Set{String}()
    function display_point(point)
        values = [parse(Float64, string(point.x)), parse(Float64, string(point.y))]
        all(isfinite, values) || throw(ServiceError("RESOURCE_TOO_LARGE", "Drawing coordinates exceed display range."))
        return values
    end
    function add_item(record, kind, points; text = nothing, rendered_points = nothing,
        ellipse_bounds = nothing,
        owner_id = record.identity.id.value, presentation_id = record.identity.id.value,
        member_id = nothing)
        point_count[] += (isnothing(rendered_points) ? length(points) : length(rendered_points)) +
            (isnothing(ellipse_bounds) ? 0 : length(ellipse_bounds))
        point_count[] <= limits.max_semantic_points ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "The drawing display point budget was exceeded."))
        id = string(parse(UInt64, bytes2hex(sha256(presentation_id))[1:16]; base = 16))
        id != "0" && !(id in item_ids) ||
            throw(ServiceError("INTERNAL_ERROR", "Drawing display identity collision."))
        push!(item_ids, id)
        item = Dict{String,Any}("item_id" => id, "owner_id" => owner_id,
            "kind" => kind, "points" => isnothing(rendered_points) ? display_point.(points) : rendered_points)
        isnothing(ellipse_bounds) || (item["ellipse_bounds"] = display_point.(ellipse_bounds))
        if record isa AIMORAProject.DrawingEntity &&
            record.kind == AIMORAProject.ProjectId("entity.arc") &&
            record.container == view_id && isnothing(member_id)
            point_count[] += 4
            point_count[] <= limits.max_semantic_points || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "Arc metadata exceeds the drawing display point budget."))
            geometry = AIMORAProject.drawing_arc_display_geometry(record.points...)
            sweep = mod(geometry.finish_angle - geometry.start_angle, 2pi)
            geometry.clockwise && (sweep -= 2pi)
            item["arc_points"] = display_point.(record.points)
            item["arc_geometry"] = Dict("center" => [geometry.center_x, geometry.center_y],
                "radius" => geometry.radius, "start_degrees" => rad2deg(geometry.start_angle),
                "sweep_degrees" => rad2deg(sweep))
        end
        if kind == "circle"
            length(points) == 2 || throw(ServiceError("INVALID_PROJECT", "A circle requires a center and circumference point."))
            center, edge = item["points"]
            radius = hypot(edge[1] - center[1], edge[2] - center[2])
            isfinite(radius) && radius > 0 &&
                all(isfinite, (center[1] - radius, center[1] + radius, center[2] - radius, center[2] + radius)) ||
                throw(ServiceError("RESOURCE_TOO_LARGE", "The circle exceeds the drawing display range."))
        end
        isnothing(text) || (item["text"] = text)
        if kind == "text" && record isa AIMORAProject.DrawingLabel && isnothing(record.bound_owner)
            item["editable_text"] = true
        end
        isnothing(member_id) || (item["member_id"] = member_id)
        if !isnothing(record.style)
            style = get(styles, record.style, nothing)
            isnothing(style) && throw(ServiceError("INVALID_PROJECT", "A drawing style is missing."))
            for property in style.properties
                if property.name.value == "property.color"
                    property.value isa AbstractString && occursin(r"^#[0-9a-fA-F]{6}$", property.value) ||
                        throw(ServiceError("INVALID_PROJECT", "Drawing stroke color must use opaque #RRGGBB notation."))
                    item["stroke_color"] = lowercase(property.value)
                elseif property.name.value == "property.line_pattern"
                    property.value in ("solid", "dash", "dot", "dash_dot") ||
                        throw(ServiceError("INVALID_PROJECT", "Unsupported drawing line pattern."))
                    item["stroke_pattern"] = property.value
                elseif property.name.value == "property.stroke_width"
                    property.value isa AIMORAProject.ExactDecimal ||
                        throw(ServiceError("INVALID_PROJECT", "Drawing stroke width must be an exact decimal in drawing units."))
                    width = parse(Float64, string(property.value))
                    isfinite(width) && 0 < width <= 1000 ||
                        throw(ServiceError("RESOURCE_TOO_LARGE", "Stroke width exceeds the positive drawing display range."))
                    item["stroke_width"] = width
                elseif property.name.value == "property.plot_lineweight"
                    property.value isa AIMORAProject.ExactDecimal ||
                        throw(ServiceError("INVALID_PROJECT", "Plot lineweight must be an exact decimal in drawing units."))
                    width = parse(Float64, string(property.value))
                    isfinite(width) && 0 < width <= 1000 ||
                        throw(ServiceError("RESOURCE_TOO_LARGE", "Plot lineweight exceeds the positive drawing display range."))
                    item["plot_lineweight"] = width
                elseif kind == "text" && property.name.value == "property.paragraph_width"
                    property.value isa AIMORAProject.ExactDecimal ||
                        throw(ServiceError("INVALID_PROJECT", "Paragraph width must be an exact decimal."))
                    width = parse(Float64, string(property.value))
                    isfinite(width) && 0 <= width <= 1000 ||
                        throw(ServiceError("RESOURCE_TOO_LARGE", "Paragraph width exceeds the display range."))
                    item["paragraph_width"] = width
                elseif kind == "text" && property.name.value == "property.font_family"
                    property.value isa AbstractString && 0 < ncodeunits(strip(property.value)) <= 256 &&
                        !any(iscntrl, property.value) || throw(ServiceError("INVALID_PROJECT", "Invalid drawing font family."))
                    item["font_family"] = property.value
                elseif kind == "text" && property.name.value == "property.font_point_size"
                    property.value isa AIMORAProject.ExactDecimal ||
                        throw(ServiceError("INVALID_PROJECT", "Drawing font size must be an exact decimal in points."))
                    size = parse(Float64, string(property.value))
                    isfinite(size) && 0 < size <= 1000 ||
                        throw(ServiceError("RESOURCE_TOO_LARGE", "Font size exceeds the drawing display range."))
                    item["font_point_size"] = size
                elseif kind == "text" && property.name.value in ("property.font_bold", "property.font_italic")
                    property.value isa Bool || throw(ServiceError("INVALID_PROJECT", "Font emphasis must be Boolean."))
                    item[property.name.value == "property.font_bold" ? "font_bold" : "font_italic"] = property.value
                end
            end
        end
        if record isa AIMORAProject.DrawingEntity && record.kind.value == "entity.line" &&
            (circuit_drafting || any(layer -> layer.identity.id == record.layer && !layer.printable, project.drawings.layers))
            get!(item, "stroke_pattern", "dash")
            get!(item, "stroke_width", 0.6)
        end
        push!(items, item)
    end
    function render_dimension(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value)
        length(entity.points) == 3 || throw(ServiceError(
            "INVALID_PROJECT", "A dimension requires two extension origins and one offset point."))
        first_point, second_point, offset_point = entity.points
        display_exact(value) = Float64(BigFloat(value.numerator) / BigFloat(value.denominator))
        dx = display_exact(AIMORAProject.exact_rational(second_point.x) -
            AIMORAProject.exact_rational(first_point.x))
        dy = display_exact(AIMORAProject.exact_rational(second_point.y) -
            AIMORAProject.exact_rational(first_point.y))
        length_value = hypot(dx, dy)
        isfinite(length_value) && length_value > 0 || throw(ServiceError(
            "INVALID_PROJECT", "A dimension requires distinct extension origins."))
        nx = -dy / length_value
        ny = dx / length_value
        offset_x = display_exact(AIMORAProject.exact_rational(offset_point.x) -
            AIMORAProject.exact_rational(first_point.x))
        offset_y = display_exact(AIMORAProject.exact_rational(offset_point.y) -
            AIMORAProject.exact_rational(first_point.y))
        offset = (offset_x * nx) + (offset_y * ny)
        isfinite(offset) && abs(offset) > 1.0e-12 || throw(ServiceError(
            "INVALID_PROJECT", "A dimension offset must be nonzero."))
        display_first = display_point(first_point)
        display_second = display_point(second_point)
        display_dimension_first = [display_first[1] + (nx * offset), display_first[2] + (ny * offset)]
        display_dimension_second = [display_second[1] + (nx * offset), display_second[2] + (ny * offset)]
        measured = AIMORAProject.measure_drafting_distance(first_point, second_point)
        value_text = isnothing(measured.exact_distance) ?
            "sqrt(" * string(measured.squared_distance) * ")" :
            _drawing_measurement_decimal(measured.exact_distance)
        to_coordinate(values) = AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(string(values[1])),
            AIMORAProject.parse_exact_decimal(string(values[2])))
        add_item(entity, "line", [first_point, to_coordinate(display_dimension_first)];
            owner_id, presentation_id = presentation_id * ".extension1")
        add_item(entity, "line", [second_point, to_coordinate(display_dimension_second)];
            owner_id, presentation_id = presentation_id * ".extension2")
        add_item(entity, "line", [to_coordinate(display_dimension_first),
            to_coordinate(display_dimension_second)];
            owner_id, presentation_id = presentation_id * ".dimension")
        midpoint = [(display_dimension_first[1] + display_dimension_second[1]) / 2,
            (display_dimension_first[2] + display_dimension_second[2]) / 2]
        add_item(entity, "text", [to_coordinate([
            midpoint[1] + nx * offset * 0.15, midpoint[2] + ny * offset * 0.15])];
            text = value_text, owner_id, presentation_id = presentation_id * ".text")
    end
    function render_radial_dimension(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value, diameter::Bool = false)
        length(entity.points) == 2 || throw(ServiceError(
            "INVALID_PROJECT", "A radial dimension requires a center and circumference point."))
        center, edge = entity.points
        display_center = display_point(center)
        display_edge = display_point(edge)
        dx = display_edge[1] - display_center[1]
        dy = display_edge[2] - display_center[2]
        radius = hypot(dx, dy)
        isfinite(radius) && radius > 0 || throw(ServiceError(
            "INVALID_PROJECT", "A radial dimension requires a positive radius."))
        measured = AIMORAProject.measure_drafting_distance(center, edge)
        exact_value = measured.exact_distance
        value_text = if isnothing(exact_value)
            radicand = measured.squared_distance
            if diameter
                radicand = AIMORAProject.ExactDecimal(
                    radicand.coefficient * 4, radicand.exponent)
            end
            "sqrt(" * _drawing_measurement_decimal(radicand) * ")"
        elseif diameter
            _drawing_measurement_decimal(AIMORAProject.ExactDecimal(
                exact_value.coefficient * 2, exact_value.exponent))
        else
            _drawing_measurement_decimal(exact_value)
        end
        to_coordinate(values) = AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(string(values[1])),
            AIMORAProject.parse_exact_decimal(string(values[2])))
        start_point = diameter ? [-dx + display_center[1], -dy + display_center[2]] : display_center
        add_item(entity, "line", [to_coordinate(start_point), edge];
            owner_id, presentation_id = presentation_id * ".shaft")
        midpoint = [(start_point[1] + display_edge[1]) / 2,
            (start_point[2] + display_edge[2]) / 2]
        add_item(entity, "text", [to_coordinate(midpoint)];
            text = (diameter ? "D " : "R ") * value_text,
            owner_id, presentation_id = presentation_id * ".text")
    end
    function render_angle_dimension(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value)
        length(entity.points) == 3 || throw(ServiceError(
            "INVALID_PROJECT", "An angular dimension requires a vertex and two ray points."))
        vertex, first_ray, second_ray = entity.points
        display_vertex = display_point(vertex)
        display_first = display_point(first_ray)
        display_second = display_point(second_ray)
        first_dx, first_dy = display_first[1] - display_vertex[1], display_first[2] - display_vertex[2]
        second_dx, second_dy = display_second[1] - display_vertex[1], display_second[2] - display_vertex[2]
        first_length, second_length = hypot(first_dx, first_dy), hypot(second_dx, second_dy)
        isfinite(first_length) && isfinite(second_length) && first_length > 0 && second_length > 0 ||
            throw(ServiceError("INVALID_PROJECT", "An angular dimension requires nonzero rays."))
        cosine = ((first_dx * second_dx) + (first_dy * second_dy)) / (first_length * second_length)
        angle = acos(clamp(cosine, -1.0, 1.0))
        angle > 1.0e-12 && angle < (2 * pi - 1.0e-12) ||
            throw(ServiceError("INVALID_PROJECT", "An angular dimension requires distinct rays."))
        first_heading, second_heading = atan(first_dy, first_dx), atan(second_dy, second_dx)
        sweep = mod(second_heading - first_heading, 2 * pi)
        if sweep > pi
            first_heading, sweep = second_heading, 2 * pi - sweep
        end
        radius = min(first_length, second_length) * 0.35
        arc_points = [[display_vertex[1] + radius * cos(first_heading + sweep * index / 24),
            display_vertex[2] + radius * sin(first_heading + sweep * index / 24)] for index in 0:24]
        to_coordinate(values) = AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(string(values[1])),
            AIMORAProject.parse_exact_decimal(string(values[2])))
        add_item(entity, "line", [vertex, first_ray];
            owner_id, presentation_id = presentation_id * ".ray1")
        add_item(entity, "line", [vertex, second_ray];
            owner_id, presentation_id = presentation_id * ".ray2")
        add_item(entity, "polyline", [vertex]; rendered_points = arc_points,
            owner_id, presentation_id = presentation_id * ".arc")
        degrees = angle * 180 / pi
        midpoint_heading = first_heading + sweep / 2
        add_item(entity, "text", [to_coordinate([
            display_vertex[1] + radius * 1.1 * cos(midpoint_heading),
            display_vertex[2] + radius * 1.1 * sin(midpoint_heading)])];
            text = string(round(degrees, digits = 12)) * " deg",
            owner_id, presentation_id = presentation_id * ".text")
    end
    function render_hatch(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value)
        length(entity.points) >= 3 || throw(ServiceError(
            "INVALID_PROJECT", "A hatch requires a polygon boundary."))
        boundary = display_point.(entity.points)
        add_item(entity, "polygon", entity.points; owner_id,
            presentation_id = presentation_id * ".boundary")
        min_x = minimum(point[1] for point in boundary)
        max_x = maximum(point[1] for point in boundary)
        min_y = minimum(point[2] for point in boundary)
        max_y = maximum(point[2] for point in boundary)
        width, height = max_x - min_x, max_y - min_y
        isfinite(width) && isfinite(height) && width > 0 && height > 0 || throw(ServiceError(
            "INVALID_PROJECT", "A hatch boundary must have positive extent."))
        to_coordinate(values) = AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(string(values[1])),
            AIMORAProject.parse_exact_decimal(string(values[2])))
        spacing = max(max(width, height) / 16, 1.0e-6)
        line_index = 0
        for y in (min_y + spacing / 2):spacing:(max_y - spacing / 2)
            intersections = Float64[]
            for index in eachindex(boundary)
                first_point = boundary[index]
                last_point = boundary[index == length(boundary) ? firstindex(boundary) : index + 1]
                y1, y2 = first_point[2], last_point[2]
                if (y1 <= y < y2) || (y2 <= y < y1)
                    fraction = (y - y1) / (y2 - y1)
                    push!(intersections, first_point[1] + fraction * (last_point[1] - first_point[1]))
                end
            end
            sort!(intersections)
            for index in 1:2:(length(intersections) - 1)
                left, right = intersections[index], intersections[index + 1]
                right > left || continue
                line_index += 1
                add_item(entity, "line", [to_coordinate([left, y]), to_coordinate([right, y])];
                    owner_id, presentation_id = presentation_id * ".fill" * string(line_index))
                line_index <= 128 || throw(ServiceError(
                    "RESOURCE_TOO_LARGE", "Hatch display exceeds the bounded line budget."))
            end
        end
    end
    function render_leader(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value)
        length(entity.points) >= 2 || throw(ServiceError(
            "INVALID_PROJECT", "A leader requires at least two points."))
        rendered = display_point.(entity.points)
        add_item(entity, "polyline", entity.points; owner_id,
            presentation_id = presentation_id * ".shaft")
        tip = rendered[1]
        previous = rendered[2]
        dx = tip[1] - previous[1]
        dy = tip[2] - previous[2]
        length_value = hypot(dx, dy)
        isfinite(length_value) && length_value > 0 || throw(ServiceError(
            "INVALID_PROJECT", "A leader requires a nonzero terminal segment."))
        arrow_length = min(length_value * 0.25, 1.0)
        arrow_width = arrow_length * 0.6
        ux, uy = dx / length_value, dy / length_value
        bx, by = tip[1] - ux * arrow_length, tip[2] - uy * arrow_length
        px, py = -uy * arrow_width / 2, ux * arrow_width / 2
        to_coordinate(values) = AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(string(values[1])),
            AIMORAProject.parse_exact_decimal(string(values[2])))
        add_item(entity, "line", [to_coordinate([bx + px, by + py]), to_coordinate(tip)];
            owner_id, presentation_id = presentation_id * ".arrow1")
        add_item(entity, "line", [to_coordinate([bx - px, by - py]), to_coordinate(tip)];
            owner_id, presentation_id = presentation_id * ".arrow2")
    end
    visible_layers = Set(layer.identity.id for layer in project.drawings.layers if _display_layer(layer, plotting))
    isnothing(layer_filter) || intersect!(visible_layers, layer_filter)
    notice_layers = visible_layers
    # Include hidden annotations in a placement check, without letting a hidden
    # legend suppress the generated visual-only notice on the proposed device.
    if for_clearance
        visible_layers = Set(layer.identity.id for layer in project.drawings.layers)
    end
    function render_entity(entity; owner_id = entity.identity.id.value,
        presentation_id = entity.identity.id.value, member_id = nothing)
        entity.layer in visible_layers || return
        if entity isa AIMORAProject.DrawingLabel
            add_item(entity, "text", [entity.anchor]; text = entity.text, owner_id, presentation_id, member_id)
            return
        end
        if !isnothing(entity.block_definition)
            expanded = AIMORAProject.expand_drafting_block(project, entity;
                maximum_entities = limits.max_semantic_ids, maximum_points = limits.max_semantic_points,
                visible_only = true)
            for style in expanded.styles
                styles[style.identity.id] = style
            end
            for (index, member) in enumerate(expanded)
                render_entity(member; owner_id, presentation_id = presentation_id * ".part" * string(index),
                    member_id = member.identity.id.value)
            end
        elseif entity.kind.value == "entity.ellipse"
            length(entity.points) in (2, 3) || throw(ServiceError("INVALID_PROJECT",
                "An ellipse requires two bounding corners or a center and two axis endpoints."))
            rendered = AIMORAProject.drawing_ellipse_display_points(entity.points...)
            add_item(entity, "polyline", entity.points; rendered_points = rendered,
                ellipse_bounds = entity.points, owner_id, presentation_id, member_id)
        elseif isnothing(entity.block_definition) && entity.kind.value == "entity.arc"
            length(entity.points) == 3 || throw(ServiceError("INVALID_PROJECT", "An arc requires three ordered points."))
            rendered = AIMORAProject.drawing_arc_display_points(entity.points...)
            add_item(entity, "polyline", entity.points; rendered_points = rendered, owner_id, presentation_id, member_id)
        elseif isnothing(entity.block_definition) && entity.kind.value in ("entity.line", "entity.polyline", "entity.rectangle", "entity.circle")
            kind = entity.kind.value == "entity.line" ? "line" :
                entity.kind.value == "entity.rectangle" ? "polygon" :
                entity.kind.value == "entity.circle" ? "circle" : "polyline"
            add_item(entity, kind, entity.points; owner_id, presentation_id, member_id)
        elseif isnothing(entity.block_definition) && entity.kind.value == "entity.dimension"
            render_dimension(entity; owner_id, presentation_id)
        elseif isnothing(entity.block_definition) &&
            entity.kind.value in ("entity.radius_dimension", "entity.diameter_dimension")
            render_radial_dimension(entity; owner_id, presentation_id,
                diameter = entity.kind.value == "entity.diameter_dimension")
        elseif isnothing(entity.block_definition) && entity.kind.value == "entity.angle_dimension"
            render_angle_dimension(entity; owner_id, presentation_id)
        elseif isnothing(entity.block_definition) && entity.kind.value == "entity.hatch"
            render_hatch(entity; owner_id, presentation_id)
        elseif isnothing(entity.block_definition) && entity.kind.value == "entity.leader"
            render_leader(entity; owner_id, presentation_id)
        else
            push!(unsupported, owner_id)
        end
    end
    sections = Dict(p.bus_section => graph_projections[p.semantic_projection].semantic_owner
        for p in project.drawings.projections if p.view == view_id && !isnothing(p.bus_section))
    section_counts = Dict{AIMORAProject.ProjectId,Int}()
    contact_counts = Dict{AIMORAProject.ProjectId,Int}()
    if !isempty(sections)
        for p in project.drawings.projections
            id = p.semantic_projection
            contact_counts[id] = get(contact_counts, id, 0) + 1
            isnothing(p.bus_section) && continue
            section_counts[p.bus_section] = get(section_counts, p.bus_section, 0) + 1
        end
    end
    endpoints = isempty(sections) ? nothing : AIMORAProject._section_endpoints(project, view_id)
    locks = Set(lock.owner for lock in project.drawings.locks)
    occupied_taps = Set((route_nodes[r.semantic_connection],AIMORAProject._section_point(last(r.points))) for r in project.drawings.routes
        if !isempty(sections) && r.view == view_id && haskey(route_nodes,r.semantic_connection))
    for entity in project.drawings.entities
        entity.container == view_id || continue
        render_entity(entity)
        if haskey(sections,entity.identity.id) && entity.layer in visible_layers
            items[end]["bus_section_node"] = sections[entity.identity.id].value
            items[end]["can_extend_board"] = true
        end
    end
    for route in project.drawings.routes
        route.view == view_id && route.layer in visible_layers || continue
        add_item(route, "polyline", route.points)
        node_id = get(route_nodes, route.semantic_connection, nothing)
        isnothing(node_id) || (items[end]["electrical_node"] = node_id.value)
    end
    local_ends = Dict{String,String}()
    for label in project.drawings.labels
        label.view == view_id || continue
        if !isnothing(feeder) && label.bound_field == "operating_point"
            # End selection is an explicit terminal association, independent of
            # projection order, coordinates, aliases and layer visibility.
            endpoint = get(feeder.receiving,label.bound_owner.value,nothing)
            isnothing(endpoint) || (local_ends[first(endpoint)] = last(endpoint))
        end
        label.layer in visible_layers || continue
        asset = isnothing(label.bound_owner) ? nothing : get(semantic_assets, label.bound_owner, nothing)
        text = if !isnothing(feeder) && label.bound_field == "operating_point"
            feeder.scenario * "   /   Rev " * first(chopprefix(feeder.revision,"sha256:"),12)
        elseif !isnothing(feeder) && !isnothing(label.bound_owner) && label.bound_field == "conductor_result"
            get(feeder.captions,label.bound_owner.value,label.text)
        elseif !isnothing(asset) && label.bound_field in ("designator", "continuation")
            AIMORAProject._circuit_device_name(project, asset)
        elseif !isnothing(asset) && label.bound_field == "nameplate"
            record = AIMORAProject.project_record(project, label.bound_owner)
            field = findfirst(item -> item.name == "nameplate" && item.value isa String, record.fields)
            plate = asset.asset_type in _TRANSFORMER_TYPES ? _transformer_nameplate(asset) : ""
            !isempty(plate) ? plate : isnothing(field) ? label.text : record.fields[field].value
        elseif !isnothing(asset) && label.bound_field == "electrical_values"
            _drafting_equipment_caption(label.text, asset; electrical_only = true)
        else
            label.text
        end
        add_item(label, "text", [label.anchor]; text)
        if !plotting && !isnothing(feeder) && label.bound_field in ("operating_point","conductor_result")
            items[end]["unstudied_text"] = label.text
        end
    end
    balanced = _is_balanced_feeder(project)
    # Suppress repeated disclaimers only when the board's visible legend already prints
    # the complete notice. A hidden layer, removed note or changed wording restores them.
    bay_allowed = !isempty(sections) && _supports_open_bay(project, view_id)
    board_notice = !isempty(sections) && any(label -> label.view == view_id &&
        label.layer in notice_layers && isnothing(label.bound_owner) &&
        label.text == "Visual-only equipment.", project.drawings.labels)
    for projection in project.drawings.projections
        projection.view == view_id && projection.layer in visible_layers || continue
        semantic_projection = get(graph_projections, projection.semantic_projection, nothing)
        if isnothing(semantic_projection)
            push!(unsupported, projection.identity.id.value)
            continue
        end
        owner_id = semantic_projection.semantic_owner
        node = get(semantic_nodes, owner_id, nothing)
        board_tap = !isnothing(projection.bus_section)
        free_tap = board_tap && !((owner_id, AIMORAProject._section_point(projection.position)) in occupied_taps)
        symbol_id = if free_tap
            AIMORASymbols.ELECTRICAL_GRAPH_NODE_SYMBOL
        elseif board_tap || (!isnothing(node) && isempty(projection.terminal_bindings) &&
            get(connection_counts, owner_id, 0) >= 2)
            "power.junction"
        else
            _drafting_projection_symbol_id(get(semantic_assets, owner_id, nothing), node)
        end
        symbol = isnothing(symbol_id) ? nothing : get(_DRAFTING_SYMBOL_LIBRARY.symbols, symbol_id, nothing)
        if isnothing(symbol) || any(binding -> binding.symbol != symbol.id ||
                !any(port -> port.id == binding.visual_port, symbol.ports), projection.terminal_bindings)
            push!(unsupported, projection.identity.id.value)
            continue
        end
        state = symbol.default_state
        if symbol.id == "switching.circuit_breaker" && AIMORAProject.terminal_kind(semantic_assets[owner_id]) === :link
            setting = _conductor_inputs(semantic_assets[owner_id],:link)
            state = get(setting,"state",nothing)
            state in ("closed","open") || _feeder_error("Check the fixed switch state.")
        elseif symbol.id == "switching.circuit_breaker" && balanced
            device_asset = semantic_assets[owner_id]
            options = _fixed_port_models(device_asset)
            if !isempty(options)
                model, _ = _fixed_port_model(project,device_asset,options)
                state = get(model,"contact_state",state)
            end
        end
        level_of_detail = free_tap ? "compact" : get(conventions, owner_id.value, "detail")
        haskey(symbol.variants, (state, level_of_detail)) || throw(ServiceError(
            "INVALID_PROJECT", "The selected graphic convention has no matching symbol variant."))
        geometry_signature = join((symbol.id, symbol.canonical_hash, state, level_of_detail), "\0")
        connected = if symbol.id == "power.busbar_span"
            sort!([b.visual_port for b in projection.terminal_bindings if b.terminal in wired_ports])
        elseif board_tap && !free_tap
            ["connection"]
        end
        if !isnothing(connected)
            geometry_signature *= "\0board.contacts.v1\0" * join(connected, "\0")
        end
        geometry_key = get(symbol_geometry_ids, geometry_signature, UInt64(0))
        if geometry_key == 0
            geometry_key = parse(UInt64, bytes2hex(SHA.sha256(codeunits(geometry_signature)))[1:16]; base = 16)
            geometry_key == 0 && (geometry_key = 1)
            owner = get(geometry_signatures, geometry_key, geometry_signature)
            owner == geometry_signature || throw(ServiceError(
                "INTERNAL_ERROR", "Semantic symbol geometry identity collision."))
            geometry_signatures[geometry_key] = geometry_signature
            geometry, _ = _drawing_symbol_geometry(symbol, state, level_of_detail, geometry_key)
            isnothing(connected) || _board_contact_geometry!(geometry, symbol, connected, geometry_signature)
            push!(symbol_geometries, geometry)
            symbol_geometry_ids[geometry_signature] = geometry_key
        end
        presentation_id = projection.identity.id.value
        scene_id = string(parse(UInt64, bytes2hex(SHA.sha256(codeunits(presentation_id)))[1:16]; base = 16))
        scene_id != "0" && !(scene_id in item_ids) || throw(ServiceError(
            "INTERNAL_ERROR", "Semantic symbol display identity collision."))
        push!(item_ids, scene_id)
        instance = Dict{String,Any}(
            "item_id" => scene_id, "owner_id" => owner_id.value,
            "projection_id" => presentation_id, "geometry_id" => string(geometry_key),
            # A radius-two ring closes up over a two-unit board stroke at sheet fit.
            # Enlarge only the unused contact marker, keeping its exact centre for snapping.
            "transform" => _drawing_symbol_projection_matrix(
                projection, AIMORASymbols.select_variant(symbol; state, level_of_detail);
                marker_scale = free_tap ? 2.5 : 1.0))
        rotation = AIMORAProject.exact_rational(projection.rotation_degrees)
        if any(binding -> binding.terminal in physical_ports, projection.terminal_bindings) &&
            isone(rotation.denominator) && mod(rotation.numerator, 360) in symbol.rotations
            offsets = _drafting_symbol_terminal_offsets(projection, symbol)
            equipment = get(semantic_assets, owner_id, nothing)
            device = isnothing(equipment) ? owner_id.value : AIMORAProject._circuit_device_name(project, equipment)
            ports = [Dict("id" => binding.terminal.value,
                    "label" => device * " · " * binding.visual_port,
                    "open" => !(binding.terminal in wired_ports),
                    "point" => display_point(_drafting_terminal_anchor(projection, offsets[binding.terminal])))
                for binding in projection.terminal_bindings if binding.terminal in physical_ports]
            port_count[] += length(ports)
            port_count[] <= min(limits.max_semantic_points, 100_000) || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "The electrical terminal display budget was exceeded."))
            instance["electrical_ports"] = ports
            if bay_allowed && !for_clearance && !plotting && !isnothing(equipment) &&
                any(prop -> string(prop.path) == "model.id" && prop.value in ("breaker.open","cable.length"),equipment.common)
                # Reuse the edit predicate. A malformed or locked source must not
                # prevent the rest of the drawing from opening for repairs.
                is_cable = symbol.id == "network.cable"
                source = try
                    lookup = is_cable ? _bay_load_source : _bay_cable_source
                    lookup(project,view_id,projection.identity.id)
                catch err
                    err isa Union{ServiceError,AIMORAProject.SemanticValidationError} || rethrow()
                    nothing
                end
                if !isnothing(source)
                    instance[is_cable ? "bay_load_source" : "bay_cable_source"] = only(t["label"] for t in ports if t["id"] == source.outgoing.value)
                end
            end
        elseif haskey(semantic_nodes, owner_id)
            port_count[] += 1
            port_count[] <= min(limits.max_semantic_points, 100_000) || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "The electrical terminal display budget was exceeded."))
            port = Dict{String,Any}("id" => owner_id.value, "label" => "Junction",
                "branch" => get(connection_counts, owner_id, 0) > 2,
                "point" => display_point(projection.position))
            if board_tap
                instance["bus_section"] = projection.bus_section.value
                if free_tap && AIMORAProject._movable_section_tap(projection, endpoints, locks)
                    instance["movable_tap_x"] = _drawing_measurement_decimal(projection.position.x)
                    if bay_allowed && contact_counts[projection.semantic_projection] == 1 &&
                        !(projection.layer in locks)
                        instance["can_start_bay"] = true
                    end
                    if section_counts[projection.bus_section] > 1 && contact_counts[projection.semantic_projection] == 1
                        instance["can_remove_tap"] = true
                    end
                end
                port["open"] = free_tap
                port["label"] = port["open"] ? "Available board tap" : "Connected board tap"
            end
            instance["electrical_ports"] = [port]
        end
        asset = get(semantic_assets, owner_id, nothing)
        if !isnothing(asset) && !isnothing(asset.catalog) &&
            asset.asset_type in _PLACEMENT_TYPES
            designator = AIMORAProject._circuit_device_name(project, asset)
            caption = _drafting_equipment_caption(designator, asset)
            if asset.asset_type in _TRANSFORMER_TYPES
                plate = _transformer_nameplate(asset)
                caption = isempty(plate) ? designator : designator * " · " * plate
            end
            display = _equipment_display_name(project, asset)
            form = get(_BUSBAR_FORMS,asset.asset_type,nothing)
            if !isnothing(display) && (isnothing(form) || display != form.spec.label) && !any(spec -> spec.label == display && asset.asset_type == _authoring_type(spec.model),
                    (AIMORACatalogs.EQUIPMENT_AUTHORING..., AIMORACatalogs.THREE_PHASE_AUTHORING...))
                caption *= " · " * display
            end
            x, y = display_point(projection.position)
            horizontal = iszero(mod(rotation.numerator, 180))
            below = horizontal && symbol.id in ("passive.resistor", "passive.inductor",
                "network.cable", "switching.circuit_breaker", "switching.disconnector",
                "machine.synchronous_generator", "power.busbar")
            scale = parse(Float64,string(projection.scale))
            offset = below ? (-18, 19 * scale) : (14 * scale, 4)
            if symbol.id == "power.busbar_span"
                offset = horizontal ? (110 * scale + 10, 4) : (14, -110 * scale)
            end
            if symbol.id in ("switching.circuit_breaker", "switching.disconnector")
                contact = symbol.id == "switching.disconnector" ? "OPEN" : uppercase(state)
                caption *= (horizontal || balanced ? " · " : "\n") * contact
            end
            feeder_device = balanced && symbol.id in ("power.grid_supply", "switching.circuit_breaker",
                "load.static", "transformer.two_winding")
            if !board_notice && !feeder_device && symbol.id in ("power.busbar_span", "switching.disconnector",
                    "machine.synchronous_generator", "power.grid_supply", "switching.circuit_breaker",
                    "load.static", "power.busbar", "machine.induction_motor", "transformer.two_winding",
                    "transformer.three_winding")
                caption *= symbol.id == "switching.disconnector" || (!horizontal &&
                    symbol.id == "switching.circuit_breaker") ? "\nvisual only" : " · visual only"
            end
            # Stack generated labels beside vertical ways. A top-fed load leaves
            # space below the symbol. Preserve explicit drawing labels above.
            if (!horizontal && symbol.id == "network.cable") || asset.asset_type in _TRANSFORMER_TYPES
                caption = replace(caption, " · " => "\n")
            elseif symbol.id == "load.static" && mod(rotation.numerator, 360) == 180
                offset = (-18, 19 * scale)
                caption = replace(caption, " · " => "\n")
            end
            if balanced && symbol.id == "network.cable"
                states = [x.value for x in asset.common if string(x.path) == "flow.closed"]
                if !isempty(states)
                    caption *= length(states) != 1 || !(only(states) isa Bool) ?
                        " · STATE UNKNOWN" : only(states) ? " · CLOSED" : " · OPEN"
                end
            end
            if !isnothing(feeder) && haskey(feeder.captions,owner_id.value)
                caption *= "\n" * get(local_ends,owner_id.value,feeder.captions[owner_id.value])
                asset.asset_type in _TRANSFORMER_TYPES && (offset = (18, -8))
                symbol.id == "load.static" && (offset = (18, -6))
            end
            label_id = AIMORAProject.ProjectId(projection.identity.id.value * ".value_label")
            label = AIMORAProject.DrawingLabel(AIMORAProject.ObjectIdentity(label_id), view_id,
                projection.layer, projection.position, caption, projection.provenance;
                bound_owner = owner_id, bound_field = "id")
            add_item(label, "text", AIMORAProject.DrawingCoordinate[];
                text = caption, rendered_points = [[x + offset[1], y + offset[2]]])
            items[end]["font_point_size"] = 9
        end
        push!(symbol_instances, instance)
    end
    length(items) + length(unsupported) <= limits.max_semantic_ids ||
        throw(ServiceError("RESOURCE_TOO_LARGE", "The drawing display item budget was exceeded."))
    length(items) + length(unsupported) + length(symbol_instances) <= limits.max_semantic_ids ||
        throw(ServiceError("RESOURCE_TOO_LARGE", "The semantic symbol display item budget was exceeded."))
    sort!(items; by = item -> item["owner_id"])
    scene = Dict{String,Any}("items" => items, "unsupported_owner_ids" => sort!(unsupported),
        "symbol_geometries" => symbol_geometries, "symbol_instances" => symbol_instances)
    sheet_index = findfirst(sheet -> sheet.view == view_id, project.drawings.sheets)
    isnothing(sheet_index) && return scene
    sheet = project.drawings.sheets[sheet_index]
    windows = Any[]
    function display_number(value)
        number = parse(Float64, string(value))
        isfinite(number) || throw(ServiceError("RESOURCE_TOO_LARGE", "Sheet geometry exceeds display range."))
        return number
    end
    total = length(items) + length(unsupported) + length(symbol_instances)
    for window in project.drawings.viewports
        window.sheet == sheet.identity.id || continue
        corner, width, height = AIMORAProject.drawing_viewport_frame(sheet, window)
        model = _drafting_scene(project, window.view, limits; layer_filter = window.visible_layers,
            plotting, point_count, port_count, conventions, feeder)
        total += 1 + length(model["items"]) + length(model["symbol_instances"]) +
            length(model["unsupported_owner_ids"])
        total <= limits.max_semantic_ids || throw(ServiceError("RESOURCE_TOO_LARGE",
            "The paper and viewport display item budget was exceeded."))
        push!(windows, Dict("id" => window.identity.id.value, "origin" => display_point(window.origin),
            "clip" => [display_point(corner); display_number(width); display_number(height)],
            "scale" => display_number(window.scale), "rotation" => display_number(window.rotation_degrees),
            "model" => model))
    end
    scene["paper"] = Dict{String,Any}("item_id" => string(parse(UInt64,
        bytes2hex(sha256(sheet.identity.id.value))[1:16]; base = 16)),
        "width" => display_number(sheet.width), "height" => display_number(sheet.height),
        "viewports" => windows)
    function artwork_data(artwork)
        point_count[] += 2 * length(artwork.rules) + length(artwork.cells)
        point_count[] <= limits.max_semantic_points || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "The sheet artwork exceeds the drawing point budget."))
        return Dict{String,Any}("rules" => collect.(artwork.rules),
            "cells" => [Dict("rect" => collect(rect), "text" => text) for (rect, text) in artwork.cells])
    end
    if !isnothing(sheet.frame)
        frame = sheet.frame
        artwork = AIMORAReporting.sheet_frame_artwork(display_number(sheet.width),
            display_number(sheet.height), display_number(frame.margin), frame.columns, frame.rows)
        scene["paper"]["frame"] = merge(artwork_data(artwork), Dict{String,Any}(
            "margin" => _engineering_decimal_text(frame.margin), "columns" => frame.columns, "rows" => frame.rows))
    end
    if !isnothing(sheet.index)
        document = AIMORAProject.drawing_record(project.drawings, sheet.document)
        index = sheet.index
        assets = index.equipment || index.legend ? _sheet_equipment_bindings(project, document, limits; plotting) :
            AIMORAReporting.SheetEquipmentBinding[]
        margin = isnothing(sheet.frame) ? 10.0 : display_number(sheet.frame.margin)
        notes = collect(index.notes)
        data = Dict{String,Any}("equipment" => index.equipment, "legend" => index.legend,
            "notes" => notes, "asset_ids" => [a.id for a in assets])
        try
            artwork = AIMORAReporting.sheet_index_artwork(display_number(sheet.width),
                display_number(sheet.height), margin, index.equipment, index.legend, notes, assets)
            if !isempty(artwork.symbols)
                data["key"] = _sheet_legend_scene(artwork.symbols, point_count, limits)
            end
            merge!(data, artwork_data(artwork))
        catch err
            err isa ArgumentError || rethrow()
            # Preserve the editable drawing if a later asset addition outgrows this page.
            data["warning"] = err.msg
        end
        scene["paper"]["index"] = data
    end
    if !isnothing(sheet.title)
        document = AIMORAProject.drawing_record(project.drawings, sheet.document)
        number = findfirst(==(sheet.identity.id), document.sheets)
        revisions = [(r.revision, r.description, r.author, r.approver) for r in sheet.title.revisions]
        binding = AIMORAReporting.SheetTitleBinding(project.metadata.identity.id.value, sheet.identity.id.value,
            project.metadata.name, sheet.name, number, length(document.sheets), revisions)
        margin = isnothing(sheet.frame) ? 10.0 : display_number(sheet.frame.margin)
        artwork = AIMORAReporting.sheet_title_artwork(display_number(sheet.width),
            display_number(sheet.height), margin, binding; top_aligned = sheet.title.top)
        scene["paper"]["title"] = merge(artwork_data(artwork), Dict{String,Any}(
            "project_id" => binding.project_id, "sheet_id" => binding.sheet_id,
            "top" => sheet.title.top, "revisions" => collect.(revisions)))
    end
    return scene
end

function _drafting_layer_descriptions(project, view_id, limits)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    layers = [Dict("id" => layer.identity.id.value, "name" => layer.name,
        "visible" => layer.visible, "printable" => layer.printable)
        for layer in project.drawings.layers if layer.document == view.document]
    length(layers) <= limits.max_semantic_ids || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Drawing layer metadata exceeds the session item budget."))
    return layers
end

function _drafting_link_descriptions(project, view_id, limits)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    rows = Dict{String,Any}[]
    for link in project.drawings.links
        link.document == view.document || continue
        length(rows) < limits.max_semantic_ids || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "Drawing link count exceeds the semantic identity budget."))
        push!(rows, Dict("id" => link.identity.id.value, "owner_id" => link.owner.value,
            "target" => link.target))
    end
    return rows
end

function _drafting_equipment_rows(project, view)
    owners = Dict(record.identity.id => record.semantic_owner for record in project.graphs.view_projections)
    drawn = Dict(owners[item.semantic_projection] => item.identity.id.value
        for item in project.drawings.projections if item.view == view && haskey(owners, item.semantic_projection))
    return [Dict("owner_id" => asset.identity.id.value,
        "projection_id" => get(drawn, asset.identity.id, ""),
        "name" => AIMORAProject._circuit_device_name(project, asset),
        "model" => asset.asset_type.name.value) for asset in project.asset_library.assets]
end

function _drafting_views(project, view_id, limits)
    view = AIMORAProject.drawing_record(project.drawings, view_id)
    document = AIMORAProject.drawing_record(project.drawings, view.document)
    length(document.views) <= limits.max_semantic_ids || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Drawing view metadata exceeds the session item budget."))
    rows = Dict{String,String}[]
    for id in document.views
        model = AIMORAProject.drawing_record(project.drawings, id)
        model.space == AIMORAProject.DrawingModelSpace || continue
        push!(rows, Dict("id" => id.value, "name" => model.name, "space" => "model"))
    end
    for id in document.sheets
        sheet = AIMORAProject.drawing_record(project.drawings, id)
        push!(rows, Dict("id" => sheet.view.value, "name" => sheet.name, "space" => "paper",
            "sheet_id" => id.value))
    end
    return rows
end

function _model_plot_description(session, parameters, revision)
    project = session.revision.project
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    _required_string(parameters, "plot_view"; maximum_bytes = 1024) == session.view.value &&
        view.space == AIMORAProject.DrawingModelSpace && !haskey(parameters, "sheet_range") ||
        throw(ServiceError("INVALID_REQUEST", "Choose the current model view to plot."))
    model = _drafting_scene(project, session.view, session.limits; plotting = true, feeder = _current_feeder_display(session), conventions = session.symbol_conventions)
    result = Dict{String,Any}("revision" => revision, "view" => session.view.value, "scene" => model)
    if !haskey(parameters, "window")
        result["sizes"] = [Dict("name" => size.name, "width" => size.width, "height" => size.height)
            for size in AIMORAProject.drawing_sheet_sizes()]
        return _bounded_drafting_response(session, result)
    end
    request = parameters["window"]
    request isa AbstractDict && get(request, "center", nothing) isa Bool ||
        throw(ServiceError("INVALID_REQUEST", "Expected model window and centering."))
    function number(key)
        value = get(request, key, nothing)
        value isa Real && !(value isa Bool) && isfinite(value) ||
            throw(ServiceError("INVALID_REQUEST", "Expected finite plot dimensions."))
        return Float64(value)
    end
    width, height, margin = number("width"), number("height"), number("margin")
    box = (number("left"), number("top"), number("right"), number("bottom"))
    scale = haskey(request, "scale") ? number("scale") : nothing
    placement = try
        AIMORAReporting.model_window_placement(width, height, margin, box;
            scale, center = request["center"])
    catch err
        err isa ArgumentError || rethrow()
        throw(ServiceError("INVALID_REQUEST", err.msg))
    end
    viewport = Dict{String,Any}("id" => session.view.value, "model" => model,
        "origin" => collect(placement.origin), "clip" => collect(placement.clip),
        "rotation" => 0, "scale" => placement.scale)
    result["scene"] = Dict{String,Any}("items" => Any[], "unsupported_owner_ids" => String[],
        "paper" => Dict("item_id" => "1", "width" => width, "height" => height,
            "viewports" => [viewport]))
    return _bounded_drafting_response(session, result)
end

# Read a contiguous range in document order without changing session.view,
# selection or history. Limit the combined response while building it.
function _describe_drafting_sheets(session::DraftingSession, parameters)
    revision = drafting_revision(session)
    _required_semantic_revision(parameters) == revision ||
        throw(ServiceError("REVISION_CONFLICT", "The drawing changed before plotting."))
    haskey(parameters, "dxf_view") && return _describe_dxf(session, parameters, revision)
    haskey(parameters, "plot_view") && return _model_plot_description(session, parameters, revision)
    selection = parameters["sheet_range"]
    selection isa AbstractDict || throw(ServiceError("INVALID_REQUEST", "Expected a sheet range."))
    start = _required_nonnegative_integer(selection, "first")
    stop = _required_nonnegative_integer(selection, "last")
    project = session.revision.project
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    document = AIMORAProject.drawing_record(project.drawings, view.document)
    1 <= start <= stop <= length(document.sheets) || throw(ServiceError(
        "INVALID_REQUEST", "Choose a page range from this drawing document."))
    stop - start < session.limits.max_semantic_ids || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Too many sheets. Choose a smaller page range."))
    remaining = session.limits.max_control_frame_bytes - 1024
    pages = Dict{String,Any}[]
    points, ports = Ref(0), Ref(0)
    for position in start:stop
        sheet = AIMORAProject.drawing_record(project.drawings, document.sheets[position])
        scene = _drafting_scene(project, sheet.view, session.limits;
            plotting = true, point_count = points, port_count = ports, feeder = _current_feeder_display(session), conventions = session.symbol_conventions)
        page = Dict{String,Any}("position" => position, "view" => sheet.view.value,
            "name" => sheet.name, "scene" => scene)
        remaining -= ncodeunits(JSON3.write(page)) + 1
        remaining >= 0 || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "The sheet set exceeds the display budget. Choose fewer pages."))
        push!(pages, page)
    end
    return _bounded_drafting_response(session, Dict("revision" => revision, "pages" => pages))
end

function _drafting_description(session::DraftingSession; view_id = session.view)
    project = session.revision.project
    layers = _drafting_layer_descriptions(project, view_id, session.limits)
    description = Dict{String,Any}(
        "drawing_layers" => layers,
        "drawing_blocks" => _drafting_block_descriptions(project, view_id, session.limits),
        "drawing_groups" => _drafting_group_descriptions(project, view_id, session.limits),
        "drawing_selection_sets" => _drafting_selection_set_descriptions(project, view_id, session.limits),
        "drawing_links" => _drafting_link_descriptions(project, view_id, session.limits),
        "drawing_views" => _drafting_views(project, view_id, session.limits),
        "can_edit_sheets" => session.inline_updates,
        "drawing_sheet_sizes" => session.inline_updates ?
            [Dict("name" => size.name, "width" => string(size.width), "height" => string(size.height))
                for size in AIMORAProject.drawing_sheet_sizes()] : Dict{String,String}[],
        "revision" => drafting_revision(session),
        "modified" => session.revision.resolved_hash != session.saved_resolved_hash,
        "drawing_view_id" => view_id.value,
        "drawing_layer_id" => session.layer.value,
        "edit_operations" => ["draw.line", "draw.polyline", "draw.rectangle", "draw.text", "cross_reference.update", "cross_reference.detach", "draw.circle", "draw.arc", "draw.ellipse", "draw.dimension", "draw.radius_dimension", "draw.diameter_dimension", "draw.angle_dimension", "draw.leader", "draw.hatch", "draw.table", "modify.move", "modify.copy", "modify.scale", "modify.rotate", "modify.erase", "modify.mirror_horizontal", "modify.mirror_vertical", "modify.rotate_quarter", "modify.align_anchor_x", "modify.align_anchor_y", "modify.distribute_anchor_x", "modify.distribute_anchor_y", "modify.text", "modify.explode_paths", "modify.join_lines", "layer.create", "layer.update", "layer.delete", "modify.layer", "modify.appearance", "modify.break_at_point", "modify.trim", "modify.reverse_path", "edit.undo", "edit.redo"],
        "can_undo" => !isempty(session.history.undo),
        "can_redo" => !isempty(session.history.redo),
        "drawing_scene" => _drafting_scene(project, view_id, session.limits; feeder = _current_feeder_display(session), conventions = session.symbol_conventions),
    )
    append!(description["edit_operations"], ["clipboard.copy", "clipboard.cut", "clipboard.paste"])
    append!(description["edit_operations"], ["block.create", "block.insert", "block.explode"])
    append!(description["edit_operations"], ["block.rename", "block.delete"])
    push!(description["edit_operations"], "block.rebase")
    push!(description["edit_operations"], "block.add")
    push!(description["edit_operations"], "block.remove")
    append!(description["edit_operations"], ["group.create", "group.rename", "group.ungroup"])
    append!(description["edit_operations"], ["selection_set.create", "selection_set.rename", "selection_set.delete", "selection_set.apply"])
    append!(description["edit_operations"], ["measure.distance", "measure.area"])
    append!(description["edit_operations"], ["modify.extend", "modify.offset_through"])
    append!(description["edit_operations"], ["modify.link", "modify.unlink"])
    push!(description["edit_operations"], "view.switch")
    session.inline_updates && (_is_balanced_feeder(project) || _is_conductor_feeder(project)) &&
        push!(description["edit_operations"], "study.edit_demand")
    session.inline_updates && !isempty(_switchable_links(project)) && push!(description["edit_operations"],"study.switch_link")
    session.inline_updates && append!(description["edit_operations"], ["sheet.create", "sheet.reorder", "sheet.frame", "sheet.title", "sheet.index", "viewport.create"])
    if session.inline_updates && AIMORAProject.drawing_record(project.drawings, session.layer).visible &&
        !isnothing(AIMORAProject.drawing_record(project.drawings, view_id).semantic_view)
        append!(description["edit_operations"], ["conductor.connect", _BOARD_EDIT_OPERATIONS...])
    end
    append!(description["edit_operations"], sort!(collect(keys(_DRAFTING_LAYOUT_MODES))))
    merge!(description, _drafting_study_description(project; writable = session.inline_updates))
    description["equipment"] = _drafting_equipment_rows(project, view_id)
    return _bounded_drafting_response(session, description)
end

function _switch_drafting_view!(session::DraftingSession, request)
    isempty(request["semantic_ids"]) && isempty(_drafting_points(request)) ||
        throw(ServiceError("INVALID_REQUEST", "Switching views does not accept selected objects or points."))
    selected = AIMORAProject.ProjectId(_required_string(request["attributes"], "view_id"; maximum_bytes = 512))
    drawings = session.revision.project.drawings
    previous = AIMORAProject.drawing_record(drawings, session.view)
    target = AIMORAProject.drawing_record(drawings, selected)
    target isa AIMORAProject.DrawingView && target.document == previous.document ||
        throw(ServiceError("INVALID_REQUEST", "Choose a drawing view in the active document."))
    result = merge(_drafting_description(session; view_id = selected), Dict{String,Any}(
        "status" => "accepted", "changed_owner_ids" => String[], "affected_view_ids" => String[],
        "invalidations" => String[], "issues" => Any[]))
    result["equipment_library"] = _drafting_equipment_library(session; view_id = selected)
    _bounded_drafting_response(session, result)
    session.view = selected
    return result
end

function _save_drafting_session!(state, project_id, session, registered_path, parameters)
    _required_semantic_revision(parameters) == drafting_revision(session) ||
        throw(ServiceError("REVISION_CONFLICT", "The drawing changed before save."))
    record = state.projects[project_id]
    record.canonical_path == registered_path ||
        throw(ServiceError("REVISION_CONFLICT", "The project reference changed before save."))
    path = confine_existing_file(state.path_policy, registered_path)
    path == registered_path && endswith(lowercase(path), ".aimora.yaml") ||
        throw(ServiceError("PATH_NOT_ALLOWED", "Save requires the original canonical project file."))
    bounded_file_size(path, session.limits.max_project_bytes)
    sha256_file(path) == record.sha256 ||
        throw(ServiceError("REVISION_CONFLICT", "The project file was changed outside Studio."))
    policy = AIMORAProject.AIMORAFormats.FormatInputPolicy(
        max_document_bytes = session.limits.max_project_bytes)
    saved = try
        AIMORAProject.save_project(path, session.revision.project; overwrite = true, policy,
            expected_source = AIMORAProject.ContentDigest(record.sha256),
            expected_project = session.saved_resolved_hash)
    catch error
        if error isa AIMORAProject.SemanticValidationError
            code = error.code == :project_source_conflict ? "REVISION_CONFLICT" : "SEMANTIC_EDIT_REJECTED"
            throw(ServiceError(code, "The project could not be saved without changing its declared format or source."))
        end
        rethrow()
    end
    isnothing(saved.value) && throw(ServiceError("SEMANTIC_EDIT_REJECTED", "The project could not be serialized."))
    bytes = collect(saved.value.bytes)
    state.projects[project_id] = ProjectRecord(record.id, record.display_name, path,
        length(bytes), bytes2hex(sha256(bytes)))
    session.saved_revision = drafting_revision(session)
    session.saved_resolved_hash = session.revision.resolved_hash
    return Dict("project_id" => project_id, "revision" => session.saved_revision,
        "saved" => true, "modified" => false, "size_bytes" => length(bytes))
end

function _open_drafting_session!(state::ServiceState, record::ProjectRecord, parameters)
    if haskey(state.semantic_edit_providers, record.id)
        provider = state.semantic_edit_providers[record.id]
        isnothing(provider.describe) && throw(ServiceError(
            "INVALID_REQUEST", "The open project already has a different edit provider.",
        ))
        return merge(_project_descriptor(record), provider.describe())
    end
    policy = AIMORAProject.AIMORAFormats.ProjectResolutionPolicy(
        max_files = state.configuration.limits.max_pending_requests,
        max_authoritative_bytes = state.configuration.limits.max_project_bytes,
        max_hashed_resource_bytes = state.configuration.limits.max_project_bytes,
    )
    loaded, inline_updates = AIMORAProject._open_project_for_editing(record.canonical_path, policy)
    isnothing(loaded.value) && throw(ServiceError(
        "INVALID_PROJECT", "The file is not a valid canonical AIMORA project.",
    ))
    project = loaded.value.project
    view_text = get(parameters, "drawing_view_id", nothing)
    views = [view for view in project.drawings.views if
        isnothing(view_text) ? view.space == AIMORAProject.DrawingModelSpace : view.identity.id.value == view_text]
    # A single issued document may identify its opening model through the first sheet.
    if isnothing(view_text) && length(views) > 1 && length(project.drawings.documents) == 1
        sheets = only(project.drawings.documents).sheets
        if !isempty(sheets)
            windows = [window for window in project.drawings.viewports if window.sheet == first(sheets)]
            length(windows) == 1 && filter!(item -> item.identity.id == only(windows).view, views)
        end
    end
    length(views) == 1 || throw(ServiceError(
        "DRAWING_VIEW_REQUIRED", "Choose one existing drawing view to open for editing.",
    ))
    view = only(views)
    layer_text = get(parameters, "drawing_layer_id", nothing)
    layers = [layer for layer in project.drawings.layers if layer.document == view.document &&
        (isnothing(layer_text) || layer.identity.id.value == layer_text)]
    !isempty(layers) || throw(ServiceError(
        "DRAWING_LAYER_REQUIRED", "Choose an existing layer in this drawing document.",
    ))
    # Keep layer editing available even if the last visible layer was hidden before save.
    sort!(layers; by = layer -> (!layer.visible, layer.identity.id.value))
    register_drafting_session!(state, record.id, loaded.value, view.identity.id, first(layers).identity.id;
        inline_updates = inline_updates && endswith(lowercase(record.canonical_path), ".aimora.yaml"))
    return merge(_project_descriptor(record), state.semantic_edit_providers[record.id].describe())
end

function _drafting_points(request)
    # Exact text may be supplied by precision input; pointer coordinates use the
    # round-trip decimal spelling of the admitted finite display number.
    exact = get(request["attributes"], "exact_points", nothing)
    inputs = get(request["attributes"], "coordinate_inputs", nothing)
    isnothing(exact) || isnothing(inputs) || throw(ServiceError(
        "INVALID_REQUEST", "Use exact points or coordinate inputs, not both.",
    ))
    values = isnothing(exact) ? request["points"] : exact
    values isa AbstractVector && length(values) == length(request["points"]) ||
        throw(ServiceError("INVALID_REQUEST", "Exact points must match the display point count."))
    points = AIMORAProject.DrawingCoordinate[]
    for pair in values
        pair isa AbstractVector && length(pair) == 2 ||
            throw(ServiceError("INVALID_REQUEST", "A drafting point requires two coordinates."))
        texts = String[]
        for value in pair
            if isnothing(exact)
                value isa Real && !(value isa Bool) && isfinite(value) ||
                    throw(ServiceError("INVALID_REQUEST", "Drafting coordinates must be finite."))
                push!(texts, string(value))
            else
                value isa AbstractString ||
                    throw(ServiceError("INVALID_REQUEST", "Exact coordinates must be decimal strings."))
                push!(texts, String(value))
            end
        end
        push!(points, AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal(texts[1]),
            AIMORAProject.parse_exact_decimal(texts[2]),
        ))
    end
    if !isnothing(inputs)
        inputs isa AbstractVector && length(inputs) == length(points) ||
            throw(ServiceError("INVALID_REQUEST", "Coordinate input count must match display points."))
        for (index, input) in enumerate(inputs)
            isnothing(input) && continue
            input isa AbstractDict || throw(ServiceError("INVALID_REQUEST", "Invalid coordinate input."))
            if haskey(input, "reference")
                reference = input["reference"]
                reference isa Integer && !(reference isa Bool) && 0 <= reference < index - 1 ||
                    throw(ServiceError("INVALID_REQUEST", "Coordinate references must address earlier points."))
                points[index] = points[Int(reference) + 1]
                continue
            end
            text = _required_string(input, "text"; maximum_bytes = 8192)
            anchor = index > 1 ? points[index - 1] : points[index]
            if index == 1 && startswith(strip(text), "@")
                source_anchor = get(input, "anchor", nothing)
                source_anchor isa AbstractVector && length(source_anchor) == 2 &&
                    all(value -> value isa AbstractString, source_anchor) ||
                    throw(ServiceError("INVALID_REQUEST", "Initial relative input requires an explicit anchor."))
                anchor = AIMORAProject.DrawingCoordinate(
                    AIMORAProject.parse_exact_decimal(source_anchor[1]),
                    AIMORAProject.parse_exact_decimal(source_anchor[2]))
            end
            points[index] = AIMORAProject.resolve_drafting_cartesian(text, anchor)
        end
    end
    return points
end

function _drafting_layout_plan(session::DraftingSession, action, mode, selection)
    project = session.revision.project
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    isnothing(view.semantic_view) && throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
        "Automatic layout requires a schematic model-space view."))
    focus = AIMORAProject.ProjectId[]
    if mode in (AIMORALayout.LayoutLocal, AIMORALayout.LayoutIncremental)
        semantic_owners = Dict(projection.identity.id => projection.semantic_owner
            for projection in project.graphs.view_projections if projection.view == view.semantic_view)
        owners = Set(values(semantic_owners))
        visual_owners = Dict(projection.identity.id => semantic_owners[projection.semantic_projection]
            for projection in project.drawings.projections if projection.view == session.view)
        for id in selection
            owner = get(visual_owners, id, id)
            owner in owners || throw(ServiceError("INVALID_REQUEST",
                "Choose schematic equipment or nodes in the active view for focused layout."))
            push!(focus, owner)
        end
        isempty(focus) && throw(ServiceError("INVALID_REQUEST",
            "Choose schematic equipment or nodes in the active view for focused layout."))
        unique!(focus)
    end
    request = AIMORALayout.LayoutRequest(session.view, session.layer, view.provenance; mode, focus)
    result = try
        AIMORALayout.generate_schematic(project, request)
    catch error
        error isa ArgumentError || rethrow()
        throw(ServiceError("SEMANTIC_EDIT_REJECTED", error.msg))
    end
    result.project.graphs == project.graphs || throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
        "This layout needs a new semantic view inventory. Generate a separate project for review."))
    return AIMORAProject.plan_layout_drawing_edit(project, action, result.project.drawings)
end

function _drafting_direct_conductor_plan(session::DraftingSession, action, selection, points;
    project = session.revision.project)
    session.inline_updates || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "This project needs coherent multi-section publication for electrical connections."))
    length(selection) == 2 && length(points) >= 2 || throw(ServiceError("INVALID_REQUEST",
        "Choose two distinct registered terminals and complete the conductor."))
    visible_layers = Set(layer.identity.id for layer in project.drawings.layers if layer.visible)
    session.layer in visible_layers || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "Choose a visible layer before creating a conductor."))
    physical_ports = Set(port.identity.id for port in project.graphs.ports
        if port.domain.family == AIMORAProject.PhysicalGraph)
    nodes = Set(node.identity.id for node in project.graphs.nodes)
    junctions = Dict(item.identity.id => item.semantic_owner for item in project.graphs.view_projections
        if item.semantic_owner in nodes)
    matches = [Tuple{AIMORAProject.ProjectId,AIMORAProject.DrawingCoordinate}[] for _ in 1:2]
    endpoint_pixels = (first(points), last(points))
    display(point) = (parse(Float64, string(point.x)), parse(Float64, string(point.y)))
    for projection in project.drawings.projections
        projection.view == session.view && projection.layer in visible_layers || continue
        junction = get(junctions, projection.semantic_projection, nothing)
        if !isnothing(junction)
            for endpoint in eachindex(endpoint_pixels)
                display(projection.position) == display(endpoint_pixels[endpoint]) || continue
                push!(matches[endpoint], (junction, projection.position))
            end
        end
        any(binding -> binding.terminal in physical_ports, projection.terminal_bindings) || continue
        offsets = try
            _drafting_projection_terminal_offsets(project, projection)
        catch error
            error isa ServiceError && error.code == "SEMANTIC_EDIT_REJECTED" || rethrow()
            continue
        end
        for binding in projection.terminal_bindings
            binding.terminal in physical_ports || continue
            anchor = _drafting_terminal_anchor(projection, offsets[binding.terminal])
            for endpoint in eachindex(endpoint_pixels)
                display(anchor) == display(endpoint_pixels[endpoint]) || continue
                push!(matches[endpoint], (binding.terminal, anchor))
            end
        end
    end
    for (index, candidates) in enumerate(matches)
        unique!(candidates)
        length(candidates) == 1 && first(only(candidates)) == selection[index] ||
            throw(ServiceError("SEMANTIC_EDIT_REJECTED",
                "A conductor endpoint must identify one visible registered terminal."))
        points[index == 1 ? firstindex(points) : lastindex(points)] = last(only(candidates))
    end
    view = AIMORAProject.drawing_record(project.drawings, session.view)
    contacts = _bus_conductor_contacts(project,selection)
    return AIMORAProject._plan_direct_conductor(project, action, view, session.layer, selection, points;
        common_contacts = contacts)
end

function _drafting_board_plan(session::DraftingSession, action, request, selection, points)
    project = session.revision.project
    operation = request["operation"]
    session.inline_updates || throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
        "Board editing requires an editable model."))
    if operation == "busbar.convert"
        length(selection) == 2 && isempty(points) || throw(ServiceError("INVALID_REQUEST",
            "Select the board line and one registered lead ending on it."))
        return AIMORAProject.plan_bus_section_conversion(project, action, session.view, selection...)
    end
    if operation == "busbar.add_load"
        attrs = request["attributes"]
        length(selection) == 1 && isempty(points) && length(attrs) == 2 &&
            get(attrs,"confirmed",false) === true ||
            throw(ServiceError("INVALID_REQUEST","Select one bay cable and confirm the load destination."))
        return _bay_load_plan(session,action,only(selection),_required_string(attrs,"destination";maximum_bytes=64))
    end
    if operation == "busbar.add_cable"
        attrs = request["attributes"]
        length(selection) == 1 && isempty(points) && length(attrs) == 3 &&
            get(attrs,"confirmed",false) === true && get(attrs,"unit",nothing) == "m" ||
            throw(ServiceError("INVALID_REQUEST","Select one open breaker and confirm a cable length in metres."))
        return _bay_cable_plan(session, action, only(selection), _required_string(attrs,"length"; maximum_bytes=64))
    end
    if operation == "busbar.start_bay"
        attrs = request["attributes"]
        length(selection) == 2 && isempty(points) && length(attrs) == 1 &&
            get(attrs, "confirmed", false) === true || throw(ServiceError("INVALID_REQUEST",
                "Select one unused board tap and confirm the open breaker."))
        return _open_bay_plan(session, action, selection...)
    end
    if operation == "busbar.remove_tap"
        attrs = request["attributes"]
        length(selection) == 2 && isempty(points) && length(attrs) == 1 &&
            get(attrs, "confirmed", false) === true || throw(ServiceError("INVALID_REQUEST",
                "Choose one board and one unused tap and confirm its removal."))
        return AIMORAProject.plan_bus_section_tap_removal(project, action, session.view,
            selection[1], selection[2]; terminal_offsets = _drafting_projection_terminal_offsets)
    end
    if operation == "busbar.move_tap"
        attrs = request["attributes"]
        length(selection) == 2 && isempty(points) && length(attrs) == 1 && haskey(attrs,"x") ||
            throw(ServiceError("INVALID_REQUEST", "Choose one board, one unused tap and an exact X position."))
        x = AIMORAProject.parse_exact_decimal(_required_string(attrs, "x"; maximum_bytes=64))
        return AIMORAProject.plan_bus_section_tap_move(project, action, session.view,
            selection[1], selection[2], x; terminal_offsets = _drafting_projection_terminal_offsets)
    end
    length(selection) == 1 || throw(ServiceError("INVALID_REQUEST", "Select one converted board."))
    attributes = request["attributes"]
    extend_board = get(attributes, "extend_board", false)
    extend_board isa Bool || throw(ServiceError("INVALID_REQUEST","Specify whether to extend the board."))
    terminal_offsets = _drafting_projection_terminal_offsets
    replace_unused = get(attributes, "replace_unused", false)
    replace_unused isa Bool || throw(ServiceError("INVALID_REQUEST", "Specify whether to replace unused taps."))
    if any(key -> haskey(attributes,key), ("first_x","count","spacing"))
        count = get(attributes,"count",nothing)
        isempty(points) && count isa Integer && !(count isa Bool) && 1 <= count <= 64 ||
            throw(ServiceError("INVALID_REQUEST", "Enter a tap count between 1 and 64 without separate points."))
        coordinate(key) = AIMORAProject.parse_exact_decimal(_required_string(attributes, key; maximum_bytes=64))
        return AIMORAProject.plan_bus_section_taps(project, action, session.view, only(selection),
            coordinate("first_x"), Int(count), coordinate("spacing"); replace_unused, extend_board, terminal_offsets)
    end
    return AIMORAProject.plan_bus_section_taps(project, action, session.view, only(selection), points; replace_unused, extend_board, terminal_offsets)
end

function _drafting_plan(session::DraftingSession, request)
    project = session.revision.project
    action = AIMORAProject.ProjectId("action.drafting.h" * bytes2hex(sha256(request["transaction_id"])))
    operation = request["operation"]
    points = _drafting_points(request)
    operation == "calculator.record_series" && return _record_transformer(session,action,request)
    operation == "calculator.apply_length" && return _apply_length_preview(session,action,request)
    operation == "study.switch_link" && return _switch_link(session,action,request)
    operation == "study.edit_demand" && return _feeder_demand_edit(session,action,request)
    if operation == "equipment.place"
        AIMORAProject.drawing_record(project.drawings, session.layer).visible ||
            throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Show the default drawing layer before placement."))
        return _drafting_equipment_placement(session, action, request, points)
    end
    close_path = get(request["attributes"], "close_path", false)
    close_path isa Bool || throw(ServiceError("INVALID_REQUEST", "Path closure must be a boolean."))
    if close_path
        operation in ("draw.line", "draw.polyline") && length(points) >= 3 ||
            throw(ServiceError("INVALID_REQUEST", "Path closure requires at least three line or polyline points."))
        if last(points) != first(points)
            length(points) < session.limits.max_semantic_points ||
                throw(ServiceError("RESOURCE_TOO_LARGE", "The closing point exceeds the drawing point budget."))
            push!(points, first(points))
        end
    end
    selection = AIMORAProject.ProjectId.(request["semantic_ids"])
    operation in _BOARD_EDIT_OPERATIONS &&
        return _drafting_board_plan(session, action, request, selection, points)
    if operation in ("sheet.create", "sheet.reorder", "sheet.frame", "sheet.title", "sheet.index", "viewport.create")
        session.inline_updates || throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
            "Sheet editing requires a compact project."))
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Sheet edits do not accept drawing points."))
        if operation == "sheet.index"
            isempty(selection) || throw(ServiceError("INVALID_REQUEST", "The index belongs to the active sheet."))
            attributes = request["attributes"]
            equipment = get(attributes, "equipment", nothing)
            legend = get(attributes, "legend", nothing)
            notes = get(attributes, "notes", nothing)
            equipment isa Bool && legend isa Bool && notes isa AbstractVector && length(notes) <= 6 &&
                all(line -> line isa AbstractString, notes) ||
                throw(ServiceError("INVALID_REQUEST", "Specify the schedule, legend and up to six notes."))
            index = if equipment || legend || !isempty(notes)
                AIMORAProject.DrawingSheetIndex(equipment, legend, String[line for line in notes])
            end
            return AIMORAProject.plan_sheet_index(project, action, session.view, index)
        end
        if operation == "sheet.title"
            isempty(selection) || throw(ServiceError("INVALID_REQUEST", "Title blocks belong to the active sheet."))
            rows = get(request["attributes"], "revisions", nothing)
            rows isa AbstractVector && length(rows) <= 6 ||
                throw(ServiceError("INVALID_REQUEST", "Provide at most six revision rows."))
            revisions = AIMORAProject.DrawingSheetRevision[]
            for row in rows
                row isa AbstractVector && length(row) == 4 && all(v -> v isa AbstractString, row) ||
                    throw(ServiceError("INVALID_REQUEST", "Expected revision, description, author and approver."))
                push!(revisions, AIMORAProject.DrawingSheetRevision(row...))
            end
            top = get(request["attributes"], "top", false)
            top isa Bool || throw(ServiceError("INVALID_REQUEST", "Specify the title block alignment."))
            title = isempty(revisions) ? nothing : AIMORAProject.DrawingTitleBlock(revisions; top)
            return AIMORAProject.plan_sheet_title(project, action, session.view, title)
        end
        if operation == "sheet.frame"
            isempty(selection) || throw(ServiceError("INVALID_REQUEST", "Frames belong to the active sheet."))
            attributes = request["attributes"]
            enabled = get(attributes, "enabled", nothing)
            enabled isa Bool || throw(ServiceError("INVALID_REQUEST", "Specify whether to display the frame."))
            frame = if enabled
                margin = AIMORAProject.parse_exact_decimal(_required_string(attributes, "margin"; maximum_bytes = 64))
                columns, rows = map(("columns", "rows")) do key
                    value = tryparse(Int, _required_string(attributes, key; maximum_bytes = 4))
                    isnothing(value) && throw(ServiceError("INVALID_REQUEST", "Zone counts must be integers."))
                    value
                end
                AIMORAProject.DrawingSheetFrame(margin, columns, rows)
            end
            return AIMORAProject.plan_sheet_frame(project, action, session.view, frame)
        end
        if operation == "viewport.create"
            attributes = request["attributes"]
            model = AIMORAProject.ProjectId(_required_string(attributes, "model"; maximum_bytes = 1024))
            margin, scale, rotation, x, y = map(("margin", "scale", "rotation", "offset_x", "offset_y")) do key
                AIMORAProject.parse_exact_decimal(_required_string(attributes, key; maximum_bytes = 64))
            end
            return AIMORAProject.plan_drawing_viewport_creation(project, action, session.view,
                model, margin, scale, rotation, AIMORAProject.DrawingCoordinate(x, y), selection)
        end
        if operation == "sheet.reorder"
            return AIMORAProject.plan_drawing_sheet_reorder(project, action, session.view, selection)
        end
        isempty(selection) || throw(ServiceError("INVALID_REQUEST",
            "Creating a sheet does not accept selected objects."))
        attributes = request["attributes"]
        name = _required_string(attributes, "name"; maximum_bytes = 1024)
        dimensions = map(("width", "height")) do key
            AIMORAProject.parse_exact_decimal(_required_string(attributes, key; maximum_bytes = 64))
        end
        return AIMORAProject.plan_drawing_sheet_creation(project, action, session.view, name, dimensions...)
    end
    operation == "conductor.connect" && return _drafting_direct_conductor_plan(session, action, selection, points)
    if operation == "inspector.change_rating"
        session.inline_updates && length(selection) == 1 && isempty(points) ||
            throw(ServiceError("INSPECTOR_EDIT_UNAVAILABLE", "Rating edits require one asset in an inline project."))
        if haskey(request["attributes"], "terminal_inputs")
            length(request["attributes"]) == 1 || _feeder_error("Submit terminal settings separately.")
            return _terminal_inspector_plan(session,action,only(selection),request["attributes"]["terminal_inputs"])
        end
        if haskey(request["attributes"], "model_inputs")
            return _equipment_model_edit(project, action, only(selection), request["attributes"]["model_inputs"])
        end
        if haskey(request["attributes"], "display_name")
            return AIMORAProject._plan_designator_edit(project, action, only(selection),
                _required_string(request["attributes"], "display_name"; maximum_bytes = 64); display_name = true)
        end
        if haskey(request["attributes"], "designator")
            return AIMORAProject._plan_designator_edit(project, action, only(selection),
                _required_string(request["attributes"], "designator"; maximum_bytes = 64))
        end
        asset = AIMORAProject.canonical_asset(project, only(selection))
        isempty(_fixed_port_models(asset)) ||
            _nameplate_error("Use the equipment model inputs for this rating.")
        return AIMORAProject._plan_engineering_field_edit(project, action, only(selection),
            AIMORAProject.FieldPath(request["attributes"]["field"]), request["attributes"]["rating"])
    end
    layout_mode = get(_DRAFTING_LAYOUT_MODES, operation, nothing)
    if !isnothing(layout_mode)
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Automatic layout does not accept drawing points."))
        return _drafting_layout_plan(session, action, layout_mode, selection)
    end
    merge_adjacent = get(request["attributes"], "merge_adjacent_vertices", false)
    merge_adjacent isa Bool || throw(ServiceError("INVALID_REQUEST", "Vertex merging must be a boolean."))
    if operation in ("modify.move", "modify.rotate", "modify.rotate_quarter", "modify.scale") && length(selection) == 1 &&
        !any(key -> haskey(request["attributes"], key),
            ("endpoint_index", "path_vertex_index", "path_segment_index",
             "path_vertex_remove_index", "path_segment_move_index", "ellipse_axis_index", "arc_point_index"))
        selected = only(selection)
        semantic_projections = Set(projection.identity.id for projection in project.graphs.view_projections
            if projection.semantic_owner == selected)
        projections = [projection for projection in project.drawings.projections
            if projection.view == session.view &&
               (projection.identity.id == selected || projection.semantic_projection in semantic_projections)]
        if !isempty(projections)
            length(projections) == 1 || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
                "Choose one explicit projection; this asset has multiple representations in the active view."))
            projection = only(projections)
            isnothing(projection.bus_section) || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
                "Select the board and use Edit Taps to move an unused tap. Connected taps stay in place."))
            if operation == "modify.scale"
                length(points) == 1 && !isempty(projection.terminal_bindings) ||
                    throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Choose equipment and a single size pivot."))
                attributes = request["attributes"]
                any(key -> haskey(attributes,key), ("factor_x","factor_y")) &&
                    throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Use one proportional factor for a symbol."))
                factor = AIMORAProject.parse_exact_decimal(_required_string(attributes, "factor"; maximum_bytes=4096))
                return AIMORAProject.plan_projection_scale(project,action,projection,
                    only(points),factor,_drafting_projection_terminal_offsets)
            elseif operation != "modify.move"
                length(points) == 1 || throw(ServiceError("INVALID_REQUEST",
                    "Equipment rotation requires one pivot point."))
                isempty(projection.terminal_bindings) && throw(ServiceError("SEMANTIC_EDIT_REJECTED",
                    "Choose equipment with registered terminals to rotate."))
                degrees = AIMORAProject.parse_exact_decimal(operation == "modify.rotate_quarter" ? "90" :
                    _required_string(request["attributes"], "angle_degrees"; maximum_bytes = 4096))
                return AIMORAProject.plan_projection_rotation(project, action, projection,
                    only(points), degrees, _drafting_projection_terminal_offsets)
            end
            length(points) == 2 || throw(ServiceError("INVALID_REQUEST",
                "Projection movement requires an origin and destination."))
            terminal_offsets = _drafting_projection_terminal_offsets(project, projection)
            return AIMORAProject.plan_projection_edit(project, action, projection,
                points[1], points[2]; terminal_offsets)
        end
    end
    if operation == "modify.move" && length(selection) == 1
        route_index = findfirst(route -> route.identity.id == only(selection) &&
            !isnothing(route.semantic_connection), project.drawings.routes)
        if !isnothing(route_index)
            route_grips = (("path_vertex_index", :move), ("path_segment_index", :insert),
                ("path_segment_move_index", :segment),
                ("path_vertex_remove_index", :remove))
            selected_grips = [(key, kind) for (key, kind) in route_grips
                if haskey(request["attributes"], key)]
            length(selected_grips) == 1 && length(points) == 2 &&
                !any(key -> haskey(request["attributes"], key),
                    ("endpoint_index", "ellipse_axis_index", "arc_point_index")) ||
                throw(ServiceError("SEMANTIC_EDIT_REJECTED",
                    "Connection endpoints remain attached. Choose one intermediate bend or segment grip."))
            key, kind = only(selected_grips)
            index_text = _required_string(request["attributes"], key; maximum_bytes = 8)
            index = tryparse(Int, index_text)
            isnothing(index) && throw(ServiceError("INVALID_REQUEST", "Route grip index must be an integer."))
            return AIMORAProject.plan_conductor_route_grip(project, action, session.view,
                only(selection), kind, index, points[2], points[1]; merge_adjacent)
        end
    end
    active_view = AIMORAProject.drawing_record(project.drawings, session.view)
    same_document_block_member(owner) = any(block ->
        block.identity.id == owner && block.document == active_view.document, project.drawings.blocks)
    if operation == "block.add"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Adding block members requires one source base point."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        name = _required_string(request["attributes"], "block_name"; maximum_bytes = 1024)
        matches = [block for block in project.drawings.blocks if block.document == view.document && lowercase(block.name) == lowercase(name)]
        length(matches) == 1 || throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Choose one existing block in this document."))
        return AIMORAProject.plan_drafting_block_addition(project, action, session.view,
            only(matches).identity.id, selection, only(points))
    end
    if operation == "block.remove"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Removing block members does not accept points."))
        instance_text = _required_string(request["attributes"], "block_instance_id"; maximum_bytes = 1024)
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        name = _required_string(request["attributes"], "block_name"; maximum_bytes = 1024)
        matches = [block for block in project.drawings.blocks if block.document == view.document && lowercase(block.name) == lowercase(name)]
        length(matches) == 1 || throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Choose one existing block in this document."))
        return AIMORAProject.plan_drafting_block_member_removal(project, action, session.view,
            only(matches).identity.id, selection, AIMORAProject.ProjectId(instance_text))
    end
    if operation == "group.create"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Grouping does not accept points."))
        name = _required_string(request["attributes"], "group_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_group_creation(project, action, session.view, selection, name)
    end
    if operation == "group.ungroup"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Ungrouping does not accept points."))
        name = _required_string(request["attributes"], "group_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_group_ungroup(project, action, session.view, name)
    end
    if operation == "group.rename"
        isempty(selection) && isempty(points) || throw(ServiceError(
            "INVALID_REQUEST", "Group renaming does not accept selected objects or points."))
        name = _required_string(request["attributes"], "group_name"; maximum_bytes = 1024)
        replacement = _required_string(request["attributes"], "new_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_group_rename(project, action, session.view, name, replacement)
    end
    if operation == "selection_set.create"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Selection-set creation does not accept points."))
        name = _required_string(request["attributes"], "selection_set_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_selection_set_creation(project, action, session.view, selection, name)
    end
    if operation == "selection_set.delete"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Selection-set deletion does not accept points."))
        name = _required_string(request["attributes"], "selection_set_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_selection_set_deletion(project, action, session.view, name)
    end
    if operation == "selection_set.rename"
        isempty(selection) && isempty(points) || throw(ServiceError(
            "INVALID_REQUEST", "Selection-set renaming does not accept selected objects or points."))
        name = _required_string(request["attributes"], "selection_set_name"; maximum_bytes = 1024)
        replacement = _required_string(request["attributes"], "new_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_selection_set_rename(
            project, action, session.view, name, replacement)
    end
    if operation in ("modify.scale", "modify.rotate", "modify.rotate_quarter", "modify.mirror_horizontal", "modify.mirror_vertical") &&
        any(id -> begin
            record = AIMORAProject.drawing_record(project.drawings, id)
            record isa AIMORAProject.DrawingEntity && !isnothing(record.block_definition)
        end, selection)
        return _plan_block_aware_transform(session, request, action, points, selection)
    end
    if operation in ("block.rename", "block.delete", "block.rebase")
        isempty(selection) && length(points) == (operation == "block.rebase" ? 1 : 0) ||
            throw(ServiceError("INVALID_REQUEST", "Block management accepts no selected objects; rebasing requires one new base point."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        name = _required_string(request["attributes"], "block_name"; maximum_bytes = 1024)
        matches = [block for block in project.drawings.blocks if block.document == view.document && lowercase(block.name) == lowercase(name)]
        length(matches) == 1 || throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Choose one existing block in this document."))
        block = only(matches)
        if operation == "block.rebase"
            return AIMORAProject.plan_drafting_block_rebase(project, action, session.view, block.identity.id, only(points))
        end
        if operation == "block.delete"
            return AIMORAProject.plan_drafting_block_deletion(project, action, session.view, block.identity.id)
        end
        replacement = _required_string(request["attributes"], "new_name"; maximum_bytes = 1024)
        return AIMORAProject.plan_drafting_block_rename(project, action, session.view, block.identity.id, replacement)
    end
    if operation in ("block.create", "block.insert", "block.explode")
        if operation == "block.explode"
            isempty(points) || throw(ServiceError("INVALID_REQUEST", "Block explosion does not accept points."))
            return AIMORAProject.plan_drafting_block_explosion(project, action, session.view, selection)
        end
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "A block requires one base or insertion point."))
        name = _required_string(request["attributes"], "block_name"; maximum_bytes = 1024)
        if operation == "block.create"
            return AIMORAProject.plan_drafting_block_creation(project, action, session.view, selection, name, only(points))
        end
        isempty(selection) || throw(ServiceError("INVALID_REQUEST", "Block insertion does not accept selected objects."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        blocks = [block for block in project.drawings.blocks if block.document == view.document && lowercase(block.name) == lowercase(name)]
        length(blocks) == 1 || throw(ServiceError("SEMANTIC_EDIT_REJECTED", "Choose one existing block in this document."))
        return AIMORAProject.plan_drafting_block_insertion(project, action, session.view, session.layer,
            only(blocks).identity.id, only(points))
    end
    if operation == "clipboard.paste"
        isempty(selection) && length(points) == 1 || throw(ServiceError(
            "INVALID_REQUEST", "Paste requires one insertion point and no selected owners."))
        text = _required_string(request["attributes"], "clipboard_json";
            maximum_bytes = min(1_048_576, session.limits.max_control_frame_bytes - 1024))
        clipboard = try
            _decode_drafting_clipboard_json(text)
        catch error
            error isa InterruptException && rethrow()
            throw(ServiceError("SEMANTIC_EDIT_REJECTED", "The clipboard is not a supported bounded drafting fragment."))
        end
        return AIMORAProject.plan_drafting_paste(project, action, session.view, clipboard, only(points))
    elseif operation == "clipboard.cut"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Cut requires one clipboard base point."))
        # The commit boundary captures and validates every selected record first.
        return AIMORAProject.plan_drafting_edit(project, action; removals = selection)
    end
    if operation == "modify.reverse_path"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Path reversal does not accept drawing points."))
        return AIMORAProject.plan_drafting_path_reversal(project, action, session.view, selection)
    end
    if operation == "modify.break_at_point"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Split at point requires one exact point."))
        return AIMORAProject.plan_drafting_line_split(project, action, session.view, selection, only(points))
    end
    if operation == "modify.trim"
        length(points) == 2 || throw(ServiceError("INVALID_REQUEST", "Trim requires a cut and a retained-side point."))
        return AIMORAProject.plan_drafting_line_trim(project, action, session.view, selection,
            points[1], points[2])
    end
    if operation == "modify.extend"
        length(points) == 2 || throw(ServiceError("INVALID_REQUEST", "Extend requires an endpoint and a source-side point."))
        return AIMORAProject.plan_drafting_line_extend(project, action, session.view, selection,
            points[1], points[2])
    end
    if operation == "modify.offset_through"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Offset Through Point requires one exact point."))
        return AIMORAProject.plan_drafting_line_offset_through(project, action, session.view,
            selection, only(points))
    end
    if operation in ("modify.link", "modify.unlink")
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Link edits do not accept drawing points."))
        target = operation == "modify.link" ?
            _required_string(request["attributes"], "target"; maximum_bytes = 2048) : nothing
        return AIMORAProject.plan_drafting_link_update(project, action, session.view, selection,
            target)
    end
    if operation == "modify.appearance"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Appearance edits do not accept drawing points."))
        attributes = request["attributes"]
        color = haskey(attributes, "stroke_color") ? _required_string(attributes, "stroke_color"; maximum_bytes = 7) : nothing
        pattern = haskey(attributes, "stroke_pattern") ? _required_string(attributes, "stroke_pattern"; maximum_bytes = 16) : nothing
        width = haskey(attributes, "stroke_width") ?
            AIMORAProject.parse_exact_decimal(_required_string(attributes, "stroke_width"; maximum_bytes = 4096)) : nothing
        plot_width = haskey(attributes, "plot_lineweight") ?
            AIMORAProject.parse_exact_decimal(_required_string(attributes, "plot_lineweight"; maximum_bytes = 4096)) : nothing
        font_family = haskey(attributes, "font_family") ? _required_string(attributes, "font_family"; maximum_bytes = 256) : nothing
        font_point_size = haskey(attributes, "font_point_size") ?
            AIMORAProject.parse_exact_decimal(_required_string(attributes, "font_point_size"; maximum_bytes = 4096)) : nothing
        paragraph_width = haskey(attributes, "paragraph_width") ?
            AIMORAProject.parse_exact_decimal(_required_string(attributes, "paragraph_width"; maximum_bytes = 4096)) : nothing
        for key in ("font_bold", "font_italic")
            !haskey(attributes, key) || attributes[key] isa Bool ||
                throw(ServiceError("INVALID_REQUEST", "Font emphasis must be Boolean."))
        end
        return AIMORAProject.plan_drafting_appearance(project, action, session.view, selection, color, pattern;
            width, plot_width, font_family, font_point_size, font_bold = get(attributes, "font_bold", nothing),
            font_italic = get(attributes, "font_italic", nothing), paragraph_width)
    end
    drawing_layer = session.layer
    if startswith(operation, "draw.")
        if haskey(request["attributes"], "layer_id")
            drawing_layer = AIMORAProject.ProjectId(_required_string(request["attributes"], "layer_id"; maximum_bytes = 1024))
        end
        layer = AIMORAProject.drawing_record(project.drawings, drawing_layer)
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        layer isa AIMORAProject.DrawingLayer && layer.document == view.document && layer.visible ||
            throw(ServiceError("SEMANTIC_EDIT_REJECTED", "New objects require a visible layer in the active drawing document."))
    end
    if operation in ("layer.create", "layer.update", "layer.delete", "modify.layer")
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Layer edits do not accept drawing points."))
        attributes = request["attributes"]
        if operation == "modify.layer"
            layer_id = AIMORAProject.ProjectId(_required_string(attributes, "layer_id"; maximum_bytes = 1024))
            return AIMORAProject.plan_drafting_layer_assignment(project, action, session.view, selection, layer_id)
        end
        isempty(selection) || throw(ServiceError("INVALID_REQUEST", "Layer definitions do not accept selected objects."))
        if operation == "layer.delete"
            layer_id = AIMORAProject.ProjectId(_required_string(attributes, "layer_id"; maximum_bytes = 1024))
            layer_id != session.layer || throw(ServiceError("SEMANTIC_EDIT_REJECTED", "The current drawing layer cannot be deleted."))
            return AIMORAProject.plan_drafting_layer_deletion(project, action, session.view, layer_id)
        end
        name = _required_string(attributes, "name"; maximum_bytes = 1024)
        visible = get(attributes, "visible", true)
        printable = get(attributes, "printable", true)
        visible isa Bool && printable isa Bool || throw(ServiceError("INVALID_REQUEST", "Layer flags must be booleans."))
        if operation == "layer.create"
            return AIMORAProject.plan_drafting_layer_creation(project, action, session.view, name; visible, printable)
        end
        layer_id = AIMORAProject.ProjectId(_required_string(attributes, "layer_id"; maximum_bytes = 1024))
        return AIMORAProject.plan_drafting_layer_update(project, action, session.view, layer_id, name; visible, printable)
    end
    if operation in ("edit.undo", "edit.redo")
        isempty(selection) && isempty(points) || throw(ServiceError(
            "INVALID_REQUEST", "History replay does not accept selected owners or drawing points."))
        history = operation == "edit.undo" ? session.history.undo : session.history.redo
        isempty(history) && throw(ServiceError("DRAFTING_HISTORY_EMPTY", "No retained drawing edit is available."))
        entry = last(history)
        commands = operation == "edit.undo" ? entry.backward : entry.forward
        entry.kind in (:layout, :sheet) && return AIMORAProject.plan_layout_drawing_replay(project, action, commands)
        entry.kind == :board_remove && return AIMORAProject._section_removal_replay(
            project, action, entry.forward, entry.backward, operation == "edit.undo",
            _drafting_projection_terminal_offsets)
        entry.kind == :board_move && return AIMORAProject._section_tap_replay(
            project, action, commands, _drafting_projection_terminal_offsets)
        entry.kind in (:conductor, :board) && return AIMORAProject._plan_direct_conductor_replay(
            project, action, commands; projection_only = entry.kind == :board)
        entry.kind == :bay_extension && return _bay_extension_replay(project,action,commands,operation == "edit.undo")
        entry.kind == :equipment && return AIMORAProject._plan_equipment_placement_replay(project, action, commands)
        if entry.kind == :equipment_model
            replay = [AIMORAProject._semantic_sld_command(action, i, "model_history", c.patch)
                for (i,c) in enumerate(commands)]
            return AIMORAProject._semantic_sld_plan(project, replay; physical_topology_changed =
                any(c -> c.patch isa Union{AIMORAProject.AddGraphElementPatch,AIMORAProject.RemoveGraphElementPatch} ||
                    (c.patch isa AIMORAProject.ReplaceStudyRealizationPatch &&
                     AIMORAProject.terminal_kind(AIMORAProject.canonical_asset(project,c.patch.owner)) === :link), replay))
        end
        entry.kind == :calculation && return AIMORAProject._series_replay(project,action,commands)
        entry.kind == :rating && return AIMORAProject._plan_engineering_field_replay(project, action, commands)
        return AIMORAProject.plan_drafting_command_replay(project, action, commands)
    end
    if operation in ("modify.explode_paths", "modify.join_lines")
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Join and explode do not accept drawing points."))
        for id in selection
            record = AIMORAProject.drawing_record(project.drawings, id)
            record isa AIMORAProject.DrawingEntity && record.container == session.view || throw(ServiceError(
                "INVALID_REQUEST", "Select drafting paths in the active view only."))
        end
        return operation == "modify.join_lines" ?
            AIMORAProject.plan_drafting_line_join(project, action, selection) :
            AIMORAProject.plan_drafting_path_explosion(project, action, selection)
    end
    if operation in ("modify.align_anchor_x", "modify.align_anchor_y", "modify.distribute_anchor_x", "modify.distribute_anchor_y")
        alignment = operation in ("modify.align_anchor_x", "modify.align_anchor_y")
        length(points) == (alignment ? 1 : 0) || throw(ServiceError(
            "INVALID_REQUEST", "Alignment needs one target point; distribution needs no points."))
        for id in selection
            record = AIMORAProject.drawing_record(project.drawings, id)
            record_view = record isa AIMORAProject.DrawingEntity ? record.container :
                record isa Union{AIMORAProject.DrawingRoute,AIMORAProject.DrawingLabel} ? record.view : nothing
            record_view == session.view || throw(ServiceError(
                "INVALID_REQUEST", "Arrange drafting objects in the active drawing view only."))
        end
        axis = endswith(operation, "_x") ? :x : :y
        if alignment
            target = axis == :x ? only(points).x : only(points).y
            return AIMORAProject.plan_drafting_anchor_alignment(project, action, selection, axis, target)
        end
        return AIMORAProject.plan_drafting_anchor_distribution(project, action, selection, axis)
    end
    if operation in ("modify.mirror_horizontal", "modify.mirror_vertical", "modify.rotate_quarter")
        !isempty(selection) && length(points) == 1 || throw(ServiceError(
            "INVALID_REQUEST", "This transform requires selected owners and one pivot or mirror-line point."))
        for id in selection
            record = AIMORAProject.drawing_record(project.drawings, id)
            record_view = record isa AIMORAProject.DrawingEntity ? record.container :
                record isa Union{AIMORAProject.DrawingRoute,AIMORAProject.DrawingLabel} ? record.view : nothing
            (record_view == session.view || same_document_block_member(record_view)) || throw(ServiceError(
                "INVALID_REQUEST", "Transform targets must belong to the active drawing view."))
        end
        if operation == "modify.rotate_quarter"
            return AIMORAProject.plan_drafting_quarter_rotation(project, action, selection, points[1])
        end
        axis = operation == "modify.mirror_vertical" ? :vertical : :horizontal
        coordinate = axis == :vertical ? points[1].x : points[1].y
        return AIMORAProject.plan_drafting_axis_mirror(project, action, selection, axis, coordinate)
    end
    if operation == "draw.ellipse"
        isempty(selection) && length(points) == 2 || throw(ServiceError(
            "INVALID_REQUEST", "An ellipse requires two bounding corners and no selected owners."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        return AIMORAProject.plan_drafting_ellipse(project, action,
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".entity")),
            session.view, drawing_layer, points[1], points[2], view.provenance)
    end
    if operation == "draw.arc"
        isempty(selection) && length(points) == 3 || throw(ServiceError(
            "INVALID_REQUEST", "An arc requires start, through, and end points and no selected owners."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        return AIMORAProject.plan_drafting_arc(project, action,
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".entity")),
            session.view, drawing_layer, points[1], points[2], points[3], view.provenance)
    end
    if operation == "draw.dimension"
        isempty(selection) && length(points) == 3 || throw(ServiceError(
            "INVALID_REQUEST", "A dimension requires two extension origins, one offset point, and no selected owners."))
        first_point, second_point, offset_point = points
        display_exact(value) = Float64(BigFloat(value.numerator) / BigFloat(value.denominator))
        dx = display_exact(AIMORAProject.exact_rational(second_point.x) -
            AIMORAProject.exact_rational(first_point.x))
        dy = display_exact(AIMORAProject.exact_rational(second_point.y) -
            AIMORAProject.exact_rational(first_point.y))
        length_value = hypot(dx, dy)
        isfinite(length_value) && length_value > 0 || throw(ServiceError(
            "INVALID_REQUEST", "Dimension extension origins must be distinct."))
        offset = ((display_exact(AIMORAProject.exact_rational(offset_point.x) -
            AIMORAProject.exact_rational(first_point.x)) * -dy) +
            (display_exact(AIMORAProject.exact_rational(offset_point.y) -
                AIMORAProject.exact_rational(first_point.y)) * dx)) / length_value
        isfinite(offset) && abs(offset) > 1.0e-12 || throw(ServiceError(
            "INVALID_REQUEST", "Dimension offset must be nonzero."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        dimension = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".dimension")),
            session.view, drawing_layer, AIMORAProject.ProjectId("entity.dimension"), points,
            view.provenance)
        return AIMORAProject.plan_drafting_edit(project, action; additions = [dimension])
    end
    if operation in ("draw.radius_dimension", "draw.diameter_dimension")
        isempty(selection) && length(points) == 2 || throw(ServiceError(
            "INVALID_REQUEST", "A radial dimension requires a center, circumference point, and no selected owners."))
        points[1] != points[2] || throw(ServiceError(
            "INVALID_REQUEST", "A radial dimension requires distinct points."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        radial = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".dimension")),
            session.view, drawing_layer,
            AIMORAProject.ProjectId(operation == "draw.radius_dimension" ?
                "entity.radius_dimension" : "entity.diameter_dimension"),
            points, view.provenance)
        return AIMORAProject.plan_drafting_edit(project, action; additions = [radial])
    end
    if operation == "draw.angle_dimension"
        isempty(selection) && length(points) == 3 || throw(ServiceError(
            "INVALID_REQUEST", "An angular dimension requires a vertex, two ray points, and no selected owners."))
        vertex, first_ray, second_ray = points
        first_x = AIMORAProject.exact_rational(first_ray.x) - AIMORAProject.exact_rational(vertex.x)
        first_y = AIMORAProject.exact_rational(first_ray.y) - AIMORAProject.exact_rational(vertex.y)
        second_x = AIMORAProject.exact_rational(second_ray.x) - AIMORAProject.exact_rational(vertex.x)
        second_y = AIMORAProject.exact_rational(second_ray.y) - AIMORAProject.exact_rational(vertex.y)
        (first_x != 0 || first_y != 0) && (second_x != 0 || second_y != 0) ||
            throw(ServiceError("INVALID_REQUEST", "Angular dimension rays must have nonzero length."))
        first_x * second_y != first_y * second_x || throw(ServiceError(
            "INVALID_REQUEST", "Angular dimension rays must not be collinear."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        angular = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".dimension")),
            session.view, drawing_layer, AIMORAProject.ProjectId("entity.angle_dimension"),
            points, view.provenance)
        return AIMORAProject.plan_drafting_edit(project, action; additions = [angular])
    end
    if operation == "draw.hatch"
        isempty(selection) && length(points) >= 3 || throw(ServiceError(
            "INVALID_REQUEST", "A hatch requires at least three boundary points and no selected owners."))
        AIMORAProject.measure_drafting_area(points)
        any(point -> point != first(points), points) || throw(ServiceError(
            "INVALID_REQUEST", "A hatch boundary must have nonzero extent."))
        all(index -> points[index] != points[index + 1], 1:(length(points) - 1)) ||
            throw(ServiceError("INVALID_REQUEST", "Hatch boundary segments must have nonzero extent."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        hatch = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".hatch")),
            session.view, drawing_layer, AIMORAProject.ProjectId("entity.hatch"), points,
            view.provenance)
        return AIMORAProject.plan_drafting_edit(project, action; additions = [hatch])
    end
    if operation == "draw.leader"
        isempty(selection) && length(points) >= 2 || throw(ServiceError(
            "INVALID_REQUEST", "A leader requires at least two points and no selected owners."))
        any(point -> point != first(points), points) || throw(ServiceError(
            "INVALID_REQUEST", "Leader geometry must have nonzero extent."))
        all(index -> points[index] != points[index + 1], 1:(length(points) - 1)) ||
            throw(ServiceError("INVALID_REQUEST", "Leader segments must have nonzero extent."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        leader = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".leader")),
            session.view, drawing_layer, AIMORAProject.ProjectId("entity.leader"), points,
            view.provenance)
        annotation = _required_string(request["attributes"], "text"; maximum_bytes = 65536)
        any(character -> character in ('\n', '\r'), annotation) && throw(ServiceError(
            "INVALID_REQUEST", "Leader annotation must be a single line of text."))
        label = AIMORAProject.DrawingLabel(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".annotation")),
            session.view, drawing_layer, last(points), annotation, view.provenance)
        return AIMORAProject.plan_drafting_edit(project, action;
            additions = AIMORAProject.CanonicalDrawingRecord[leader, label])
    end
    if operation == "draw.table"
        isempty(selection) && length(points) == 1 || throw(ServiceError(
            "INVALID_REQUEST", "A table requires one insertion point and no selected owners."))
        raw_rows = get(request["attributes"], "rows", nothing)
        raw_rows isa AbstractVector && !isempty(raw_rows) ||
            throw(ServiceError("INVALID_REQUEST", "A table requires at least one row of cells."))
        length(raw_rows) <= 64 || throw(ServiceError(
            "RESOURCE_TOO_LARGE", "A table is limited to 64 rows."))
        rows = Vector{String}[]
        column_count = nothing
        for raw_row in raw_rows
            raw_row isa AbstractVector && !isempty(raw_row) || throw(ServiceError(
                "INVALID_REQUEST", "Every table row must contain at least one cell."))
            isnothing(column_count) ? (column_count = length(raw_row)) :
                length(raw_row) == column_count || throw(ServiceError(
                    "INVALID_REQUEST", "Table rows must have the same number of cells."))
            length(raw_row) <= 16 || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "A table is limited to 16 columns."))
            row = String[]
            for raw_cell in raw_row
                raw_cell isa AbstractString || throw(ServiceError(
                    "INVALID_REQUEST", "Table cells must contain text."))
                cell = String(raw_cell)
                ncodeunits(cell) <= 1024 && !any(character -> character in ('\n', '\r'), cell) ||
                    throw(ServiceError("INVALID_REQUEST", "Table cells must be single-line text within 1024 bytes."))
                push!(row, cell)
            end
            push!(rows, row)
        end
        width = try
            AIMORAProject.parse_exact_decimal(_required_string(
                request["attributes"], "cell_width"; maximum_bytes = 4096))
        catch error
            error isa ServiceError && rethrow()
            throw(ServiceError("INVALID_REQUEST", "Table cell width must be a finite decimal."))
        end
        height = try
            AIMORAProject.parse_exact_decimal(_required_string(
                request["attributes"], "cell_height"; maximum_bytes = 4096))
        catch error
            error isa ServiceError && rethrow()
            throw(ServiceError("INVALID_REQUEST", "Table cell height must be a finite decimal."))
        end
        width_exact = AIMORAProject.exact_rational(width)
        height_exact = AIMORAProject.exact_rational(height)
        exact_zero = AIMORAProject.ExactRational(0)
        exact_limit = AIMORAProject.ExactRational(100_000)
        exact_zero < width_exact && exact_zero < height_exact ||
            throw(ServiceError("INVALID_REQUEST", "Table cell dimensions must be positive."))
        width_exact <= exact_limit && height_exact <= exact_limit ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "Table cell dimensions exceed the drawing range."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        row_count = length(rows)
        column_count = something(column_count)
        (row_count + 1) * (column_count + 1) <= session.limits.max_semantic_ids ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "The table grid exceeds the drawing item budget."))
        function table_coordinate(column_index, row_index)
            x_offset = AIMORAProject.ExactDecimal(width.coefficient * column_index, width.exponent)
            y_offset = AIMORAProject.ExactDecimal(-height.coefficient * row_index, height.exponent)
            return AIMORAProject.DrawingCoordinate(
                AIMORAProject._drafting_coordinate_sum(only(points).x, x_offset),
                AIMORAProject._drafting_coordinate_sum(only(points).y, y_offset))
        end
        additions = AIMORAProject.CanonicalDrawingRecord[]
        members = AIMORAProject.ProjectId[]
        grid_line_count = row_count + column_count + 2
        grid_line_count + row_count * column_count + 1 <= session.limits.max_semantic_ids ||
            throw(ServiceError("RESOURCE_TOO_LARGE", "The table exceeds the drawing item budget."))
        for row_index in 0:row_count
            id = AIMORAProject.ProjectId(action.value * ".table.row" * string(row_index))
            push!(additions, AIMORAProject.DrawingEntity(
                AIMORAProject.ObjectIdentity(id), session.view, drawing_layer,
                AIMORAProject.ProjectId("entity.line"),
                [table_coordinate(0, row_index), table_coordinate(column_count, row_index)],
                view.provenance))
            push!(members, id)
        end
        for column_index in 0:column_count
            id = AIMORAProject.ProjectId(action.value * ".table.column" * string(column_index))
            push!(additions, AIMORAProject.DrawingEntity(
                AIMORAProject.ObjectIdentity(id), session.view, drawing_layer,
                AIMORAProject.ProjectId("entity.line"),
                [table_coordinate(column_index, 0), table_coordinate(column_index, row_count)],
                view.provenance))
            push!(members, id)
        end
        x_padding = AIMORAProject.ExactDecimal(width.coefficient, width.exponent - 1)
        y_padding = AIMORAProject.ExactDecimal(height.coefficient, height.exponent - 1)
        for row_index in 1:row_count, column_index in 1:column_count
            text = rows[row_index][column_index]
            isempty(strip(text)) && continue
            origin = table_coordinate(column_index - 1, row_index - 1)
            anchor = AIMORAProject.DrawingCoordinate(
                AIMORAProject._drafting_coordinate_sum(origin.x, x_padding),
                AIMORAProject._drafting_coordinate_sum(origin.y,
                    AIMORAProject.ExactDecimal(-y_padding.coefficient, y_padding.exponent)))
            id = AIMORAProject.ProjectId(action.value * ".table.cell.r" *
                string(row_index) * ".c" * string(column_index))
            push!(additions, AIMORAProject.DrawingLabel(
                AIMORAProject.ObjectIdentity(id), session.view, drawing_layer, anchor,
                text, view.provenance))
            push!(members, id)
        end
        group_name = "Table " * action.value
        any(group -> group.view == session.view &&
            lowercase(group.name) == lowercase(group_name), project.drawings.groups) &&
            throw(ServiceError("INVALID_REQUEST", "A table with this transaction identity already exists."))
        group = AIMORAProject.DrawingGroup(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".table.group")),
            session.view, group_name, members, view.provenance)
        push!(additions, group)
        return AIMORAProject.plan_drafting_edit(project, action; additions,
            allow_group_changes = true)
    end
    if operation == "cross_reference.update"
        length(selection) == 1 && length(points) == 1 || throw(ServiceError(
            "INVALID_REQUEST", "Associative annotation requires one semantic owner and one anchor point."))
        attributes = request["attributes"]
        text = _required_string(attributes, "text"; maximum_bytes = 65536)
        field = _required_string(attributes, "bound_field"; maximum_bytes = 256)
        owner = only(selection)
        matching_label = nothing
        for candidate in project.drawings.labels
            candidate.view == session.view && candidate.bound_owner == owner &&
                candidate.bound_field == field || continue
            isnothing(matching_label) || throw(ServiceError(
                "INVALID_PROJECT", "The active view contains duplicate labels for this semantic field."))
            matching_label = candidate
        end
        identity = isnothing(matching_label) ?
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".cross_reference")) :
            matching_label.identity
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        label = AIMORAProject.DrawingLabel(
            identity,
            session.view,
            drawing_layer,
            only(points),
            text,
            view.provenance;
            bound_owner = owner,
            bound_field = field,
        )
        return AIMORAProject.plan_cross_reference_label(project, action, label)
    end
    if operation == "cross_reference.detach"
        length(selection) == 1 && isempty(points) || throw(ServiceError(
            "INVALID_REQUEST", "Detaching an associative annotation requires one selected label and no points."))
        return AIMORAProject.plan_cross_reference_detachment(project, action, only(selection))
    end
    if operation == "draw.text"
        isempty(selection) || throw(ServiceError("INVALID_REQUEST", "New text does not accept selected labels."))
    elseif operation == "modify.text"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Text replacement does not move label anchors."))
        for id in selection
            record = AIMORAProject.drawing_record(project.drawings, id)
            record isa AIMORAProject.DrawingLabel || throw(ServiceError(
                "INVALID_REQUEST", "Select drafting labels in the active view only."))
            active_view = AIMORAProject.drawing_record(project.drawings, session.view)
            owner = AIMORAProject.drawing_record(project.drawings, record.view)
            direct_view_label = record.view == session.view
            block_label = owner isa AIMORAProject.DrawingBlockDefinition &&
                owner.document == active_view.document
            direct_view_label || block_label || throw(ServiceError(
                "INVALID_REQUEST", "Select drafting labels in the active drawing document."))
        end
        text = _required_string(request["attributes"], "text"; maximum_bytes = 65536)
        return AIMORAProject.plan_drafting_text_replacement(project, action, selection, text)
    end
    if operation == "draw.text"
        isempty(selection) && length(points) == 1 || throw(ServiceError(
            "INVALID_REQUEST", "Text requires one insertion point and no selected owners.",
        ))
        text = _required_string(request["attributes"], "text"; maximum_bytes = 65536)
        any(character -> character in ('\r', '\0'), text) && throw(ServiceError(
            "INVALID_REQUEST", "Text requires LF line breaks and must not contain NUL.",
        ))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        label = AIMORAProject.DrawingLabel(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".label")),
            session.view, drawing_layer, only(points), text, view.provenance,
        )
        return AIMORAProject.plan_drafting_edit(project, action; additions = [label])
    end
    if operation in ("draw.line", "draw.polyline", "draw.rectangle", "draw.circle")
        isempty(selection) || throw(ServiceError("INVALID_REQUEST", "New drafting geometry has no selected owners."))
        valid_count = operation in ("draw.line", "draw.polyline") ? length(points) >= 2 : length(points) == 2
        valid_count || throw(ServiceError("INVALID_REQUEST", "The drafting command has an invalid point count."))
        any(point -> point != first(points), points) ||
            throw(ServiceError("INVALID_REQUEST", "Drafting geometry must have nonzero extent."))
        view = AIMORAProject.drawing_record(project.drawings, session.view)
        if operation == "draw.line"
            length(points) - 1 <= session.limits.max_semantic_ids || throw(ServiceError(
                "RESOURCE_TOO_LARGE", "The line sequence exceeds the drawing item budget.",
            ))
            all(index -> points[index] != points[index + 1], 1:(length(points) - 1)) ||
                throw(ServiceError("INVALID_REQUEST", "Every line segment must have nonzero extent."))
            lines = AIMORAProject.DrawingEntity[
                AIMORAProject.DrawingEntity(
                    AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value *
                        (length(points) == 2 ? ".entity" : ".entity.segment$index"))),
                    session.view, drawing_layer, AIMORAProject.ProjectId("entity.line"),
                    points[index:(index + 1)], view.provenance,
                ) for index in 1:(length(points) - 1)
            ]
            return AIMORAProject.plan_drafting_edit(project, action; additions = lines)
        end
        if operation == "draw.rectangle"
            return AIMORAProject.plan_drafting_rectangle(project, action,
                AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".entity")),
                session.view, drawing_layer, points[1], points[2], view.provenance)
        end
        entity = AIMORAProject.DrawingEntity(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId(action.value * ".entity")),
            session.view, drawing_layer,
            AIMORAProject.ProjectId(operation == "draw.line" ? "entity.line" :
                operation == "draw.circle" ? "entity.circle" : "entity.polyline"),
            points, view.provenance,
        )
        return AIMORAProject.plan_drafting_edit(project, action; additions = [entity])
    end
    isempty(selection) && throw(ServiceError("INVALID_REQUEST", "Select drafting records first."))
    for id in selection
        record = AIMORAProject.drawing_record(project.drawings, id)
        owner_view = record isa AIMORAProject.DrawingEntity ? record.container :
            record isa Union{AIMORAProject.DrawingLabel,AIMORAProject.DrawingRoute} ? record.view : nothing
        if operation in ("modify.move", "modify.rotate", "modify.scale") && owner_view != session.view
            same_document_block_member(owner_view) && continue
        end
        owner_view == session.view || throw(ServiceError(
            "INVALID_REQUEST", "Selected drafting records must belong to the active view.",
        ))
    end
    if operation == "modify.rotate"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Rotation requires one pivot point."))
        degrees = AIMORAProject.parse_exact_decimal(
            _required_string(request["attributes"], "angle_degrees"; maximum_bytes = 4096))
        return AIMORAProject.plan_drafting_rotation(project, action, selection, only(points), degrees)
    end
    if operation == "modify.scale"
        length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Scale requires one pivot point."))
        attributes = request["attributes"]
        has_horizontal_scale = haskey(attributes, "factor_x")
        has_vertical_scale = haskey(attributes, "factor_y")
        has_axis_scale = has_horizontal_scale || has_vertical_scale
        has_axis_scale && !(has_horizontal_scale && has_vertical_scale) && throw(ServiceError(
            "INVALID_REQUEST", "Axis scaling requires both factor_x and factor_y."))
        factor = if has_axis_scale
            (AIMORAProject.parse_exact_decimal(_required_string(attributes, "factor_x"; maximum_bytes = 4096)),
                AIMORAProject.parse_exact_decimal(_required_string(attributes, "factor_y"; maximum_bytes = 4096)))
        else
            AIMORAProject.parse_exact_decimal(
                _required_string(attributes, "factor"; maximum_bytes = 4096))
        end
        return AIMORAProject.plan_drafting_scale(project, action, selection, only(points), factor)
    end
    if operation in ("modify.move", "modify.copy")
        length(points) == 2 || throw(ServiceError("INVALID_REQUEST", "Move or copy requires base and destination points."))
        if operation == "modify.copy"
            return AIMORAProject.plan_drafting_copy(project, action, selection, points[1], points[2])
        end
        grip_keys = ("ellipse_axis_index", "arc_point_index", "endpoint_index", "path_vertex_index", "path_segment_index",
            "path_vertex_remove_index", "path_segment_move_index")
        count(key -> haskey(request["attributes"], key), grip_keys) <= 1 ||
            throw(ServiceError("INVALID_REQUEST", "Choose exactly one kind of drafting grip."))
        if haskey(request["attributes"], "path_segment_move_index")
            index = tryparse(Int, _required_string(request["attributes"],
                "path_segment_move_index"; maximum_bytes = 8))
            isnothing(index) && throw(ServiceError("INVALID_REQUEST", "Path segment index must be an integer."))
            return AIMORAProject.plan_drafting_path_segment(project, action, session.view,
                selection, index, points[1], points[2])
        end
        if haskey(request["attributes"], "path_vertex_remove_index")
            index = tryparse(Int, _required_string(request["attributes"],
                "path_vertex_remove_index"; maximum_bytes = 8))
            isnothing(index) && throw(ServiceError("INVALID_REQUEST", "Path vertex index must be an integer."))
            return AIMORAProject.plan_drafting_path_vertex_removal(project, action,
                session.view, selection, index)
        end
        for (key, planner) in (("ellipse_axis_index", AIMORAProject.plan_drafting_ellipse_axis),
            ("path_vertex_index", AIMORAProject.plan_drafting_path_vertex),
            ("path_segment_index", AIMORAProject.plan_drafting_path_insertion))
            if haskey(request["attributes"], key)
                index = tryparse(Int, _required_string(request["attributes"], key; maximum_bytes = 8))
                isnothing(index) && throw(ServiceError("INVALID_REQUEST", "Path grip index must be an integer."))
                if key == "path_vertex_index"
                    return AIMORAProject.plan_drafting_path_vertex(project, action, session.view,
                        selection, index, points[2]; merge_adjacent)
                end
                return planner(project, action, session.view, selection, index, points[2])
            end
        end
        if haskey(request["attributes"], "arc_point_index")
            haskey(request["attributes"], "endpoint_index") && throw(ServiceError(
                "INVALID_REQUEST", "Choose either a line endpoint or an arc defining point."))
            arc_point_index = tryparse(Int, _required_string(request["attributes"],
                "arc_point_index"; maximum_bytes = 8))
            isnothing(arc_point_index) && throw(ServiceError(
                "INVALID_REQUEST", "Arc point index must be 1, 2, or 3."))
            return AIMORAProject.plan_drafting_arc_point(project, action, session.view,
                selection, arc_point_index, points[2])
        end
        if haskey(request["attributes"], "endpoint_index")
            endpoint_index = tryparse(Int,
                _required_string(request["attributes"], "endpoint_index"; maximum_bytes = 8))
            isnothing(endpoint_index) && throw(ServiceError("INVALID_REQUEST",
                "Line endpoint index must be 1 or 2."))
            return AIMORAProject.plan_drafting_line_endpoint(project, action, session.view,
                selection, endpoint_index, points[2])
        end
        return AIMORAProject.plan_drafting_translation(project, action, selection, points[1], points[2])
    elseif operation == "modify.erase"
        isempty(points) || throw(ServiceError("INVALID_REQUEST", "Erase does not accept points."))
        if session.inline_updates && length(selection) == 1
            selected = only(selection)
            index = findfirst(item -> item.identity.id == selected, project.drawings.projections)
            owner = if isnothing(index)
                selected
            else
                projection = project.drawings.projections[index]
                only(item.semantic_owner for item in project.graphs.view_projections
                    if item.identity.id == projection.semantic_projection)
            end
            find_asset = findfirst(item -> item.identity.id == owner, project.asset_library.assets)
            if !isnothing(find_asset) && project.asset_library.assets[find_asset].asset_type in _PLACEMENT_TYPES
                asset = project.asset_library.assets[find_asset]
                form = get(_BUSBAR_FORMS,asset.asset_type,nothing)
                if !isnothing(form) && get(form.model,"common_node",false)
                    ports = Set(p.identity.id for p in project.graphs.ports if p.owner == owner)
                    any(c -> c.port in ports,project.graphs.physical_connections) &&
                        _nameplate_error("Undo the tap connections before erasing the busbar. Its node still joins the attached ways.")
                end
                return AIMORAProject.plan_physical_asset_deletion(project, action, owner)
            end
        end
        return AIMORAProject.plan_drafting_edit(project, action; removals = selection)
    end
    throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE", "This session does not implement the requested edit."))
end

function _commit_drafting!(session::DraftingSession, request)
    request["base_revision"] == drafting_revision(session) || return Dict{String,Any}(
        "status" => "conflict", "revision" => drafting_revision(session), "issues" => Any[],
    )
    try
        clipboard_json = nothing
        request["operation"] == "view.switch" && return _switch_drafting_view!(session, request)
        if request["operation"] in ("measure.distance", "measure.area")
            return _drafting_measurement_response(session, request)
        end
        if request["operation"] in ("clipboard.copy", "clipboard.cut")
            points = _drafting_points(request)
            length(points) == 1 || throw(ServiceError("INVALID_REQUEST", "Clipboard capture requires one base point."))
            clipboard = AIMORAProject.capture_drafting_clipboard(session.revision.project,
                session.view, AIMORAProject.ProjectId.(request["semantic_ids"]), only(points))
            clipboard_json = try
                _encode_drafting_clipboard_json(clipboard;
                    max_bytes = min(1_048_576, session.limits.max_control_frame_bytes - 1024))
            catch error
                error isa ArgumentError || rethrow()
                throw(ServiceError("RESOURCE_TOO_LARGE", "The clipboard fragment exceeds transport limits."))
            end
            if request["operation"] == "clipboard.copy"
                result = merge(_drafting_description(session), Dict{String,Any}(
                    "status" => "accepted", "clipboard_json" => clipboard_json,
                    "changed_owner_ids" => String[], "affected_view_ids" => String[],
                    "invalidations" => String[], "issues" => Any[]))
                return _bounded_drafting_response(session, result)
            end
        end
        plan = _drafting_plan(session, request)
        if isnothing(plan)
            return _bounded_drafting_response(session, merge(_drafting_description(session), Dict{String,Any}(
                "status" => "accepted", "changed_owner_ids" => String[], "affected_view_ids" => String[],
                "invalidations" => String[], "issues" => Any[])))
        end
        history_operation = request["operation"] in ("edit.undo", "edit.redo")
        operation = request["operation"]
        history_kind = if operation in ("sheet.create", "sheet.reorder", "sheet.frame", "sheet.title", "sheet.index", "viewport.create")
            :sheet
        elseif haskey(_DRAFTING_LAYOUT_MODES, operation)
            :layout
        elseif operation == "busbar.remove_tap"
            :board_remove
        elseif operation == "busbar.move_tap"
            :board_move
        elseif operation in ("busbar.convert", "busbar.add_taps")
            :board
        elseif operation in ("busbar.add_cable","busbar.add_load")
            :bay_extension
        elseif operation == "conductor.connect"
            :conductor
        elseif operation in ("equipment.place", "busbar.start_bay") || (operation == "modify.erase" && plan isa AIMORAProject.SemanticSldEditPlan)
            :equipment
        elseif operation in ("calculator.apply_length","calculator.record_series")
            :calculation
        elseif operation in ("study.edit_demand","study.switch_link")
            :equipment_model
        elseif operation == "inspector.change_rating"
            any(k -> haskey(request["attributes"],k),("terminal_inputs","model_inputs")) ? :equipment_model : :rating
        else
            :drawing
        end
        history_entry = history_operation ? nothing : DraftingHistoryEntry(plan.commands,
            AIMORAProject.inverse_commands(session.revision.project, plan.commands); kind = history_kind)
        transaction = AIMORAProject.begin_project_transaction(session.revision)
        if plan isa AIMORAProject.SemanticSldEditPlan
            AIMORAProject.apply_semantic_sld_edit!(transaction, plan)
        else
            AIMORAProject.apply_drafting_edit!(transaction, plan)
        end
        previous_view = AIMORAProject.drawing_record(session.revision.project.drawings, session.view)
        provenance = AIMORAProject.RevisionProvenance(
            AIMORAProject.ProjectId("action.drafting.h" * bytes2hex(sha256(request["transaction_id"]))),
            now(UTC), previous_view.provenance,
        )
        revision = AIMORAProject.commit!(
            transaction, session.revision, session.revision.source_hash,
            AIMORAProject.project_resolved_hash(transaction.working), provenance,
        )
        invalidations = ["views"]
        for (scope, name) in ((AIMORAProject.InvalidateStudyResults, "study_results"),
                (AIMORAProject.InvalidateWorkflowResults, "workflow_results"))
            any(impact -> scope in impact.scopes, plan.invalidations) && push!(invalidations, name)
        end
        view_id = session.view
        if !any(view -> view.identity.id == view_id, revision.project.drawings.views)
            fallback = findfirst(view -> view.document == previous_view.document &&
                view.space == AIMORAProject.DrawingModelSpace, revision.project.drawings.views)
            isnothing(fallback) && throw(ServiceError("DRAWING_VIEW_REQUIRED",
                "The drawing has no model-space view to return to."))
            view_id = revision.project.drawings.views[fallback].identity.id
        end
        result = Dict{String,Any}(
            "status" => "accepted", "revision" => "sha256:" * revision.id.sha256,
            "modified" => revision.resolved_hash != session.saved_resolved_hash,
            "changed_owner_ids" => [id.value for id in plan.changed_owners],
            "affected_view_ids" => [session.view.value],
            "invalidations" => invalidations, "issues" => Any[],
            "drawing_scene" => _drafting_scene(revision.project, view_id, session.limits; conventions = session.symbol_conventions),
            "drawing_layers" => _drafting_layer_descriptions(revision.project, view_id, session.limits),
            "drawing_blocks" => _drafting_block_descriptions(revision.project, view_id, session.limits),
            "drawing_groups" => _drafting_group_descriptions(revision.project, view_id, session.limits),
            "drawing_selection_sets" => _drafting_selection_set_descriptions(revision.project, view_id, session.limits),
            "drawing_links" => _drafting_link_descriptions(revision.project, view_id, session.limits),
            "can_undo" => request["operation"] == "edit.undo" ? length(session.history.undo) > 1 :
                request["operation"] == "edit.redo" ? true : history_entry.retained_bytes <= session.history.maximum_bytes,
            "can_redo" => request["operation"] == "edit.undo" ? true :
                request["operation"] == "edit.redo" ? length(session.history.redo) > 1 : false,
        )
        merge!(result, _drafting_study_description(revision.project; writable = session.inline_updates))
        result["equipment"] = _drafting_equipment_rows(revision.project, view_id)
        if operation in ("equipment.place", "busbar.start_bay", "busbar.add_cable", "busbar.add_load")
            result["selected_equipment_id"] = only(c.patch.asset.identity.id.value for c in plan.commands
                if c.patch isa AIMORAProject.AddAssetPatch)
        elseif operation in ("modify.move","modify.scale","modify.rotate","modify.rotate_quarter","edit.undo","edit.redo")
            changed = [c.patch.record for c in plan.commands if c.patch isa AIMORAProject.ReplaceDrawingRecordPatch &&
                c.patch.record isa AIMORAProject.DrawingProjection && c.patch.record.view == view_id]
            if length(changed) == 1
                id = only(changed).identity.id.value
                row = findfirst(item -> item["projection_id"] == id,result["equipment"])
                isnothing(row) || (result["selected_equipment_id"] = result["equipment"][row]["owner_id"])
            end
        end
        sheet_history = operation == "edit.undo" ? last(session.history.undo).kind == :sheet :
            operation == "edit.redo" && last(session.history.redo).kind == :sheet
        if history_kind == :sheet || sheet_history || view_id != session.view
            result["drawing_view_id"] = view_id.value
            result["drawing_views"] = _drafting_views(revision.project, view_id, session.limits)
            result["can_edit_sheets"] = session.inline_updates
        end
        visible = AIMORAProject.drawing_record(revision.project.drawings, session.layer).visible
        if view_id != session.view || visible !=
                AIMORAProject.drawing_record(session.revision.project.drawings, session.layer).visible
            result["equipment_library"] = _drafting_equipment_library(session;
                view_id, current = revision.project)
            view = AIMORAProject.drawing_record(revision.project.drawings, view_id)
            result["edit_operations"] = visible && session.inline_updates && !isnothing(view.semantic_view) ?
                ["conductor.connect", _BOARD_EDIT_OPERATIONS...] : String[]
        end
        isnothing(clipboard_json) || (result["clipboard_json"] = clipboard_json)
        _bounded_drafting_response(session, result)
        if request["operation"] == "edit.undo"
            push!(session.history.redo, pop!(session.history.undo))
        elseif request["operation"] == "edit.redo"
            push!(session.history.undo, pop!(session.history.redo))
        else
            _remember_drafting_edit!(session.history, history_entry)
        end
        session.revision = revision
        session.feeder_display = nothing
        session.view = view_id
        session.revision_number += 1
        return result
    catch error
        error isa AIMORAProject.SemanticValidationError || rethrow()
        return Dict{String,Any}(
            "status" => "rejected", "revision" => drafting_revision(session),
            "issues" => [Dict("code" => String(error.code), "message" => error.message)],
        )
    end
end
