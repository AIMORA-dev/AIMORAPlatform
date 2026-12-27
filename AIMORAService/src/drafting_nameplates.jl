# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Fixed-port variants change nameplate properties only. A change to topology needs
# a dedicated planner such as the transformer winding adapter.
_nameplate_error(message) = throw(ServiceError("SEMANTIC_EDIT_REJECTED", message))

function _placement_models(entry, ac)
    mode = ac ? "three-phase AC" : "compact"
    options = [m for m in values(_EQUIPMENT_MODELS)
        if m["catalog"] == entry && get(m,"mode","three-phase AC") == mode]
    return sort!(options; by = m -> (!get(m,"default",m["id"] == _TWO_WINDING), m["id"]))
end

# Training drawings may carry fixed OPEN captions. Only the balanced
# feeder authoring path can bind the closed ideal link.
function _available_contact_models(options, balanced)
    balanced && return options
    return filter(m -> get(m,"contact_state",nothing) != "closed", options)
end

const _BUSBAR_FORMS = let
    forms = Dict{AIMORAProject.SemanticTypeId,NamedTuple}()
    for model in values(_EQUIPMENT_MODELS)
        model["family"] == "busbar" || continue
        specs = model["mode"] == "compact" ? _AUTHORING_SPECIFICATIONS : _AC_SPECIFICATIONS
        spec = AIMORACatalogs.busbar_specification(specs[model["catalog"]],model)
        key = _authoring_type(spec.model)
        haskey(forms,key) && error("Conflicting busbar terminal layouts")
        forms[key] = (; spec,model)
    end
    forms
end
union!(_PLACEMENT_TYPES,keys(_BUSBAR_FORMS))

const _FIXED_PORT_FAMILIES = let
    families = Dict{AIMORAProject.SemanticTypeId,Vector{Dict{String,Any}}}()
    for model in values(_EQUIPMENT_MODELS)
        model["family"] == "busbar" && continue
        get(model,"default",false) || continue
        ac = model["mode"] == "three-phase AC"
        spec = (ac ? _AC_SPECIFICATIONS : _AUTHORING_SPECIFICATIONS)[model["catalog"]]
        options = _placement_models(spec.id,ac)
        # Legacy equipment.<symbol> records represent the three-phase drawing
        # when both domains use the same symbol. Compact assets have explicit types.
        # A grounding symbol alone never identifies the circuit reference.
        legacy = ac || (!haskey(_AC_SPECIFICATIONS,spec.id) && model["family"] != "circuit_reference")
        keys = legacy ?
            (_authoring_type(spec.model), _authoring_type("equipment." * spec.symbol)) :
            (_authoring_type(spec.model),)
        for key in keys
            haskey(families,key) && error("Ambiguous default model for $(spec.id)")
            families[key] = options
        end
    end
    for (key,form) in _BUSBAR_FORMS
        families[key] = [form.model]
    end
    families
end
function _fixed_port_models(asset)
    # The original combined R–L example uses fixed captions and a different
    # record schema. Preserve its unbound source and capacitor Inspector paths.
    if asset.asset_type in (_authoring_type("asset.shunt_capacitor"),_authoring_type("asset.step_voltage_source")) &&
        isnothing(asset.catalog) &&
        !any(p -> startswith(string(p.path),"model.") || startswith(string(p.path),"terminal."),asset.common)
        return ()
    end
    return get(_FIXED_PORT_FAMILIES,asset.asset_type,())
end

# Keep existing Inspector rating paths, including those in saved automation.
function _model_editor_path(field)
    path = get(field,"path","nameplate." * field["field"])
    return startswith(path,"electrical.") || path == "nameplate.output" ? "rating." * path : path
end

function _fixed_orientation(field)
    orientation = get(field,"orientation","scalar")
    orientation == "scalar" && return AIMORAProject.OrientationScalar
    orientation == "instantaneous" && return AIMORAProject.OrientationInstantaneous
    _nameplate_error("Resolve the unsupported quantity orientation in the equipment definition.")
end

function _validate_fixed_values(model, values)
    fields = Dict(f["path"] => f for f in model["fields"])
    for key in keys(values)
        startswith(key,"nameplate.") || startswith(key,"electrical.") || continue
        haskey(fields,key) || _nameplate_error("Clear incompatible $key before applying this model.")
    end
    for (path,field) in fields
        if !haskey(values,path)
            field["required"] && _nameplate_error("Enter $(field["label"]) in $(field["unit"]).")
            continue
        end
        value = values[path]
        value isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
            isnothing(value.uncertainty) && isnothing(value.quantity.base) &&
            value.quantity.orientation == _fixed_orientation(field) &&
            value.quantity.value isa AIMORAProject.ExactDecimal &&
            value.quantity.unit == AIMORAProject.UnitId(field["unit"]) &&
            value.quantity.value.coefficient > 0 ||
            _nameplate_error("Check $path. Expected a positive exact value in $(field["unit"]).")
    end
end

function _check_equipment_ports(project, asset, model)
    p = AIMORAProject
    owner = asset.identity.id
    ac = model["family"] == "transformer" || model["mode"] == "three-phase AC"
    domain = ac ? p.electrical_ac_domain() : p.electrical_dc_domain()
    carrier = p.CarrierIdentity(domain,p.ProjectId(ac ? "carrier.three_phase" : "carrier.circuit"))
    expected = Dict(p.ProjectId(owner.value * "." * role) => role for role in model["terminals"])
    _drafting_projection_symbol_id(asset,nothing) == model["symbol"] ||
        _nameplate_error("Resolve the equipment catalogue reference and revision first.")
    record = p.project_record(project,owner)
    declared = [field for field in record.fields if startswith(field.name,"terminal_")]
    if !isempty(declared) || asset.asset_type != _authoring_type("equipment." * model["symbol"])
        length(declared) == length(expected) && allunique(f.name for f in declared) &&
            all(any(f -> f.name == "terminal_" * role && f.value == id.value, declared)
                for (id,role) in expected) ||
            _nameplate_error("Resolve the record's terminal declarations before editing.")
    end
    ports = [port for port in project.graphs.ports if port.owner == owner]
    length(ports) == length(expected) && allunique(port.identity.id for port in ports) &&
        all(port -> haskey(expected,port.identity.id) && port.domain == domain &&
            length(port.carriers) == 1 && only(port.carriers) == carrier, ports) ||
        _nameplate_error("Resolve the equipment terminal identities and phase carriers first.")
    projections = Set(v.identity.id for v in project.graphs.view_projections if v.semantic_owner == owner)
    any(d -> d.semantic_projection in projections,project.drawings.projections) ||
        _nameplate_error("Restore the equipment projection before editing.")
    for drawing in project.drawings.projections
        drawing.semantic_projection in projections || continue
        bindings = drawing.terminal_bindings
        length(bindings) == length(expected) && allunique(b.terminal for b in bindings) &&
            all(b -> get(expected,b.terminal,nothing) == b.visual_port &&
                b.symbol == model["symbol"], bindings) ||
            _nameplate_error("Check terminal roles on projection $(drawing.identity.id.value).")
    end
end

function _fixed_port_model(project, asset, options)
    allunique(string(item.path) for item in asset.common) ||
        _nameplate_error("Resolve duplicate equipment properties.")
    values = Dict(string(item.path) => item.value for item in asset.common)
    metadata = filter(key -> startswith(key,"model.") || startswith(key,"terminal."), collect(keys(values)))
    bound = !isempty(metadata)
    model = first(options)
    !bound && get(model,"common_node",false) &&
        _nameplate_error("Restore the versioned busbar and tap associations before wiring.")
    if bound
        selected = findfirst(m -> m["id"] == get(values,"model.id",nothing),options)
        isnothing(selected) && _nameplate_error("Restore the saved model ID from a verified binding.")
        model = options[selected]
        expected = _model_properties(model,_AUTHORING_PROVENANCE)
        for item in expected
            path, expected_value = string(item.path), item.value
            actual = get(values,path,nothing)
            typeof(actual) == typeof(expected_value) && actual == expected_value ||
                _nameplate_error("Resolve missing or conflicting $path before editing.")
        end
        length(metadata) == length(expected) || _nameplate_error("Unexpected model or terminal metadata.")
    end
    _check_equipment_ports(project,asset,model)
    _validate_fixed_values(model,values)
    if get(model,"common_node",false)
        contacts = _bus_contacts(asset,model)
        connections = [c for c in project.graphs.physical_connections if c.port in contacts]
        allunique(c.port for c in connections) && length(Set(c.node for c in connections)) <= 1 ||
            _nameplate_error("Resolve duplicate tap connections or conflicting busbar nodes.")
    end
    return model, bound
end

_bus_contacts(asset,model) = [AIMORAProject.ProjectId(asset.identity.id.value * "." * role)
    for role in model["terminals"]]

function _bus_conductor_contacts(project,selection)
    contacts = AIMORAProject.ProjectId[]
    owners = Set(p.owner for p in project.graphs.ports if p.identity.id in selection)
    bars = [asset for asset in project.asset_library.assets
        if asset.identity.id in owners && haskey(_BUSBAR_FORMS,asset.asset_type)]
    for asset in bars
        form = _BUSBAR_FORMS[asset.asset_type]
        model, _ = _fixed_port_model(project,asset,[form.model])
        get(model,"common_node",false) || continue
        length(bars) == 1 || _nameplate_error("Choose one busbar tap and a separate equipment terminal.")
        contacts = _bus_contacts(asset,model)
    end
    return contacts
end

function _fixed_port_inputs!(desired, inputs, current, target; placement=false)
    fields = Dict((placement ? "nameplate." * f["field"] : _model_editor_path(f)) => f
        for model in (current,target) for f in model["fields"])
    for (key,value) in inputs
        field = get(fields,key,nothing)
        !isnothing(field) && value isa AbstractString || _nameplate_error("Unknown or invalid model input $key.")
        path = field["path"]
        if isempty(strip(value))
            delete!(desired,path)
        else
            numeric = try
                _authoring_value(strip(value),field["unit"]; orientation=_fixed_orientation(field))
            catch err
                err isa Union{ArgumentError,AIMORAProject.SemanticValidationError,OverflowError} || rethrow()
                _nameplate_error("Enter a positive number for $(field["label"]) in $(field["unit"]).")
            end
            desired[path] = AIMORAProject.AssetProperty(AIMORAProject.FieldPath(path),numeric,_AUTHORING_PROVENANCE)
        end
    end
    _validate_fixed_values(target, Dict(key => prop.value for (key,prop) in desired))
end

function _fixed_port_edit(project, action, asset, options, edits)
    p = AIMORAProject
    p.terminal_content_locked(project,asset.identity.id) &&
        _nameplate_error("Unlock the equipment before editing its model.")
    current, bound = _fixed_port_model(project,asset,options)
    isempty(asset.realizations) || _nameplate_error("Resolve dependent study realizations before editing.")
    changes = Dict{String,String}()
    for edit in edits
        key = edit["path"]
        !haskey(changes,key) && edit["value"] isa AbstractString && isempty(get(edit,"display_unit","")) ||
            _nameplate_error("Enter one value per declared input in its displayed unit.")
        changes[key] = strip(edit["value"])
    end
    explicit = haskey(changes,"model.id")
    id = pop!(changes,"model.id",current["id"])
    index = findfirst(m -> m["id"] == id,options)
    isnothing(index) && _nameplate_error("Choose a model from the same equipment family.")
    target = options[index]
    target["ports"] == current["ports"] && target["symbol"] == current["symbol"] ||
        _nameplate_error("This switch requires an explicit terminal mapping.")
    previous = Dict(string(item.path) => item for item in asset.common)
    desired = copy(previous)
    if explicit
        for item in _model_properties(target,_AUTHORING_PROVENANCE)
            desired[string(item.path)] = item
        end
    elseif !bound && any(startswith("nameplate."),keys(changes))
        _nameplate_error("Select a model before adding new nameplate data to a legacy drawing.")
    end
    _fixed_port_inputs!(desired,changes,current,target)
    patches = _property_patches(asset.identity.id,previous,desired)
    isempty(patches) && return nothing
    commands = [p._semantic_sld_command(action,i,"nameplate",patch) for (i,patch) in enumerate(patches)]
    return p._semantic_sld_plan(project,commands;physical_topology_changed=false)
end

function _fixed_port_fields!(fields,choices,editable,project,asset,options,writable)
    model, bound = try
        _fixed_port_model(project,asset,options)
    catch err
        err isa ServiceError || rethrow()
        pushfirst!(fields["general"],("model.association_issue","Equipment data",err.message))
        return
    end
    choice = _DraftingInspection.InspectionChoice
    pushfirst!(fields["general"],("model.id","Model",model["id"]))
    choices["model.id"] = [choice(;value=m["id"],label=m["label"]) for m in options]
    push!(fields["general"],("model.version","Model version",bound ? model["version"] : "Unbound legacy drawing"))
    if bound
        push!(fields["provenance_audit"],("model.definition_sha256","Definition SHA-256",_MODEL_SIGNATURES[model["id"]]))
    end
    limits = get!(fields,"validation_readiness",Tuple{String,String,String}[])
    for (key,label) in (("study","Study"),("basis","Basis"),("sign","Sign convention"),("unknown","Unknown values"))
        push!(limits,("model." * key,label,model[key]))
    end
    writable &= isempty(asset.realizations) && !AIMORAProject.terminal_content_locked(project,asset.identity.id)
    if bound && writable && _is_balanced_feeder(project) && model["id"] in ("breaker.rated_open","breaker.rated_closed") &&
            all(id -> any(m -> m["id"] == id,options), ("breaker.rated_open","breaker.rated_closed"))
        pushfirst!(fields["general"],("contact.position","Contact state",uppercase(get(model,"contact_state","open"))))
    end
    writable && push!(editable,"model.id")
    for pin in model["ports"]
        role = pin["role"]
        status = ""
        if get(model,"common_node",false)
            terminal = AIMORAProject.ProjectId(asset.identity.id.value * "." * role)
            connection = findfirst(c -> c.port == terminal,project.graphs.physical_connections)
            status = isnothing(connection) ? " · open" :
                " · shared node " * project.graphs.physical_connections[connection].node.value
        end
        push!(fields["connections_terminals"],("terminal." * role,uppercasefirst(role),
            join(pin["phases"]) * " · " * pin["catalog_role"] * " · sequence $(pin["sequence"])" * status))
    end
    ratings = get!(fields,"ratings",Tuple{String,String,String}[])
    values = Dict(string(item.path) => item.value for item in asset.common)
    seen = Set{String}()
    for variant in options, field in variant["fields"]
        path = _model_editor_path(field)
        path in seen && continue
        push!(seen,path)
        value = get(values,field["path"],nothing)
        text = isnothing(value) ? "" : _engineering_decimal_text(value.quantity.value)
        label = field["label"] * " (" * field["unit"] * ") > 0"
        required = [m["label"] for m in options if field["field"] in m["required"]]
        if length(required) == length(options)
            label *= " · required"
        elseif !isempty(required)
            label *= " · required for " * join(required,", ")
        end
        push!(ratings,(path,label,text))
        writable && push!(editable,path)
    end
end
