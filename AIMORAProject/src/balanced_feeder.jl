# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export balanced_load_demand, plan_balanced_demand, balanced_load_realization, balanced_feeder_units

# Compact projects persist these two independent constant-PQ operating points on each load.
# Neither scenario changes the common hardware rating or the connected supply terminal.
const _BALANCED_CASES = ("Base", "Peak")
const _PQ_MODEL = SemanticTypeId(NamespaceId("aimora"), ProjectId("study.balanced_pq"), v"1.0.0")
const _PQ_FIELDS = (("demand.active", "kW"), ("demand.reactive", "kvar"))

function balanced_feeder_units(registry::UnitRegistry = si_unit_registry(); calculations=false)
    power = lookup_unit(si_unit_registry(),UnitId("W")).dimension
    if calculations
        registry = register_unit(registry,UnitDefinition(UnitId("H"),_dimension(2,1,-2,-2,0),ExactRational(1)))
    end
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
    inputs = collect(r.parameters)
    for update in updates
        i = only(findall(prop -> prop.path == update.path, inputs))
        inputs[i].value.quantity == update.value.quantity && continue
        inputs[i] = update
    end
    replacement = StudyRealization(r.id,r.model,r.representation,r.fidelity,r.availability,
        r.qualification,inputs,DerivedAssetProperty[],ValidityLimit[],r.provenance)
    command = _semantic_sld_command(action, 1, "demand", ReplaceStudyRealizationPatch(owner, replacement))
    return _semantic_sld_plan(project, [command]; physical_topology_changed = false)
end

const _SERIES_MODEL = SemanticTypeId(NamespaceId("aimora"),ProjectId("study.series_parameters"),v"1.0.0")
_series_id(owner) = ProjectId(owner.value * ".series")
function _series_record(asset)
    isempty(asset.realizations) && return nothing
    length(asset.realizations) == 1 || _semantic_fail(:unsupported_realization,"Expected one series record.")
    r = only(asset.realizations)
    r.id == _series_id(asset.identity.id) && r.model == _SERIES_MODEL ||
        _semantic_fail(:unsupported_realization,"Resolve the other study realization first.")
    return r
end

# The named digest map preserves exact values and provenance independently of display names.
function _series_record(project,owner,grid,receipt,version)
    asset = canonical_asset(project,owner)
    source = asset.provenance
    fields = AssetProperty[]
    derived = DerivedAssetProperty[]
    add(path,value,origin=source) = push!(fields,AssetProperty(FieldPath(path),value,origin))
    add("receipt.revision",receipt.revision)
    add("receipt.method",receipt.method)
    add("receipt.version",version)
    add("receipt.signature",receipt.signature)
    hashes = ContentDigest[]
    function bind(key,value,origin)
        digest = _semantic_digest("series/1/" * key,_semantic_signature(project,value,HashResolvedProject))
        add("input." * key,string(digest),origin)
        push!(hashes,digest)
    end
    for (role,a) in (("branch",asset),("supply",canonical_asset(project,grid)))
        for prop in a.common
            path = string(prop.path)
            role == "supply" && !(path in ("flow.base","nameplate.frequency")) && continue
            startswith(path,"symbol.") && continue
            bind(role * "." * path,prop,prop.provenance)
        end
    end
    for end_role in (:from,:to)
        node_id = ProjectId(getproperty(receipt.values,end_role))
        node = only(n for n in project.graphs.nodes if n.identity.id == node_id)
        bind("bus." * string(end_role) * ".nominal_level",node.nominal_level,node.nominal_level.provenance)
    end
    for (key,value) in pairs(receipt.values)
        bind("resolved." * string(key),string(value),source)
    end
    decimal(x) = parse_exact_decimal(string(x))
    for output in receipt.outputs
        name = string(output.name)
        add("formula." * name,output.formula)
        add("dependencies." * name,join(output.dependencies,","))
        unit = UnitId(string(output.unit))
        base = output.unit == :pu ? BaseReference(BaseAsset,ProjectReference(ReferenceAsset,
            output.name == :leakage ? owner : grid)) : nothing
        v = output.value
        q = v isa Complex ? ComplexQuantity(decimal(real(v)),decimal(imag(v)),unit,OrientationScalar;base) :
            ScalarQuantity(decimal(v),unit,OrientationScalar;base)
        property = AssetProperty(FieldPath("series." * name),PhysicalValue(q,source),source)
        push!(derived,DerivedAssetProperty(property,_SERIES_MODEL,hashes))
    end
    return StudyRealization(_series_id(owner),_SERIES_MODEL,StaticPhasor,AverageValue,
        ModelExecutable,ModelPrototypeEvidence,fields,derived,ValidityLimit[],source)
end

function _series_replay(project,action,commands)
    1 <= length(commands) <= 2 || _semantic_fail(:invalid_history,"Invalid calculation history.")
    owner = first(commands).patch.owner
    replay = ProjectCommand[]
    records = 0
    for cmd in commands
        patch = cmd.patch
        patch.owner == owner || _semantic_fail(:invalid_history,"Changed calculation owner.")
        if patch isa Union{AddStudyRealizationPatch,ReplaceStudyRealizationPatch}
            patch.realization.model == _SERIES_MODEL && patch.realization.id == _series_id(owner) ||
                _semantic_fail(:invalid_history,"Changed calculation model.")
            records += 1
        elseif patch isa RemoveStudyRealizationPatch
            patch.realization == _series_id(owner) || _semantic_fail(:invalid_history,"Wrong calculation ID.")
            records += 1
        elseif !(patch isa SetAssetCommonPropertyPatch && patch.property.path == FieldPath("electrical.length"))
            _semantic_fail(:invalid_history,"Unexpected calculation input.")
        end
        push!(replay,_semantic_sld_command(action,length(replay)+1,"series_history",patch))
    end
    records == 1 || _semantic_fail(:invalid_history,"Expected one calculation record.")
    return _semantic_sld_plan(project,replay;physical_topology_changed=false)
end
