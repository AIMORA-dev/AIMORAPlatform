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

function _drafting_equipment_placement(session::DraftingSession, action, request, points)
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
        push!(fields, project.CanonicalField("display_name", label))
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
