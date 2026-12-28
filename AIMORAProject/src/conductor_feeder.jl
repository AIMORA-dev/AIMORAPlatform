# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export conductor_feeder_units, conductor_asset_type, conductor_realization

"""SI dimensions for AC resistance per metre, soil resistivity and reactive power."""
function conductor_feeder_units()
    registry = si_unit_registry()
    for (unit,dimension) in (("ohm/m",_dimension(1,1,-3,-2,0)),
                             ("ohm*m",_dimension(3,1,-3,-2,0)),
                             ("var",_dimension(2,1,-3,0,0)))
        registry = register_unit(registry,UnitDefinition(UnitId(unit),dimension,ExactRational(1)))
    end
    return registry
end

function conductor_asset_type(kind::Symbol)
    kind in (:grid,:overhead,:leg) || haskey(_TERMINAL_ROLES,kind) || _semantic_fail(:unsupported_conductor_asset,
        "Expected an AC source, an overhead span or a constant-PQ leg.")
    return SemanticTypeId(NamespaceId("aimora"),ProjectId("asset.conductor.$kind"),v"1.0.0")
end

function conductor_model(kind::Symbol)
    conductor_asset_type(kind)
    return SemanticTypeId(NamespaceId("aimora"),ProjectId("study.conductor.$kind"),v"1.0.0")
end

"""Keep signed source phasors, geometry and leg demands in the document revision."""
function conductor_realization(owner::ProjectId,kind::Symbol,inputs::AbstractVector{AssetProperty},
        provenance::ProvenanceSource)
    return StudyRealization(ProjectId(owner.value * ".phasor"),conductor_model(kind),
        StaticPhasor,AverageValue,ModelExecutable,ModelPrototypeEvidence,inputs,
        DerivedAssetProperty[],ValidityLimit[],provenance)
end

function conductor_demand(project::CanonicalProject,owner::ProjectId,scenario::AbstractString)
    asset = canonical_asset(project,owner)
    zip = terminal_kind(asset) === :zip
    (asset.asset_type == conductor_asset_type(:leg) || zip) && length(asset.realizations) == 1 &&
        isempty(asset.overrides) || _semantic_fail(:unsupported_demand_owner,"Select a constant-PQ leg.")
    model = only(asset.realizations)
    model.model == conductor_model(zip ? :zip : :leg) && model.representation == StaticPhasor &&
        model.fidelity == AverageValue && model.availability == ModelExecutable &&
        isempty(model.derived_parameters) && isempty(model.validity) && length(model.parameters) == (zip ? 10 : 6) ||
        _semantic_fail(:unsupported_load_model,"Check the conductor demand model.")
    scenario in ("Base","Peak") || _semantic_fail(:unsupported_operating_point,"Select Base or Peak.")
    reference = conductor_feeder_units()
    return map((("active","W"),("reactive","var"))) do (name,unit)
        path = FieldPath(lowercase(scenario) * "." * name)
        matches = [p.value for p in model.parameters if p.path == path]
        length(matches) == 1 || _semantic_fail(:missing_load_demand,"Supply $path in $unit.")
        value = only(matches)
        value isa PhysicalValue{ScalarQuantity} && isnothing(value.uncertainty) &&
            isnothing(value.quantity.base) && value.quantity.orientation == OrientationScalar &&
            value.quantity.unit == UnitId(unit) && value.quantity.value isa ExactDecimal &&
            lookup_unit(project.units,UnitId(unit)) == lookup_unit(reference,UnitId(unit)) ||
            _semantic_fail(:invalid_load_demand,"Check $(string(path)) and its unit.")
        value.quantity.value
    end
end

function _leg_labels(project,owner)
    return [label for label in project.drawings.labels if
        label.bound_owner == owner && label.bound_field == "conductor_pair"]
end

function conductor_pairs(project,owner)
    terminal_kind(canonical_asset(project,owner)) === :zip && return Tuple{String,String}[]
    labels = _leg_labels(project,owner)
    blocked = any(lock -> DrawingContentLock in lock.aspects &&
        any(label -> label.identity.id == lock.owner,labels),project.drawings.locks)
    (isempty(labels) || blocked) && return Tuple{String,String}[]
    return [(a,b) for a in ("A","B","C") for b in ("A","B","C","N") if a != b]
end

# Reconnect the same supply port at the same bus. Only the two mapped carriers
# change. The direction of a B–C leg lives in the model, not sorted port order.
function _reconnect_leg!(commands,project,action,owner,inputs,pair,source)
    pair in conductor_pairs(project,owner) ||
        _semantic_fail(:invalid_leg_pair,"Select two distinct conductors on a labelled load.")
    indices = map(("phase","return")) do field
        matches = findall(p -> p.path == FieldPath(field),inputs)
        length(matches) == 1 || _semantic_fail(:missing_leg_field,"Check the $field of the load.")
        only(matches)
    end
    old = map(i -> inputs[i].value,indices)
    old in conductor_pairs(project,owner) ||
        _semantic_fail(:invalid_leg_pair,"Resolve the existing phase and return first.")
    old == pair && return false
    graph = project.graphs
    unique_match(rows,reason) = length(rows) == 1 ? only(rows) :
        _semantic_fail(:ambiguous_leg_connection,reason)
    port = unique_match([p for p in graph.ports if p.owner == owner],"Select one supply port.")
    port.identity.id == ProjectId(owner.value * ".supply") && port.domain == electrical_ac_domain() ||
        _semantic_fail(:invalid_leg_port,"Check the supply terminal and domain.")
    link = unique_match([c for c in graph.physical_connections if c.port == port.identity.id],
        "The supply terminal needs one connection.")
    node = unique_match([n for n in graph.nodes if n.identity.id == link.node],
        "Check the connected bus.")
    carrier(name) = CarrierIdentity(port.domain,ProjectId("carrier." * name))
    old_wires = carrier.(old)
    Set(port.carriers) == Set(old_wires) && length(link.mappings) == 2 &&
        all(k -> CarrierMapping(k,k) in link.mappings,old_wires) ||
        _semantic_fail(:invalid_leg_mapping,"Resolve the existing phase mappings before editing.")
    wires = [carrier(name) for name in pair]
    all(k -> k in node.carriers,wires) ||
        _semantic_fail(:missing_leg_carrier,"The selected bus does not supply these conductors.")
    next_port = SemanticPort(port.identity,owner,port.domain,port.direction,wires,source;
        nominal_level=port.nominal_level)
    next_link = PhysicalConnection(link.identity,link.port,link.node,
        [CarrierMapping(w,w) for w in wires],source)
    add(role,patch) = push!(commands,_semantic_sld_command(action,length(commands)+1,role,patch))
    add("disconnect",DisconnectGraphPatch(PhysicalConnectionElement,link.identity.id))
    add("detach",RemoveGraphElementPatch(GraphPortElement,port.identity.id))
    add("attach",AddGraphElementPatch(next_port))
    add("connect",ConnectGraphPatch(next_link))
    for (i,value) in zip(indices,pair)
        inputs[i].value == value && continue
        inputs[i] = AssetProperty(inputs[i].path,value,source)
    end
    for label in _leg_labels(project,owner)
        next_label = DrawingLabel(label.identity,label.view,label.layer,label.anchor,
            owner.value * "   " * join(pair,"–"),source;style=label.style,
            bound_owner=owner,bound_field=label.bound_field)
        add("caption",ReplaceDrawingRecordPatch(next_label))
    end
    return true
end

function plan_conductor_demand(project::CanonicalProject,action::ProjectId,owner::ProjectId,
        scenario::AbstractString,p_w::ExactDecimal,q_var::ExactDecimal,source::ProvenanceSource;
        connection::Union{Nothing,Tuple{String,String}}=nothing)
    p_w.coefficient >= 0 || _semantic_fail(:invalid_load_demand,"Enter nonnegative absorbed W.")
    terminal_kind(canonical_asset(project,owner)) === :zip && terminal_content_locked(project,owner) &&
        _semantic_fail(:locked_terminal,"Unlock the equipment before editing.")
    current = conductor_demand(project,owner,scenario)
    conductor_demand(project,owner,scenario == "Base" ? "Peak" : "Base")
    model = only(canonical_asset(project,owner).realizations)
    inputs = collect(model.parameters)
    commands = ProjectCommand[]
    changed = !isnothing(connection) &&
        _reconnect_leg!(commands,project,action,owner,inputs,connection,source)
    !changed && current == (p_w,q_var) && return nothing
    for (field,unit,value,prior) in (("active","W",p_w,current[1]),("reactive","var",q_var,current[2]))
        value == prior && continue
        path = FieldPath(lowercase(scenario) * "." * field)
        i = only(findall(p -> p.path == path,inputs))
        inputs[i] = AssetProperty(path,PhysicalValue(ScalarQuantity(value,UnitId(unit),OrientationScalar),source),source)
    end
    replacement = StudyRealization(model.id,model.model,model.representation,model.fidelity,
        model.availability,model.qualification,inputs,collect(model.derived_parameters),collect(model.validity),model.provenance)
    push!(commands,_semantic_sld_command(action,length(commands)+1,"demand",
        ReplaceStudyRealizationPatch(owner,replacement)))
    return _semantic_sld_plan(project,commands;physical_topology_changed=changed)
end
