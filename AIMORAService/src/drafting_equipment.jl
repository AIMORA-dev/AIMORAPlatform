# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _DraftingProject = AIMORAProject
const _AUTHORING_SPECIFICATIONS = Dict(spec.id => spec for spec in AIMORACatalogs.EQUIPMENT_AUTHORING)
const _AC_SPECIFICATIONS = Dict(spec.id => spec for spec in AIMORACatalogs.THREE_PHASE_AUTHORING)
const _PLACEMENT_TYPES = Set(_DraftingProject._series_rlc_type(spec.model)
    for spec in (AIMORACatalogs.EQUIPMENT_AUTHORING..., AIMORACatalogs.THREE_PHASE_AUTHORING...))
const _COMPACT_PLACEMENT_GUIDANCE =
    "Create a new compact circuit drawing to place this equipment with its typed terminals."
const _AUTHORING_NAMESPACE_UUID = UUID("1867e578-e373-4a38-a813-9703fe6c30ba")
const _AUTHORING_PROVENANCE = _DraftingProject.ProvenanceSource(
    _DraftingProject.ProjectId("source.aimora.equipment"), "AIMORA standard circuit equipment",
    _DraftingProject.LicenceIdentity("PolyForm-Noncommercial-1.0.0", "PolyForm Noncommercial 1.0.0");
    source_version = "1.0.0")

_authoring_type(name) = _DraftingProject._series_rlc_type(name)
_authoring_schema(name) = _DraftingProject.SemanticSchemaIdentity(
    uuid5(_AUTHORING_NAMESPACE_UUID, name), _DraftingProject.NamespaceId("aimora"),
    _DraftingProject.ProjectId(name), v"1.0.0")
_authoring_digest(spec) = _DraftingProject.ContentDigest(bytes2hex(SHA.sha256(
    AIMORACatalogs.authoring_signature(spec))))

function _authoring_value(text, unit;
    orientation = unit == "V" ? _DraftingProject.OrientationInstantaneous : _DraftingProject.OrientationScalar)
    return _DraftingProject.PhysicalValue(_DraftingProject.ScalarQuantity(
        _DraftingProject.parse_exact_decimal(text), _DraftingProject.UnitId(unit), orientation),
        _AUTHORING_PROVENANCE)
end

function _new_circuit_drawing(metadata, registry)
    project = _DraftingProject
    source = _AUTHORING_PROVENANCE
    registry = project.register_namespace(registry, project.NamespaceRegistration(
        project.NamespaceId("aimora"), _AUTHORING_NAMESPACE_UUID, source.licence, source))
    units = project.si_unit_registry()
    units = project.register_unit(units, project.UnitDefinition(project.UnitId("H"),
        project.DimensionVector((2, 1, -2, -2, 0, 0, 0)), project.ExactRational(1)))
    units = project.register_unit(units, project.UnitDefinition(project.UnitId("F"),
        project.DimensionVector((-2, -1, 4, 2, 0, 0, 0)), project.ExactRational(1)))
    base_fields = [project.SchemaField(field, project.SchemaString; required = true) for field in ("id", "name")]
    registry = project.register_schema(registry,
        project.SemanticSchema(_authoring_schema("view.schematic"), base_fields, source))
    for spec in AIMORACatalogs.EQUIPMENT_AUTHORING
        terminals = [project.SchemaField("terminal_" * role, project.SchemaString; required = true)
            for role in spec.terminals]
        registry = project.register_schema(registry, project.SemanticSchema(
            _authoring_schema(spec.model), vcat(base_fields, terminals,
                [project.SchemaField("display_name", project.SchemaString)]), source))
    end
    study_schema = _authoring_schema(project._SERIES_RLC_STUDY)
    time = project.QuantityConstraint(project.lookup_unit(units, project.UnitId("s")).dimension,
        [project.OrientationScalar])
    registry = project.register_schema(registry, project.SemanticSchema(study_schema,
        [project.SchemaField(name, project.SchemaQuantity; required = true, constraints = [time])
            for name in ("timestep", "duration")], source))
    view = project.ProjectId("view.schematic")
    records = [
        project.CanonicalRecord(project.ObjectIdentity(view), _authoring_schema("view.schematic"),
            [project.CanonicalField("id", view.value), project.CanonicalField("name", "Schematic")], source),
        project.CanonicalRecord(project.ObjectIdentity(project.ProjectId("study.transient")), study_schema,
            [project.CanonicalField("timestep", _authoring_value("0.00001", "s")),
             project.CanonicalField("duration", _authoring_value("0.01", "s"))], source),
    ]
    return project.new_drawing_project(metadata, registry, units; semantic_view = view, records)
end

function _three_phase_drawing(current, view)
    project = _DraftingProject
    isnothing(view.semantic_view) && return false
    any(ns -> ns.namespace == project.NamespaceId("aimora") && ns.owner_uuid == _AUTHORING_NAMESPACE_UUID,
        current.registry.namespaces) || return false
    any(record -> record.identity.id == view.semantic_view &&
        record.schema == _authoring_schema("view.schematic"), current.records) || return false
    domain = project.electrical_ac_domain()
    carrier = project.CarrierIdentity(domain, project.ProjectId("carrier.three_phase"))
    ports = current.graphs.ports
    return !isempty(ports) && all(port -> port.domain == domain &&
        length(port.carriers) == 1 && only(port.carriers) == carrier, ports)
end

function _placement_reason(session, current, view, layer, id, ac)
    project = _DraftingProject
    view.space == project.DrawingPaperSpace && return "Switch to an editable model before placing equipment."
    !layer.visible && return "Show layer $(layer.name) before placing equipment."
    any(lock -> lock.owner == layer.identity.id && project.DrawingContentLock in lock.aspects,
        current.drawings.locks) && return "Unlock the content of layer $(layer.name) before placing equipment."
    spec = get(ac ? _AC_SPECIFICATIONS : _AUTHORING_SPECIFICATIONS, id, nothing)
    if isnothing(spec)
        endswith(id, "/network.overhead_line@1.0.0") &&
            return "An overhead line needs a line model. Use Electrical connection only for a plain conductor."
        ac && haskey(_AUTHORING_SPECIFICATIONS, id) &&
            return "This circuit item uses DC terminals. Choose three-phase AC equipment for this model."
        haskey(_AC_SPECIFICATIONS, id) &&
            return "Open a three-phase AC schematic to place this canonical equipment with typed terminals."
        return "No canonical equipment placement with typed terminals. Choose an available item."
    end
    session.inline_updates && !isnothing(view.semantic_view) || return _COMPACT_PLACEMENT_GUIDANCE
    ac || any(item -> item.identity == _authoring_schema(spec.model), current.registry.schemas) ||
        return _COMPACT_PLACEMENT_GUIDANCE
    return ""
end

function _equipment_display_name(current, asset)
    field = _DraftingProject._field_by_name(_DraftingProject.project_record(current, asset.identity.id), "display_name")
    return isnothing(field) || !(field.value isa String) ? nothing : field.value
end

function _drafting_equipment_placement(session::DraftingSession, action, request, points; destination=nothing)
    attrs = request["attributes"]
    entry = _required_string(attrs, "catalog_id"; maximum_bytes = 1024)
    request["semantic_ids"] == [entry] && get(attrs, "assembly", false) isa Bool && length(points) == 1 ||
        throw(ServiceError("INVALID_REQUEST", "Choose one catalogue entry and its location."))
    project = _DraftingProject
    current = session.revision.project
    view = project.drawing_record(current.drawings, session.view)
    layer = project.drawing_record(current.drawings, session.layer)
    ac = _three_phase_drawing(current, view)
    reason = _placement_reason(session, current, view, layer, entry, ac)
    isempty(reason) || throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE", reason))
    get(attrs, "assembly", false) && throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
        "Choose individual equipment with typed terminals."))
    spec = (ac ? _AC_SPECIFICATIONS : _AUTHORING_SPECIFICATIONS)[entry]
    model = nothing
    options = _available_contact_models(_placement_models(entry,ac),_is_balanced_feeder(current))
    if !isempty(options)
        model = get(_EQUIPMENT_MODELS, get(attrs, "model_id", first(options)["id"]), nothing)
        !isnothing(model) && model in options &&
            get(attrs, "model_version", model["version"]) == model["version"] ||
            _transformer_error("Select a model and version from this equipment family.")
    elseif any(key -> haskey(attrs, key), ("model_id", "model_version", "model_inputs"))
        throw(ServiceError("INVALID_REQUEST", "This family does not expose a Model selector."))
    end
    if !isnothing(model) && model["family"] == "busbar"
        spec = AIMORACatalogs.busbar_specification(spec,model)
    end
    symbol_id = isnothing(model) ? spec.symbol : model["symbol"]
    roles = isnothing(model) ? spec.terminals : model["terminals"]
    schema = _authoring_schema(spec.model)
    angle = get(attrs, "rotation", 0)
    angle isa Integer && !(angle isa Bool) && angle in (0, 90, 180, 270) ||
        throw(ServiceError("INVALID_REQUEST", "Choose a quarter turn for placement."))
    source = _AUTHORING_PROVENANCE
    identity(suffix) = project.ObjectIdentity(project.ProjectId(action.value * "." * suffix))
    owner = identity("asset")
    used = Set(uppercase(project._circuit_device_name(current, asset)) for asset in current.asset_library.assets)
    index = 1
    while spec.prefix * string(index) in used
        index += 1
    end
    designator = spec.prefix * string(index)
    terminal_id(role) = project.ProjectId(owner.id.value * "." * role)
    fields = [project.CanonicalField("id", owner.id.value), project.CanonicalField("name", designator)]
    append!(fields, [project.CanonicalField("terminal_" * role, terminal_id(role).value)
        for role in roles if role in spec.terminals])
    declaration = nothing
    existing = findfirst(item -> item.identity == schema, current.registry.schemas)
    if isnothing(existing) || any(field -> field.name == "display_name", current.registry.schemas[existing].fields)
        # A user-editable name survives winding-model changes.
        label = !isnothing(model) && model["family"] == "transformer" ? "Power transformer" : spec.label
        if !isnothing(destination)
            label = project._checked_equipment_name(destination)
            label == spec.label &&
                throw(ServiceError("INVALID_REQUEST","Give the load a distinct destination name."))
        end
        push!(fields, project.CanonicalField("display_name", label))
    elseif !isnothing(destination)
        throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE","This load schema does not support a destination name."))
    end
    if isnothing(existing)
        declaration = project.SemanticSchema(schema,
            [project.SchemaField(field.name, project.SchemaString; required = true) for field in fields], source)
    end
    record = project.CanonicalRecord(owner, schema, fields, source)
    binding = project.CatalogBinding(project.ProjectReference(project.ReferenceCatalog, project.GlobalId(entry)),
        v"1.0.0", _authoring_digest(spec), source)
    properties = project.AssetProperty[project.AssetProperty(project.FieldPath("electrical." * name),
        _authoring_value(value, unit), source) for (name, value, unit) in spec.parameters]
    if !isnothing(model)
        inputs = get(attrs, "model_inputs", Dict{String,Any}())
        inputs isa AbstractDict && all(kv -> first(kv) isa String &&
            (haskey(_WINDING_TABLES,first(kv)) ? last(kv) isa AbstractVector : last(kv) isa AbstractString), inputs) ||
            _transformer_error("Use text for scalar inputs and a row table for winding loads.")
        desired = Dict(string(prop.path) => prop for prop in _model_properties(model, source))
        if model["family"] == "transformer"
            _transformer_inputs!(desired, inputs, model, model)
        else
            for property in properties
                desired[string(property.path)] = property
            end
            empty!(properties)
            _fixed_port_inputs!(desired,inputs,model,model;placement=true)
        end
        append!(properties, [desired[key] for key in sort!(collect(keys(desired)))])
    end
    asset = project.CanonicalAsset(owner, _authoring_type(spec.model), properties,
        project.StudyRealization[], source; catalog = binding)
    domain = ac ? project.electrical_ac_domain() : project.electrical_dc_domain()
    carrier = project.CarrierIdentity(domain, project.ProjectId(ac ? "carrier.three_phase" : "carrier.circuit"))
    ports = [project.SemanticPort(project.ObjectIdentity(terminal_id(role)),
        owner.id, domain, project.PortBidirectional, [carrier], source) for role in roles]
    semantic = project.ViewProjection(identity("projection"), view.semantic_view, owner.id, source)
    position = only(points)
    snap = get(attrs, "snap_terminal", false)
    snap isa Bool || throw(ServiceError("INVALID_REQUEST", "Terminal snap must be boolean."))
    if snap
        anchor = AIMORASymbols.symbol_terminal_anchor(_DRAFTING_SYMBOL_LIBRARY.symbols[symbol_id],
            first(spec.terminals); rotation_degrees = angle, scale = 1//1)
        function aligned(value, offset)
            number = project.exact_rational(value)
            return number.numerator // number.denominator - offset.value
        end
        position = project.DrawingCoordinate(aligned(position.x, anchor.position.x), aligned(position.y, anchor.position.y))
    end
    drawing = project.DrawingProjection(identity("drawing"), session.view, semantic.identity.id,
        session.layer, position, project.parse_exact_decimal(string(angle)), project.parse_exact_decimal("1"), source;
        terminal_bindings = [project.DrawingTerminalBinding(port.identity.id, symbol_id, role)
            for (port, role) in zip(ports, roles)])
    return project.plan_equipment_placement(current, action, asset, ports, semantic, drawing; record, declaration)
end

function _drafting_equipment_library(session::DraftingSession; view_id = session.view,
    current = session.revision.project)
    view = AIMORAProject.drawing_record(current.drawings, view_id)
    layer = AIMORAProject.drawing_record(current.drawings, session.layer)
    ac = _three_phase_drawing(current, view)
    balanced = _is_balanced_feeder(current)
    previews = Dict{String,Any}()
    for entry in AIMORACatalogs.native_equipment_library_document(; authoring = true)["entries"]
        id = entry["id"]
        reason = _placement_reason(session, current, view, layer, id, ac)
        row = Dict{String,Any}("available" => isempty(reason), "reason" => reason)
        spec = get(ac ? _AC_SPECIFICATIONS : _AUTHORING_SPECIFICATIONS, id, nothing)
        if !isnothing(spec) && isempty(reason)
            row["terminals"] = collect(spec.terminals)
            row["snap_role"] = first(spec.terminals)
        end
        _equipment_preview!(row, entry["symbol_id"])
        models = _available_contact_models(_placement_models(id,ac),balanced)
        isempty(models) || (row["models"] = _model_previews(models))
        previews[id] = row
    end
    return previews
end

function _equipment_preview!(row, symbol_id; contact_state = nothing)
    symbol = get(_DRAFTING_SYMBOL_LIBRARY.symbols, symbol_id, nothing)
    if !isnothing(symbol)
        state = something(contact_state, symbol.default_state)
        signature = join((symbol.id, symbol.canonical_hash, state, "detail"), "\0")
        key = parse(UInt64, bytes2hex(SHA.sha256(codeunits(signature)))[1:16]; base=16)
        geometry, _ = _drawing_symbol_geometry(symbol, state, "detail", key)
        if haskey(row,"terminals")
            row["geometry_id"] = geometry["geometry_id"]
            row["symbol_id"] = symbol.id
            row["content_sha256"] = symbol.canonical_hash
            row["terminal_points"] = [begin
                pin = only(port for port in symbol.ports if port.id == role)
                [Float64(pin.position.x.value), Float64(pin.position.y.value)]
            end for role in row["terminals"]]
        end
        bounds = symbol.bounds
        row["geometry"] = geometry["primitives"]
        row["bounds"] = Float64[point.x.value for point in (bounds.minimum, bounds.maximum)]
        append!(row["bounds"], Float64[point.y.value for point in (bounds.minimum, bounds.maximum)])
    end
    return row
end

function _supports_open_bay(project, view_id)
    return !_is_balanced_feeder(project) && !_is_conductor_feeder(project) &&
        _three_phase_drawing(project, AIMORAProject.drawing_record(project.drawings, view_id))
end

# Reserve the vertical way through the outgoing pin, including the OPEN caption.
# Check all layers, even hidden conductors. Only the chosen contact may touch.
function _check_bay_space(session, line, tap, outgoing, working, drawing; start=tap.position, load=false)
    p = AIMORAProject
    project = session.revision.project
    x, y = p._section_point(start)
    scene = _drafting_scene(working,session.view,session.limits; for_clearance=true)
    captions = filter(item -> item["kind"] == "text",scene["items"])
    label = drawing.identity.id.value * ".value_label"
    caption = only(item for item in captions if item["owner_id"] == label)
    # Reserve a conservative text envelope, not an exact font measurement.
    # Compact equipment tags use the default face. Allow wider custom text.
    function envelope(item)
        rows = split(item["text"], '\n')
        size = get(item,"font_point_size",10)
        width = maximum(rows) do row
            if isnothing(line) && occursin(r"^[0-9]+(\.[0-9]+)? (m|A)$",row)
                # Proportional equipment digits and one unit glyph.
                return ceil(Int,size*(0.8*(length(row)-2)+1.55))
            end
            factor = occursin(r"^(OPEN|[QW][0-9]+)$",row) ? 1.1 : 1.5
            ceil(Int,length(row)*size*factor)
        end
        return max(width,get(item,"paragraph_width",0)), ceil(Int,size*(1.6*(length(rows)-1)+0.4))
    end
    width, height = envelope(caption)
    if load
        # The top-fed load caption is below the body. Keep its long lead
        # distinct from the wider footprint of the load and destination.
        cy = last(p._section_point(drawing.position))
        rectangles = [(x-3,y,x+3,cy-10),(x-11,cy-10,x+11,cy+10),
            (x-20,cy+5,x-16+width,cy+19+height)]
    else
        bottom = max(last(p._section_point(outgoing)) + 5, last(p._section_point(drawing.position)) + 4 + height)
        rectangles = [(x-9,y,x+14+width+2,bottom)]
    end
    conflict() = throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "The device, lead or label would overlap this drawing. Choose a clear tap or place and wire manually."))
    overlaps(l,t,r,b) = any(l <= right && left <= r && t <= bottom && top <= b
        for (left,top,right,bottom) in rectangles)
    outlines = [[p.DrawingCoordinate(u,v) for (u,v) in
        ((l,t),(r,t),(r,b),(l,b),(l,t))] for (l,t,r,b) in rectangles]
    function check(path)
        for point in path
            u, v = p._section_point(point)
            overlaps(u,v,u,v) && conflict()
        end
        for i in 2:length(path), corners in outlines, j in 2:length(corners)
            p._drafting_segments_contact(path[i-1],path[i],corners[j-1],corners[j]) && conflict()
        end
    end
    for route in project.drawings.routes
        route.view == session.view && check(route.points)
    end
    for entity in project.drawings.entities
        entity.container == session.view && (isnothing(line) || entity.identity.id != line.identity.id) || continue
        if entity.kind.value == "entity.circle"
            center, edge = p._section_point.(entity.points)
            u,v = center
            radius2 = (edge[1]-u)^2 + (edge[2]-v)^2
            any((clamp(u,l,r)-u)^2 + (clamp(v,t,b)-v)^2 <= radius2 for (l,t,r,b) in rectangles) && conflict()
            continue
        end
        entity.kind.value in ("entity.line","entity.polyline") || conflict()
        check(entity.points)
    end
    for other in project.drawings.projections
        other.view == session.view && other.identity.id != tap.identity.id || continue
        u, v = p._section_point(other.position)
        if isempty(other.terminal_bindings)
            overlaps(u-5,v-5,u+5,v+5) && conflict()
        else
            symbol = _DRAFTING_SYMBOL_LIBRARY.symbols[first(other.terminal_bindings).symbol]
            box = AIMORASymbols.symbol_projection_bounds(symbol;
                rotation_degrees = p._section_axis(other.rotation_degrees), scale = p._section_axis(other.scale))
            overlaps(u+box.minimum.x.value,v+box.minimum.y.value,
                u+box.maximum.x.value,v+box.maximum.y.value) && conflict()
            offsets = _drafting_projection_terminal_offsets(project, other)
            for offset in values(offsets)
                check([_drafting_terminal_anchor(other,offset)])
            end
        end
    end
    # Caption layout is presentation only. Connectivity uses the exact anchors above.
    for item in captions
        item === caption && continue
        u,v = first(item["points"])
        w,h = envelope(item)
        # Only the narrow lead leaves the breaker. Its OPEN label may extend
        # alongside this lead, but must be clear of the new cable caption.
        if !load && isnothing(line) && u-2 > x+9 && v+h < last(p._section_point(drawing.position))-10
            continue
        end
        overlaps(u-2,v-1.5*get(item,"font_point_size",10),u+w+2,v+h) && conflict()
    end
end

function _open_bay_plan(session, action, board_id, tap_id)
    p = AIMORAProject
    current = session.revision.project
    _supports_open_bay(current, session.view) || throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
        "Start an open bay only on a three-phase drawing outside a feeder study."))
    line, tap = p._editable_section_tap(current,session.view,board_id,tap_id)
    count(t -> t.semantic_projection == tap.semantic_projection, current.drawings.projections) == 1 &&
        !any(lock -> lock.owner == tap.layer, current.drawings.locks) ||
        throw(ServiceError("SEMANTIC_EDIT_REJECTED","Choose a unique tap on an unlocked layer."))
    p._section_with_taps(current,line,[tap.position],_drafting_projection_terminal_offsets;
        extend_board=false,replace_unused=false,moving=tap_id)
    model = _EQUIPMENT_MODELS["breaker.open"]
    entry = model["catalog"]
    attrs = Dict{String,Any}("catalog_id"=>entry, "model_id"=>model["id"],
        "model_version"=>model["version"], "rotation"=>90)
    request = Dict("semantic_ids"=>[entry], "attributes"=>attrs)
    # Match the spacing of the existing LP-2 outgoing ways.
    x, y = p._section_point(tap.position)
    placement = _drafting_equipment_placement(session,action,request,[p.DrawingCoordinate(x,y+43)])
    working = current
    for command in placement.commands
        working, _ = p._apply_command(working,command)
    end
    drawing = only(c.patch.record for c in placement.commands if c.patch isa p.AddDrawingRecordPatch &&
        c.patch.record isa p.DrawingProjection)
    offsets = _drafting_projection_terminal_offsets(working,drawing)
    terminal(role) = only(b.terminal for b in drawing.terminal_bindings if b.visual_port == role)
    incoming = terminal("incoming")
    pin = _drafting_terminal_anchor(drawing,offsets[incoming])
    outgoing = _drafting_terminal_anchor(drawing,offsets[terminal("outgoing")])
    ix, iy = p._section_point(pin)
    ox, oy = p._section_point(outgoing)
    ix == x == ox && y < iy < oy || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "The registered breaker terminals do not align below this tap."))
    _check_bay_space(session,line,tap,outgoing,working,drawing)
    node = only(v.semantic_owner for v in current.graphs.view_projections if v.identity.id == tap.semantic_projection)
    lead = _drafting_direct_conductor_plan(session,action,[node,incoming],[tap.position,pin]; project=working)
    return p._semantic_sld_plan(current,vcat(collect(placement.commands),collect(lead.commands));
        physical_topology_changed=true)
end

function _bay_cable_source(project,view,id; downstream=nothing)
    p = AIMORAProject
    devices = [d for d in project.drawings.projections if d.view == view && d.identity.id == id]
    length(devices) == 1 || return nothing
    breaker = only(devices)
    locks = Set(lock.owner for lock in project.drawings.locks)
    views = [v for v in project.graphs.view_projections if v.identity.id == breaker.semantic_projection]
    length(views) == 1 || return nothing
    owner = only(views).semantic_owner
    assets = [a for a in project.asset_library.assets if a.identity.id == owner]
    length(assets) == 1 || return nothing
    asset = only(assets)
    options = _fixed_port_models(asset)
    isempty(options) && return nothing
    model,bound = _fixed_port_model(project,asset,options)
    bound && model["id"] == "breaker.open" && isempty(asset.realizations) || return nothing
    incoming,outgoing = _bus_contacts(asset,model)
    links = [c for c in project.graphs.physical_connections if c.port in (incoming,outgoing)]
    if !isnothing(downstream)
        downstream.port == outgoing && downstream in links || return nothing
        filter!(c -> c != downstream,links)
    end
    length(links) == 1 && only(links).port == incoming || return nothing
    link = only(links)
    !isnothing(downstream) && downstream.node == link.node && return nothing
    routes = [r for r in project.drawings.routes if r.view == view && r.semantic_connection == link.identity.id]
    length(routes) == 1 || return nothing
    route = only(routes)
    positions = _drafting_projection_terminal_offsets(project,breaker)
    top = _drafting_terminal_anchor(breaker,positions[incoming])
    pin = _drafting_terminal_anchor(breaker,positions[outgoing])
    x,y = p._section_point(pin)
    px,py = p._section_point(top)
    px == x && py < y && p._section_point(first(route.points)) == (px,py) || return nothing
    contacts = [t for t in project.drawings.projections if t.view == view &&
        !isnothing(t.bus_section) && p._section_point(t.position) == p._section_point(last(route.points))]
    length(contacts) == 1 || return nothing
    tap = only(contacts)
    any(v -> v.identity.id == tap.semantic_projection && v.semantic_owner == link.node,
        project.graphs.view_projections) || return nothing
    tap.bus_section in locks && return nothing
    _,board = p._editable_section(project,view,tap.bus_section)
    all(layer -> p.drawing_record(project.drawings,layer).visible,
        (tap.layer,route.layer,breaker.layer)) || return nothing
    count(d -> d.view == view && any(b -> b.terminal == outgoing,d.terminal_bindings),
        project.drawings.projections) == 1 || return nothing
    any(in(locks),(id,breaker.layer,owner,tap.identity.id,tap.layer,tap.bus_section,board.layer,
        route.identity.id,route.layer,view)) && return nothing
    return (;breaker,outgoing,pin)
end

function _bay_cable_plan(session,action,id,metres)
    p = AIMORAProject
    project = session.revision.project
    reject() = throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "Choose one unlocked, open board breaker with an unused outgoing terminal and a clear way below."))
    _supports_open_bay(project,session.view) && !isempty(strip(metres)) || reject()
    any(lock -> lock.owner == session.layer,project.drawings.locks) && reject()
    source = _bay_cable_source(project,session.view,id)
    isnothing(source) && reject()
    (;breaker,outgoing,pin) = source
    cable = _EQUIPMENT_MODELS["cable.length"]
    entry = cable["catalog"]
    attrs = Dict{String,Any}("catalog_id"=>entry,"model_id"=>cable["id"],"model_version"=>cable["version"],
        "rotation"=>90,"model_inputs"=>Dict("nameplate.length"=>metres))
    return _extend_bay(session,action,breaker,outgoing,pin,attrs)
end

function _extend_bay(session,action,source,outgoing,pin,attrs;destination=nothing)
    p = AIMORAProject
    project = session.revision.project
    entry = attrs["catalog_id"]
    load = !isnothing(destination)
    x,y = p._section_point(pin)
    depth = load ? 46 : 43
    placement = _drafting_equipment_placement(session,action,Dict("semantic_ids"=>[entry],"attributes"=>attrs),
        [p.DrawingCoordinate(x,y+depth)];destination)
    working = project
    for cmd in placement.commands
        working,_ = p._apply_command(working,cmd)
    end
    drawing = only(c.patch.record for c in placement.commands if c.patch isa p.AddDrawingRecordPatch &&
        c.patch.record isa p.DrawingProjection)
    offsets = _drafting_projection_terminal_offsets(working,drawing)
    terminal(role) = only(b.terminal for b in drawing.terminal_bindings if b.visual_port == role)
    near = terminal(load ? "supply" : "from")
    start = _drafting_terminal_anchor(drawing,offsets[near])
    finish = load ? drawing.position : _drafting_terminal_anchor(drawing,offsets[terminal("to")])
    sx,sy = p._section_point(start)
    fx,fy = p._section_point(finish)
    sx == fx == x && y < sy < fy || throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "The registered terminals do not line up below this equipment."))
    _check_bay_space(session,nothing,source,finish,working,drawing;start=pin,load)
    lead = _drafting_direct_conductor_plan(session,action,[outgoing,near],[pin,start];project=working)
    return p._semantic_sld_plan(project,vcat(collect(placement.commands),collect(lead.commands));
        physical_topology_changed=true)
end

# The new junction starts the lead commands and is removed last on undo.
# Validate each retained part against its own input, then commit both together.
function _bay_extension_replay(project,action,commands,undo)
    p = AIMORAProject
    replay = collect(commands)
    boundary = only(i for (i,c) in enumerate(replay) if undo ?
        c.patch isa p.RemoveGraphElementPatch && c.patch.kind == p.GraphNodeElement :
        c.patch isa p.AddGraphElementPatch && c.patch.element isa p.GraphNode)
    split_at = undo ? boundary : boundary-1
    first_plan,second_plan = undo ? (p._plan_direct_conductor_replay,p._plan_equipment_placement_replay) :
        (p._plan_equipment_placement_replay,p._plan_direct_conductor_replay)
    first_part = first_plan(project,action,replay[1:split_at])
    working = project
    for cmd in first_part.commands
        working,_ = p._apply_command(working,cmd)
    end
    second_part = second_plan(working,action,replay[split_at+1:end])
    return p._semantic_sld_plan(project,vcat(collect(first_part.commands),collect(second_part.commands));
        physical_topology_changed=true)
end

# Trace the two explicit links of the cable joint. Geometry confirms the
# association in this view and never creates a connection at a crossing.
function _bay_load_source(project,view,id)
    p = AIMORAProject
    projections = project.drawings.projections
    selected = [d for d in projections if d.view == view && d.identity.id == id]
    length(selected) == 1 || return nothing
    cable = only(selected)
    owners = [v.semantic_owner for v in project.graphs.view_projections if v.identity.id == cable.semantic_projection]
    length(owners) == 1 || return nothing
    owner = only(owners)
    assets = [a for a in project.asset_library.assets if a.identity.id == owner]
    length(assets) == 1 || return nothing
    asset = only(assets)
    options = _fixed_port_models(asset)
    isempty(options) && return nothing
    model,bound = _fixed_port_model(project,asset,options)
    bound && model["id"] == "cable.length" && isempty(asset.realizations) || return nothing
    from,to = _bus_contacts(asset,model)
    links = project.graphs.physical_connections
    used = [c for c in links if c.port in (from,to)]
    length(used) == 1 && only(used).port == from || return nothing
    near = only(used)
    peers = [c for c in links if c.node == near.node && c != near]
    length(peers) == 1 || return nothing
    peer = only(peers)
    visible = Set(l.identity.id for l in project.drawings.layers if l.visible)
    locks = Set(lock.owner for lock in project.drawings.locks)
    usable(d) = d.layer in visible && !(d.layer in locks || d.identity.id in locks)
    usable(cable) && !any(in(locks),(owner,near.node)) || return nothing
    function source_for(port)
        matches = [d for d in projections if d.view == view && any(b -> b.terminal == port,d.terminal_bindings)]
        return length(matches) == 1 ? only(matches) : nothing
    end
    for port in (from,to)
        projection = source_for(port)
        !isnothing(projection) && projection.identity.id == id || return nothing
    end
    upstream = source_for(peer.port)
    isnothing(upstream) && return nothing
    board = _bay_cable_source(project,view,upstream.identity.id;downstream=peer)
    isnothing(board) && return nothing
    refs = Set(v.identity.id for v in project.graphs.view_projections if v.semantic_owner == near.node)
    joins = [d for d in projections if d.view == view && d.semantic_projection in refs]
    length(joins) == 1 && usable(only(joins)) && isnothing(only(joins).bus_section) || return nothing
    joint = p._section_point(only(joins).position)
    offsets = _drafting_projection_terminal_offsets(project,cable)
    supply = _drafting_terminal_anchor(cable,offsets[from])
    pin = _drafting_terminal_anchor(cable,offsets[to])
    x,y = p._section_point(supply)
    tx,ty = p._section_point(pin)
    x == tx && y < ty || return nothing
    for (connection,anchor) in ((near,supply),(peer,board.pin))
        routes = [r for r in project.drawings.routes if r.view == view && r.semantic_connection == connection.identity.id]
        length(routes) == 1 && usable(only(routes)) || return nothing
        points = only(routes).points
        p._section_point(first(points)) == p._section_point(anchor) &&
            p._section_point(last(points)) == joint || return nothing
    end
    return (;outgoing=to,pin,cable)
end

function _bay_load_plan(session,action,id,destination)
    project = session.revision.project
    source = _supports_open_bay(project,session.view) &&
        !any(lock -> lock.owner == session.layer,project.drawings.locks) ?
        _bay_load_source(project,session.view,id) : nothing
    isnothing(source) && throw(ServiceError("SEMANTIC_EDIT_REJECTED",
        "Select an unlocked cable with a free destination and a single joint to an open board breaker."))
    load = _EQUIPMENT_MODELS["load.static"]
    attrs = Dict{String,Any}("catalog_id"=>load["catalog"],"model_id"=>load["id"],
        "model_version"=>load["version"],"rotation"=>180)
    return _extend_bay(session,action,source.cable,source.outgoing,source.pin,attrs;destination)
end
