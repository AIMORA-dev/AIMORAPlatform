# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _DraftingProject = AIMORAProject
const _AUTHORING_SPECIFICATIONS = Dict(spec.id => spec for spec in AIMORACatalogs.EQUIPMENT_AUTHORING)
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
_authoring_digest(spec) = _DraftingProject.ContentDigest(bytes2hex(SHA.sha256(join(
    (spec.id, spec.model, spec.symbol, spec.prefix, spec.terminals...,
     (join(parameter, ":") for parameter in spec.parameters)...), "\n"))))

function _authoring_value(text, unit)
    orientation = unit == "V" ? _DraftingProject.OrientationInstantaneous : _DraftingProject.OrientationScalar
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
            _authoring_schema(spec.model), vcat(base_fields, terminals), source))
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

function _drafting_equipment_placement(session::DraftingSession, action, request, points)
    attrs = request["attributes"]
    entry = _required_string(attrs, "catalog_id"; maximum_bytes = 1024)
    request["semantic_ids"] == [entry] && get(attrs, "assembly", false) isa Bool && length(points) == 1 ||
        throw(ServiceError("INVALID_REQUEST", "Choose one catalogue entry and its location."))
    spec = get(_AUTHORING_SPECIFICATIONS, entry, nothing)
    if isnothing(spec) || get(attrs, "assembly", false)
        throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE",
            "This drafting session cannot place catalogue equipment or assemblies. Placement requires canonical equipment and typed terminals."))
    end
    project = _DraftingProject
    current = session.revision.project
    view = project.drawing_record(current.drawings, session.view)
    schema = _authoring_schema(spec.model)
    session.inline_updates && !isnothing(view.semantic_view) &&
        any(item -> item.identity == schema, current.registry.schemas) ||
        throw(ServiceError("SEMANTIC_EDIT_UNAVAILABLE", _COMPACT_PLACEMENT_GUIDANCE))
    source = _AUTHORING_PROVENANCE
    identity(suffix) = project.ObjectIdentity(project.ProjectId(action.value * "." * suffix))
    owner = identity("asset")
    used = Set(project._circuit_device_name(current, asset) for asset in current.asset_library.assets)
    index = 1
    while spec.prefix * string(index) in used
        index += 1
    end
    designator = spec.prefix * string(index)
    terminal_id(role) = project.ProjectId(owner.id.value * "." * role)
    fields = [project.CanonicalField("id", owner.id.value), project.CanonicalField("name", designator)]
    append!(fields, [project.CanonicalField("terminal_" * role, terminal_id(role).value)
        for role in spec.terminals])
    record = project.CanonicalRecord(owner, schema, fields, source)
    binding = project.CatalogBinding(project.ProjectReference(project.ReferenceCatalog, project.GlobalId(entry)),
        v"1.0.0", _authoring_digest(spec), source)
    properties = project.AssetProperty[project.AssetProperty(project.FieldPath("electrical." * name),
        _authoring_value(value, unit), source) for (name, value, unit) in spec.parameters]
    asset = project.CanonicalAsset(owner, _authoring_type(spec.model), properties,
        project.StudyRealization[], source; catalog = binding)
    domain = project.electrical_dc_domain()
    carrier = project.CarrierIdentity(domain, project.ProjectId("carrier.circuit"))
    ports = [project.SemanticPort(project.ObjectIdentity(terminal_id(role)),
        owner.id, domain, project.PortBidirectional, [carrier], source) for role in spec.terminals]
    semantic = project.ViewProjection(identity("projection"), view.semantic_view, owner.id, source)
    drawing = project.DrawingProjection(identity("drawing"), session.view, semantic.identity.id,
        session.layer, only(points), project.parse_exact_decimal("0"), project.parse_exact_decimal("1"), source;
        terminal_bindings = [project.DrawingTerminalBinding(port.identity.id, spec.symbol, role)
            for (port, role) in zip(ports, spec.terminals)])
    return project.plan_equipment_placement(current, action, asset, ports, semantic, drawing; record)
end

function _drafting_equipment_library(session::DraftingSession; view_id = session.view,
    current = session.revision.project)
    view = AIMORAProject.drawing_record(current.drawings, view_id)
    layer = AIMORAProject.drawing_record(current.drawings, session.layer)
    previews = Dict{String,Any}()
    for entry in AIMORACatalogs.native_equipment_library_document(; authoring = true)["entries"]
        id = entry["id"]
        spec = get(_AUTHORING_SPECIFICATIONS, id, nothing)
        available = layer.visible && session.inline_updates && !isnothing(view.semantic_view) && !isnothing(spec) &&
            any(item -> item.identity == _authoring_schema(spec.model), current.registry.schemas)
        reason = available ? "" : isnothing(spec) ?
            "Canonical placement is unavailable for this equipment model." :
            view.space == AIMORAProject.DrawingPaperSpace ?
            "Switch to model space to place circuit equipment." :
            !layer.visible ? "Show layer $(layer.name) before placing equipment." :
            _COMPACT_PLACEMENT_GUIDANCE
        row = Dict{String,Any}("available" => available, "reason" => reason)
        symbol = get(_DRAFTING_SYMBOL_LIBRARY.symbols, entry["symbol_id"], nothing)
        if !isnothing(symbol)
            geometry, _ = _drawing_symbol_geometry(symbol, symbol.default_state, "detail", UInt64(1))
            bounds = symbol.bounds
            row["geometry"] = geometry["primitives"]
            row["bounds"] = Float64[point.x.value for point in (bounds.minimum, bounds.maximum)]
            append!(row["bounds"], Float64[point.y.value for point in (bounds.minimum, bounds.maximum)])
        end
        previews[id] = row
    end
    return previews
end
