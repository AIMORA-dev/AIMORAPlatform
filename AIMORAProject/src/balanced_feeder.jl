# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export balanced_load_demand, plan_balanced_demand, balanced_load_realization, balanced_feeder_units

# Compact projects persist these two independent constant-PQ operating points on each load.
# Neither scenario changes the common hardware rating or the connected supply terminal.
const _BALANCED_CASES = ("Base", "Peak")
const _PQ_MODEL = SemanticTypeId(NamespaceId("aimora"), ProjectId("study.balanced_pq"), v"1.0.0")
const _PQ_FIELDS = (("demand.active", "kW"), ("demand.reactive", "kvar"))

function balanced_feeder_units(registry::UnitRegistry = si_unit_registry())
    power = lookup_unit(si_unit_registry(),UnitId("W")).dimension
    for (_, unit) in _PQ_FIELDS
        registry = register_unit(registry, UnitDefinition(UnitId(unit),power,ExactRational(1000)))
    end
    # R1 and X1 are phase quantities per route kilometre.
    return register_unit(registry, UnitDefinition(UnitId("ohm/km"),
        _dimension(1,1,-3,-2,0), ExactRational(1,1000)))
end

function _demand_path(scenario, field)
    scenario in _BALANCED_CASES || _semantic_fail(:unsupported_operating_point,"Select Base or Peak.")
    return FieldPath(lowercase(scenario) * "." * field)
end

function _demand_properties(scenario, p_kw::ExactDecimal, q_kvar::ExactDecimal, source)
    p_kw.coefficient >= 0 || _semantic_fail(:invalid_load_demand,"Enter nonnegative absorbed kW.")
    return [AssetProperty(_demand_path(scenario, field),
        PhysicalValue(ScalarQuantity(value,UnitId(unit),OrientationScalar),source),source)
        for ((field,unit),value) in zip(_PQ_FIELDS,(p_kw,q_kvar))]
end

"""One constant-PQ realization with separate three-phase Base and Peak values. Inductive kvar is positive."""
function balanced_load_realization(owner::ProjectId, base::Tuple{ExactDecimal,ExactDecimal},
    peak::Tuple{ExactDecimal,ExactDecimal}, source::ProvenanceSource)
    inputs = vcat(_demand_properties("Base",base...,source),_demand_properties("Peak",peak...,source))
    return StudyRealization(ProjectId(owner.value * ".pq"),_PQ_MODEL,StaticPhasor,AverageValue,
        ModelExecutable,ModelPrototypeEvidence,inputs,DerivedAssetProperty[],ValidityLimit[],source)
end

function _declared_demand(asset::CanonicalAsset, scenario::AbstractString)
    owner = asset.identity.id
    asset.asset_type == SemanticTypeId(NamespaceId("aimora"), ProjectId("asset.ac_static_load"), v"1.0.0") ||
        _semantic_fail(:unsupported_demand_owner, "$(owner.value) must be a three-phase static load.")
    id = ProjectId(owner.value * ".pq")
    matches = [r for r in asset.realizations if r.id == id]
    length(matches) == 1 || _semantic_fail(:missing_load_demand, "Supply $(owner.value) $scenario kW and kvar.")
    r = only(matches)
    r.model == _PQ_MODEL && r.representation == StaticPhasor && r.fidelity == AverageValue &&
        r.availability == ModelExecutable && r.qualification in (ModelPrototypeEvidence, ModelQualified, ModelProduction) &&
        isempty(r.derived_parameters) && isempty(r.validity) && length(r.parameters) == 4 ||
        _semantic_fail(:unsupported_load_model, "Check the constant-PQ definition for $(owner.value) $scenario.")
    return r
end

function balanced_load_demand(project::CanonicalProject, owner::ProjectId, scenario::AbstractString)
    asset = canonical_asset(project, owner)
    r = _declared_demand(asset, scenario)
    expected = balanced_feeder_units()
    p, q = map(_PQ_FIELDS) do (path, unit)
        values = [field.value for field in r.parameters if field.path == _demand_path(scenario,path)]
        message = "Supply $(owner.value) $scenario $path in $unit."
        length(values) == 1 || _semantic_fail(:missing_load_demand, message)
        value = only(values)
        value isa PhysicalValue{ScalarQuantity} && isnothing(value.uncertainty) &&
            isnothing(value.quantity.base) && value.quantity.orientation == OrientationScalar &&
            value.quantity.unit == UnitId(unit) && value.quantity.value isa ExactDecimal &&
            lookup_unit(project.units, UnitId(unit)) == lookup_unit(expected, UnitId(unit)) ||
            _semantic_fail(:invalid_load_demand, message)
        value.quantity.value
    end
    p.coefficient >= 0 || _semantic_fail(:invalid_load_demand, "$(owner.value) requires nonnegative absorbed kW.")
    return (p_kw = p, q_kvar = q)
end

"""Replace both demand components in a single undoable, revision-bound asset edit."""
function plan_balanced_demand(project::CanonicalProject, action::ProjectId, owner::ProjectId,
    scenario::AbstractString, p_kw::ExactDecimal, q_kvar::ExactDecimal, source::ProvenanceSource)
    current = balanced_load_demand(project, owner, scenario)
    current == (p_kw = p_kw, q_kvar = q_kvar) && return nothing
    other = scenario == "Base" ? "Peak" : "Base"
    balanced_load_demand(project,owner,other)
    r = _declared_demand(canonical_asset(project,owner),scenario)
    updates = _demand_properties(scenario,p_kw,q_kvar,source)
    inputs = [prop for prop in r.parameters if !any(u -> u.path == prop.path,updates)]
    append!(inputs,updates)
    replacement = StudyRealization(r.id,r.model,r.representation,r.fidelity,r.availability,
        r.qualification,inputs,DerivedAssetProperty[],ValidityLimit[],source)
    command = _semantic_sld_command(action, 1, "demand", ReplaceStudyRealizationPatch(owner, replacement))
    return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
end
