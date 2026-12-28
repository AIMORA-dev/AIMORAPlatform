# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

const _TERMINAL_ROLES = (
    boundary=("terminal",), zip=("supply",), line=("from","to"),
    transformer=("primary","secondary"), regulator=("primary","secondary"),
    link=("incoming","outgoing"), capacitor=("bus","return"), impedance=("from","to"),
)
terminal_roles(kind::Symbol) = _TERMINAL_ROLES[kind]

function terminal_kind(asset::CanonicalAsset)
    for kind in keys(_TERMINAL_ROLES)
        conductor_asset_type(kind) == asset.asset_type && return kind
    end
    return nothing
end

function terminal_feeder_units()
    siemens = UnitDefinition(UnitId("S"),_dimension(-2,-1,3,2,0),ExactRational(1))
    return register_unit(conductor_feeder_units(),siemens)
end

function terminal_content_locked(project,owner)
    drawing = project.drawings
    ids = Set(v.identity.id for v in project.graphs.view_projections if v.semantic_owner == owner)
    protected = Set(p.identity.id for p in drawing.projections if p.semantic_projection in ids)
    union!(protected,(label.identity.id for label in drawing.labels if label.bound_owner == owner))
    return any(lock -> lock.owner in protected && DrawingContentLock in lock.aspects,drawing.locks)
end

function terminal_setting(project,action,owner,field,value,source)
    asset = canonical_asset(project,owner)
    kind = terminal_kind(asset)
    terminal_content_locked(project,owner) && _semantic_fail(:locked_terminal,"Unlock the equipment before editing.")
    isempty(asset.common) || _semantic_fail(:invalid_realization,"Check common terminal data.")
    (kind === :link && field=="state" && value in ("closed","open") ||
        kind === :regulator && field=="secondary.ratio" && value isa ExactDecimal) ||
        _semantic_fail(:unsupported_setting,"Select a switch or a fixed regulator tap.")
    length(asset.realizations)==1 && isempty(asset.overrides) ||
        _semantic_fail(:invalid_realization,"Expected exactly one terminal model.")
    model = only(asset.realizations)
    inputs = collect(model.parameters)
    path = FieldPath(field)
    matches = findall(p -> p.path==path,inputs)
    length(matches)==1 || _semantic_fail(:missing_setting,"Check $field on $owner.")
    index = only(matches)
    old = inputs[index].value
    if kind === :regulator
        available = [f.value.quantity.value for f in inputs if string(f.path) in ("first.ratio","second.ratio") &&
            f.value isa PhysicalValue{ScalarQuantity} && f.value.quantity.unit == UnitId("1")]
        value in available || _semantic_fail(:unsupported_tap,"Select a tap with supplied terminal data.")
        value = PhysicalValue(ScalarQuantity(value,UnitId("1"),OrientationScalar),source)
        old isa PhysicalValue{ScalarQuantity} && old.quantity == value.quantity && return nothing
    elseif old == value
        return nothing
    end
    inputs[index] = AssetProperty(path,value,source)
    replacement = StudyRealization(model.id,model.model,model.representation,model.fidelity,
        model.availability,model.qualification,inputs,collect(model.derived_parameters),collect(model.validity),model.provenance)
    command = _semantic_sld_command(action,1,"setting",ReplaceStudyRealizationPatch(owner,replacement))
    return _semantic_sld_plan(project,[command];physical_topology_changed=kind === :link)
end
