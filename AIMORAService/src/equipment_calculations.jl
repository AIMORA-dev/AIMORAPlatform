# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# A project and a standalone draft both resolve to a typed case. Only the Service
# supplies the source identity and lock policy. Neither arrives in the edit list.
function _branch_preview(case, id, updates; source, locks, expected = nothing, reviewed = nothing)
    flow, calc = AIMORA.PowerFlowStudy, AIMORA.PhysicalParameters
    reject(code,key,text) = throw(calc.CalculationError(code,key,text))
    matches = [b for b in case.branches if b.id == id]
    length(matches) == 1 || reject(:missing,:identity,"Select a unique branch.")
    branch = only(matches)
    branch isa Union{flow.Cable,flow.Transformer} ||
        reject(:invalid_input,:model,"Select a series cable or two-winding transformer.")
    bus = only(b for b in case.buses if b.id == branch.from)
    receipt(b) = calc.branch_receipt(b,case.revision;source,
        base_mva=case.base_mva,kv_ll=bus.nominal_kv,frequency_hz=case.frequency_hz)
    current = receipt(branch)
    length_km = nothing
    for entry in updates
        entry isa Pair && first(entry) === :length_m && branch isa flow.Cable ||
            reject(:invalid_input,:fields,"Only cable length in metres can be changed here.")
        isnothing(length_km) || reject(:duplicate,:length_m,"Send length only once.")
        value = last(entry)
        value isa AIMORAProject.ExactDecimal && value.coefficient > 0 ||
            reject(:invalid_input,:length_m,"Enter a positive length in metres.")
        length_km = parse(Float64,string(value)) / 1000
    end
    candidate = isnothing(length_km) ? current : receipt(flow.Cable(branch.id,branch.from,
        branch.to,length_km,branch.r_ohm_km,branch.x_ohm_km,branch.temperature_c,
        branch.circuits,branch.ampacity_a,branch.closed,branch.model))
    calc.verify_preview(candidate,current,locks;
        expected_signature=isnothing(expected) ? current.signature : expected)
    isnothing(reviewed) || reviewed == candidate.signature ||
        reject(:stale,:signature,"Review the changed calculation before applying.")
    return (; current, candidate)
end

function _winding_current(case,id,role)
    calc = AIMORA.PhysicalParameters
    role in (:primary,:secondary) || throw(calc.CalculationError(:invalid_input,:role,"Choose a winding."))
    x = only(b for b in case.branches if b.id == id && b isa AIMORA.PowerFlowStudy.Transformer)
    source = string(id,".",role)
    kv = role === :primary ? x.hv_kv : x.lv_kv
    inputs = [:s=>calc.Input(1000*x.rating_mva,:kVA,:imported,source; locked=true),
        :v=>calc.Input(kv,:kV_LL,:imported,source; locked=true)]
    base = calc.ac(source,case.revision,inputs,())
    return calc.preview_ac(source,case.revision,base,(),(:i,);current_signature=base.signature)
end

function _length_preview(session, scenario, id, updates; expected=nothing, reviewed=nothing)
    p, e = AIMORAProject, AIMORA.PhysicalParameters
    project = session.revision.project
    asset = p.canonical_asset(project,p.ProjectId(id))
    policy = [v.value for v in asset.common if string(v.path) == "policy.length_locked"]
    length(policy) == 1 && only(policy) isa Bool ||
        throw(e.CalculationError(:missing,:length_m,"Set the cable length lock explicitly."))
    case = _balanced_case(project,scenario,drafting_revision(session);refreshing=id)
    branch = only(b for b in case.branches if b.id == id)
    branch isa AIMORA.PowerFlowStudy.Cable ||
        throw(e.CalculationError(:invalid_input,:model,"Select a series cable."))
    protected = filter(k -> only(policy) || k != :length_km,fieldnames(typeof(branch)))
    locks = (protected...,:frequency_hz,:base_mva,:kv_ll)
    receipt = _branch_preview(case,id,updates;source=asset.provenance.id.value,locks,expected)
    original = only(item.value.quantity.value for item in asset.common if string(item.path) == "electrical.length")
    exact = isempty(updates) ? original : last(only(updates))
    only(policy) && exact != original && throw(e.CalculationError(:locked,:length_m,"Cable length is locked."))
    signature = e.digest((receipt.candidate.signature,string(exact),:m,locks))
    isnothing(reviewed) || signature == reviewed ||
        throw(e.CalculationError(:stale,:signature,"Preview this exact length again."))
    previous = p._series_record(asset)
    saved = !isnothing(previous) && _series_current(project,case,asset.identity.id,previous)
    return (;receipt...,signature,saved)
end

function _apply_length_preview(session,action,request)
    p = AIMORAProject
    session.inline_updates && length(request["semantic_ids"]) == 1 && isempty(request["points"]) ||
        _feeder_error("Select a writable cable.")
    id = only(request["semantic_ids"])
    fields = request["attributes"]
    Set(keys(fields)) == Set(("length_m","scenario","baseline","reviewed")) ||
        _feeder_error("Supply only the reviewed cable length, scenario and signatures.")
    text(k) = _required_string(fields,k;maximum_bytes=64)
    updates = [:length_m=>p.parse_exact_decimal(text("length_m"))]
    result = _length_preview(session,text("scenario"),id,updates;expected=text("baseline"),reviewed=text("reviewed"))
    project,owner = session.revision.project,p.ProjectId(id)
    plan = p._plan_engineering_field_edit(project,action,owner,p.FieldPath("electrical.length"),text("length_m"))
    commands = isnothing(plan) ? p.ProjectCommand[] : collect(plan.commands)
    working = isempty(commands) ? project : first(p._apply_command(project,only(commands)))
    case = _balanced_case(working,text("scenario"),drafting_revision(session);refreshing=id)
    isempty(commands) && result.saved && return nothing
    record = _series_realization(working,case,owner,result.candidate.revision)
    any(x->string(x.path)=="receipt.signature" && x.value==result.candidate.signature,record.parameters) ||
        _feeder_error("The committed calculation differs from the preview.")
    previous = p._series_record(p.canonical_asset(project,owner))
    patch = isnothing(previous) ? p.AddStudyRealizationPatch(owner,record) : p.ReplaceStudyRealizationPatch(owner,record)
    push!(commands,p._semantic_sld_command(action,length(commands)+1,"series",patch))
    return p._semantic_sld_plan(project,commands;physical_topology_changed=false)
end

# The calculator can record an existing nominal pair test. It cannot change test data.
function _transformer_preview(session,scenario,id;expected=nothing,reviewed=nothing)
    p,e = AIMORAProject,AIMORA.PhysicalParameters
    project,owner = session.revision.project,p.ProjectId(id)
    asset = p.canonical_asset(project,owner)
    case = _balanced_case(project,scenario,drafting_revision(session);refreshing=id)
    _feeder_model(project,asset)["id"] == "transformer.two_winding_tests" ||
        _feeder_error("Choose a two-winding transformer with a nominal pair test.")
    locks = (fieldnames(AIMORA.PowerFlowStudy.Transformer)...,:base_mva,:frequency_hz,:kv_ll)
    receipt = _branch_preview(case,id,();source=asset.provenance.id.value,locks,expected)
    record = _series_realization(project,case,owner,case.revision)
    inputs = [(string(item.path),item.value) for item in record.parameters]
    nominal = (primary=_winding_current(case,id,:primary).values.i,
        secondary=_winding_current(case,id,:secondary).values.i)
    signature = e.digest((inputs,locks,nominal))
    isnothing(reviewed) || signature == reviewed ||
        throw(e.CalculationError(:stale,:signature,"Review the transformer test again."))
    previous = p._series_record(asset)
    saved = !isnothing(previous) && _series_current(project,case,owner,previous)
    return (;receipt...,signature,record,saved,nominal)
end

function _record_transformer(session,action,request)
    p = AIMORAProject
    session.inline_updates && length(request["semantic_ids"])==1 && isempty(request["points"]) ||
        _feeder_error("Select a writable transformer.")
    id = only(request["semantic_ids"])
    owner,project = p.ProjectId(id),session.revision.project
    attrs = request["attributes"]
    Set(keys(attrs)) == Set(("baseline","reviewed","scenario")) ||
        _feeder_error("Only the reviewed series test can be recorded.")
    text(k) = _required_string(attrs,k;maximum_bytes=64)
    result = _transformer_preview(session,text("scenario"),id;expected=text("baseline"),reviewed=text("reviewed"))
    result.saved && return nothing
    previous = p._series_record(p.canonical_asset(project,owner))
    patch = isnothing(previous) ? p.AddStudyRealizationPatch(owner,result.record) :
        p.ReplaceStudyRealizationPatch(owner,result.record)
    return p._semantic_sld_plan(project,[p._semantic_sld_command(action,1,"series",patch)];
        physical_topology_changed=false)
end

function _series_realization(project,case,owner,revision)
    p,e = AIMORAProject,AIMORA.PhysicalParameters
    asset = p.canonical_asset(project,owner)
    branch = only(x for x in case.branches if x.id == owner.value)
    bus = only(b for b in case.buses if b.id == branch.from)
    receipt = e.branch_receipt(branch,revision;source=asset.provenance.id.value,
        base_mva=case.base_mva,kv_ll=bus.nominal_kv,frequency_hz=case.frequency_hz)
    return p._series_record(project,owner,p.ProjectId(only(case.grids).id),receipt,e.VERSION_ID)
end

function _series_current(project,case,owner,record)
    revisions = [x.value for x in record.parameters if string(x.path)=="receipt.revision"]
    length(revisions)==1 && only(revisions) isa String && !isempty(strip(only(revisions))) || return false
    return _series_realization(project,case,owner,only(revisions)) == record
end

function _series_seed(case, point, id)
    calc, flow = AIMORA.PhysicalParameters, AIMORA.PowerFlowStudy
    point isa flow.OperatingPointResult && isdefined(flow,:current_result) &&
        applicable(flow.current_result,case,point) && flow.current_result(case,point) ||
        throw(calc.CalculationError(:stale,:revision,"Run this operating point again."))
    any(x->x.id == id && x isa flow.Cable && x.closed,case.branches) ||
        throw(calc.CalculationError(:invalid_input,:branch,"Select a closed cable."))
    return calc.phasor_seed(case,point,id)
end

function _series_seed(session, scenario, point, id)
    case = _balanced_case(session.revision.project,scenario,drafting_revision(session))
    return _series_seed(case,point,id)
end

# Read-only steady-state transfer. Never restore an EMT state from presentation rows.
function _cable_phasors(case, point)
    rows = Dict{String,Any}[]
    for branch in case.branches
        branch isa AIMORA.PowerFlowStudy.Cable && branch.closed || continue
        seed = try
            _series_seed(case,point,branch.id)
        catch err
            err isa ArgumentError || rethrow()
            _feeder_error("Cannot verify signed cable terminals for $(branch.id).")
        end
        seed.order == (:A,:B,:C) && seed.source == point.signature &&
            length(seed.current_a) == length(seed.drop_v) == 3 &&
            all(isfinite,seed.current_a) && all(isfinite,seed.drop_v) &&
            isfinite(seed.rl.r_ohm) && isfinite(seed.rl.l_h) ||
            _feeder_error("Invalid series equivalent for $(branch.id).")
        for (i,k) in pairs(seed.order)
            current, drop = seed.current_a[i],seed.drop_v[i]
            push!(rows,Dict{String,Any}("id"=>branch.id,"phase"=>string(k),
                "from"=>branch.from,"to"=>branch.to,
                "current_real_a"=>real(current),"current_imag_a"=>imag(current),
                "drop_real_v"=>real(drop),"drop_imag_v"=>imag(drop),
                "resistance_ohm"=>seed.rl.r_ohm,"inductance_h"=>seed.rl.l_h))
        end
    end
    return rows
end

# Explicit SI input rows only. A feeder impedance is never used as conductor geometry.
function _geometry_preview(id::Symbol, revision::String, kind::Symbol, rows;
        source::String, frame::String, length_m, frequency_hz, soil_ohm_m, conductance)
    line, calc = AIMORA.LineParameters, AIMORA.PhysicalParameters
    reject(key,text) = throw(calc.CalculationError(:invalid_input,key,text))
    !isempty(strip(source)) && !isempty(strip(frame)) && !isempty(strip(revision)) ||
        reject(:source,"Provide a source, revision and coordinate reference.")
    all(x -> x isa Real && !(x isa Bool) && isfinite(x) && x > 0,
        (length_m,frequency_hz,soil_ohm_m)) || reject(:basis,"Require positive length, frequency and soil resistivity.")
    kind in (:cable,:modified_carson) || reject(:method,"Select an explicit conductor model.")
    fields = kind === :cable ?
        (:radius_m,:x_m,:depth_m,:resistivity_ohm_m,:relative_permittivity,:relative_permeability) :
        (:phase,:resistance_ohm_m,:gmr_m,:diameter_m,:x_m,:height_m)
    isempty(rows) && reject(:conductors,"Supply conductor rows.")
    order = Symbol[]
    for row in rows
        row isa NamedTuple && haskey(row,:id) && row.id isa Symbol &&
            Set(keys(row)) == Set((:id,fields...)) || reject(:fields,"Supply all SI fields for each conductor.")
        row.id in order && throw(calc.CalculationError(:duplicate,:id,"Repeated conductor identity."))
        all(k -> row[k] isa Real && !(row[k] isa Bool) && isfinite(row[k]),fields) ||
            reject(:fields,"Supply finite SI quantities.")
        push!(order,row.id)
    end
    context = source * " / " * frame
    sample = try
        if kind === :cable
            isnothing(conductance) || reject(:conductance,"This cable model assumes lossless dielectric.")
            wires = [line.CableGeometryConductor(r.radius_m,r.x_m,r.depth_m;
                resistivity_ohm_m=r.resistivity_ohm_m,relative_permittivity=r.relative_permittivity,
                relative_permeability=r.relative_permeability) for r in rows]
            line.cable_primitive(id,order,wires,length_m,frequency_hz,soil_ohm_m;source=context)
        else
            all(r -> r.phase isa Integer && r.phase >= 0,rows) || reject(:phase,"Specify a phase index or shield zero.")
            conductance isa NamedTuple && keys(conductance)==(:order,:s_per_m) &&
                conductance.order == order && conductance.s_per_m isa AbstractMatrix &&
                all(x -> x isa Real && !(x isa Bool) && isfinite(x),conductance.s_per_m) ||
                reject(:conductance,"Supply G in S/m in the same conductor order.")
            wires = [line.overhead_wire(r.phase;resistance_ohm_m=r.resistance_ohm_m,
                gmr_m=r.gmr_m,diameter_m=r.diameter_m,x_m=r.x_m,height_m=r.height_m,name=string(r.id)) for r in rows]
            line.modified_carson(id,order,wires,length_m,frequency_hz,soil_ohm_m,
                conductance.s_per_m;source=context)
        end
    catch err
        err isa ArgumentError || rethrow()
        reject(:geometry,sprint(showerror,err))
    end
    signature = calc.digest((revision,source,frame,kind,sample.signature))
    return (;signature,revision,source,frame,kind,order=Tuple(order),sample,rlgc=calc.rlgc(sample))
end

function _calculation_errors(f)
    try
        return f()
    catch err
        err isa AIMORA.PhysicalParameters.CalculationError || rethrow()
        status = err.code === :stale ? "REVISION_CONFLICT" : "SEMANTIC_EDIT_REJECTED"
        throw(ServiceError(status,err.detail,Dict{String,Any}(
            "code"=>string(err.code),"field"=>string(err.key))))
    end
end

function _series_sources(project,asset,record)
    p = AIMORAProject
    rows = Dict{String,String}[]
    grid = only(a for a in project.asset_library.assets if any(x->string(x.path)=="flow.sequence",a.common))
    length_editable = any(x->string(x.path)=="policy.length_locked" && x.value===false,asset.common)
    for (role,a) in (("branch",asset),("supply",grid))
        for x in a.common
            path = string(x.path)
            key = "input.$role.$path"
            index = findfirst(field->string(field.path)==key,record.parameters)
            isnothing(index) && continue
            value = x.value
            if value isa p.PhysicalValue{p.ScalarQuantity}
                q = value.quantity
                text = q.value isa p.ExactDecimal ? _engineering_decimal_text(q.value) : string(q.value)
                unit = q.unit.value
            elseif value isa Union{String,Integer,Bool}
                text,unit = string(value),""
            else
                _feeder_error("Unsupported source for $path.")
            end
            push!(rows,Dict("path"=>a.identity.id.value * "." * path,"value"=>text,"unit"=>unit,
                "source"=>x.provenance.id.value,"digest"=>record.parameters[index].value,
                "access"=>length_editable && path=="electrical.length" ? "Editable" : "Protected"))
        end
    end
    return rows
end

function _nominal_demand(id,revision,source,voltage,active,reactive; load=nothing)
    calc = AIMORA.PhysicalParameters
    active.coefficient >= 0 || _feeder_error("Enter nonnegative absorbed kW.")
    function scalar(value, key)
        x = tryparse(Float64,string(value))
        !isnothing(x) && isfinite(x) && (value.coefficient == 0 || !iszero(x)) ||
            throw(calc.CalculationError(:invalid_input,key,"Demand exceeds the supported range."))
        return x
    end
    # Both signed components are supplied. Never back-solve Q from power factor.
    return try
        inputs = [:v => voltage]
        if !isnothing(load)
            push!(inputs, :p => calc.Input(load.p_kw,:kW,:imported,source),
                :q => calc.Input(load.q_kvar,:kvar,:imported,source))
        end
        current = calc.ac(id,revision,inputs,())
        changes = [:p => calc.Input(scalar(active,:p),:kW,:user,source),
                   :q => calc.Input(scalar(reactive,:q),:kvar,:user,source)]
        targets = active.coefficient == 0 && reactive.coefficient == 0 ? (:s,:i) : (:s,:i,:pf)
        current, calc.preview_ac(id,revision,current,changes,targets;
            current_signature=current.signature)
    catch err
        err isa ArgumentError || rethrow()
        throw(calc.CalculationError(:invalid_input,:demand,sprint(showerror,err)))
    end
end

# These are three-phase nameplate-basis quantities, independent of any solved voltage.
function _load_calculation(session, id, scenario, active, reactive)
    calc = AIMORA.PhysicalParameters
    revision = drafting_revision(session)
    project = session.revision.project
    case = _balanced_case(project,scenario,revision)
    matches = filter(l -> l.id == id, case.loads)
    length(matches) == 1 || _feeder_error("Select a balanced constant-power load.")
    load = only(matches)
    bus = only(b for b in case.buses if b.id == load.bus)
    source = string(id,".",scenario)
    voltage = calc.Input(bus.nominal_kv,:kV_LL,:imported,bus.id; locked=true)
    baseline, candidate = _nominal_demand(id,case.revision,source,voltage,active,reactive;load)
    values = candidate.values
    reviewed = calc.digest((candidate.signature,source,bus.id,string(active),string(reactive)))
    return Dict{String,Any}("asset"=>id,"revision"=>revision,"scenario"=>scenario,
        "baseline"=>baseline.signature,"reviewed"=>reviewed,"bus"=>bus.id,
        "nominal_kv_ll"=>values.v,"apparent_kva"=>values.s,"nominal_current_a"=>values.i,
        "power_factor"=>get(values,:pf,nothing),
        "reactive_direction"=>_reactive_direction(values.q),
        "formulas"=>[candidate.provenance[k].transformation for k in (:s,:i,:pf) if haskey(values,k)])
end

function _load_preview(session,id,scenario,entries)
    values = Dict{String,AIMORAProject.ExactDecimal}()
    for entry in entries
        entry isa AbstractDict && Set(keys(entry)) == Set(("field","value","unit")) ||
            throw(ServiceError("INVALID_REQUEST","Supply demand fields with explicit units."))
        field = _required_string(entry,"field";maximum_bytes=32)
        (field,entry["unit"]) in AIMORAProject._PQ_FIELDS ||
            throw(ServiceError("INVALID_REQUEST","Use active kW and reactive kvar."))
        haskey(values,field) && throw(ServiceError("INVALID_REQUEST","Repeated demand field."))
        values[field] = try
            AIMORAProject.parse_exact_decimal(_required_string(entry,"value";maximum_bytes=64))
        catch err
            err isa Union{ArgumentError,AIMORAProject.SemanticValidationError} || rethrow()
            throw(ServiceError("INVALID_REQUEST","Enter exact numeric demand values."))
        end
    end
    length(values)==2 || throw(ServiceError("INVALID_REQUEST","Supply both kW and kvar."))
    return _load_calculation(session,id,scenario,values["demand.active"],values["demand.reactive"])
end

function _preview_calculation(session,parameters)
    p = AIMORAProject
    revision = _required_semantic_revision(parameters)
    revision == drafting_revision(session) || throw(ServiceError("REVISION_CONFLICT","Refresh the drawing."))
    Set(keys(parameters)) == Set(("project_id","base_revision","asset","scenario","updates")) ||
        throw(ServiceError("INVALID_REQUEST","Supply only the branch, scenario and field changes."))
    id = _required_string(parameters,"asset";maximum_bytes=128)
    scenario = _required_string(parameters,"scenario";maximum_bytes=16)
    entries = parameters["updates"]
    entries isa AbstractVector && length(entries) <= 16 ||
        throw(ServiceError("INVALID_REQUEST","Supply a bounded list of changes."))
    if any(entry -> entry isa AbstractDict &&
            get(entry,"field",nothing) in ("demand.active","demand.reactive"),entries)
        return _load_preview(session,id,scenario,entries)
    end
    updates = Pair{Symbol,p.ExactDecimal}[]
    for entry in entries
        entry isa AbstractDict && Set(keys(entry)) == Set(("field","value","unit")) &&
            entry["field"] == "electrical.length" && entry["unit"] == "m" ||
            throw(ServiceError("INVALID_REQUEST","Only electrical length in metres is editable."))
        text = _required_string(entry,"value";maximum_bytes=64)
        exact = try
            p.parse_exact_decimal(text)
        catch err
            err isa Union{ArgumentError,p.SemanticValidationError} || rethrow()
            throw(ServiceError("INVALID_REQUEST","Enter an exact length in metres."))
        end
        push!(updates,:length_m=>exact)
    end
    project = session.revision.project
    matches = [a for a in project.asset_library.assets if a.identity.id.value == id]
    length(matches)==1 || throw(ServiceError("RESOURCE_NOT_FOUND","Select an existing asset."))
    asset = only(matches)
    model = _feeder_model(project,asset)
    transformer = model["id"] == "transformer.two_winding_tests"
    if transformer
        isempty(updates) || throw(ServiceError("INVALID_REQUEST","Transformer test inputs are protected."))
    elseif model["id"] != "cable.length"
        throw(ServiceError("INVALID_REQUEST","Select a series cable or two-winding transformer."))
    end
    result = transformer ? _transformer_preview(session,scenario,id) : _length_preview(session,scenario,id,updates)
    baseline = transformer ? result.record : _series_realization(project,
        _balanced_case(project,scenario,revision;refreshing=id),asset.identity.id,result.current.revision)
    inputs = _series_sources(project,asset,baseline)
    if transformer
        return Dict{String,Any}("asset"=>id,"revision"=>revision,"scenario"=>scenario,
            "baseline"=>result.current.signature,"reviewed"=>result.signature,
            "nominal_primary_a"=>result.nominal.primary,"nominal_secondary_a"=>result.nominal.secondary,
            "record_only"=>true,"saved"=>result.saved,"locked"=>true,"writable"=>session.inline_updates,
            "method"=>result.current.method,"source"=>result.current.source,"inputs"=>inputs,
            "current"=>_series_rows(result.current),"candidate"=>_series_rows(result.candidate))
    end
    locked = only(v.value for v in asset.common if string(v.path) == "policy.length_locked")
    length_m = only(v.value.quantity.value for v in asset.common if string(v.path) == "electrical.length")
    return Dict{String,Any}("asset"=>id,"revision"=>revision,"scenario"=>scenario,
        "baseline"=>result.current.signature,"reviewed"=>result.signature,
        "saved"=>result.saved,"temperature_c"=>result.current.values.temperature_c,
        "lock_source"=>only(x.provenance.id.value for x in asset.common if string(x.path)=="policy.length_locked"),
        "length_m"=>_engineering_decimal_text(length_m),"locked"=>locked,"writable"=>session.inline_updates,
        "method"=>result.current.method,"source"=>result.current.source,"inputs"=>inputs,
        "current"=>_series_rows(result.current),"candidate"=>_series_rows(result.candidate))
end

function _series_rows(r)
    [Dict("name"=>string(o.name),"unit"=>string(o.unit),"formula"=>o.formula,
            "real"=>real(o.value),"imag"=>imag(o.value),"dependencies"=>collect(string.(o.dependencies)))
            for o in r.outputs]
end

# Project-free inputs carry no project identity, commit token or inferred defaults.
const _CABLE_DRAFT_FIELDS = (
    ("id","Cable ID",""), ("from","From bus",""), ("to","To bus",""),
    ("length_m","Route length","m"), ("r","R1 per circuit","Ω/km"), ("x","X1 per circuit","Ω/km"),
    ("temperature","R1 temperature or unknown","°C"), ("circuits","Equal parallel circuits",""),
    ("rating","Rating per circuit","A"), ("state","State",""),
    ("base","Three-phase base","MVA"), ("voltage","Line voltage RMS","kV"), ("frequency","Frequency","Hz"),
)

function _draft_fields(parameters,schema)
    isempty(parameters) && return Dict("fields"=>[
        Dict("key"=>key,"label"=>label,"unit"=>unit,
            "choices"=>key=="state" ? ["Open","Closed"] : String[]) for (key,label,unit) in schema])
    reject(message) = throw(ServiceError("INVALID_REQUEST",message))
    Set(keys(parameters)) == Set(["inputs"]) || reject("Supply only the calculator inputs.")
    entries = parameters["inputs"]
    entries isa AbstractVector && length(entries)==length(schema) ||
        reject("Supply every calculator input exactly once.")
    raw = Pair{String,String}[]
    for entry in entries
        entry isa AbstractDict && Set(keys(entry))==Set(["key","unit","value"]) ||
            reject("Supply the field name, unit and value.")
        key = _required_string(entry,"key";maximum_bytes=32)
        any(p->first(p)==key,raw) && reject("Repeated calculator input $key.")
        idx = findfirst(row->first(row)==key,schema)
        isnothing(idx) && reject("Unknown calculator input $key.")
        _,label,unit = schema[idx]
        entry["unit"] === nothing && reject("Check the unit for $label.")
        isequal(entry["unit"],unit) || reject("Check the unit for $label.")
        value = entry["value"]
        value isa AbstractString && 0<ncodeunits(value)<=64 && strip(value)==value &&
            !any(iscntrl,value) || reject("Enter $label.")
        push!(raw,key=>String(value))
    end
    return Dict(raw)
end

const _LOAD_DRAFT_FIELDS = (
    ("id","Load ID",""), ("p","P · Absorbed power (three-phase)","kW"),
    ("q","Q · Reactive power (three-phase)","kvar"), ("v","V_LL · Nominal line-to-line RMS","kV"),
)

function _draft_load_preview(parameters)
    fields = _draft_fields(parameters,_LOAD_DRAFT_FIELDS)
    isempty(parameters) && return fields
    calc = AIMORA.PhysicalParameters
    function decimal(key)
        try
            AIMORAProject.parse_exact_decimal(fields[key])
        catch err
            err isa Union{ArgumentError,AIMORAProject.SemanticValidationError} || rethrow()
            throw(ServiceError("INVALID_REQUEST","Enter a decimal value for $key."))
        end
    end
    kv = tryparse(Float64,string(decimal("v")))
    !isnothing(kv) && isfinite(kv) && kv>0 ||
        throw(ServiceError("INVALID_REQUEST","Enter a positive nominal voltage in kV."))
    revision = calc.digest(Tuple(fields[key] for (key,_,_) in _LOAD_DRAFT_FIELDS))
    source = "manual.load"
    voltage = calc.Input(kv,:kV_LL,:user,source;locked=true)
    _, candidate = _nominal_demand(fields["id"],revision,source,voltage,decimal("p"),decimal("q"))
    values = candidate.values
    outputs = [Dict{String,Any}("name"=>name,"real"=>values[key],"unit"=>unit,
        "formula"=>candidate.provenance[key].transformation,
        "dependencies"=>[getproperty((p="P",q="Q",v="V_LL",s="S"),k) for k in candidate.dependencies[key]])
        for (key,name,unit) in ((:s,"Apparent power","kVA"),(:i,"Line current","A"),
            (:pf,"Power factor","ratio")) if haskey(values,key)]
    return Dict{String,Any}("source"=>source,"method"=>calc.VERSION_ID,
        "signature"=>candidate.signature,"outputs"=>outputs,
        "power_factor_defined"=>haskey(values,:pf),
        "reactive_direction"=>_reactive_direction(values.q))
end

_reactive_direction(q) = iszero(q) ? "none" : q > 0 ? "inductive" : "capacitive"

function _draft_cable_preview(parameters)
    fields = _draft_fields(parameters,_CABLE_DRAFT_FIELDS)
    isempty(parameters) && return fields
    reject(message) = throw(ServiceError("INVALID_REQUEST",message))
    function number(key)
        value = tryparse(Float64,fields[key])
        !isnothing(value) && isfinite(value) && occursin(r"^[+-]?(?:[0-9]+(?:[.][0-9]*)?|[.][0-9]+)(?:[eE][+-]?[0-9]+)?$",fields[key]) ||
            reject("Enter a finite decimal for $key.")
        iszero(value) && any(c->c in '1':'9',first(split(lowercase(fields[key]),'e'))) &&
            reject("The value of $key is too small to represent.")
        return value
    end
    circuits = tryparse(Int,fields["circuits"])
    !isnothing(circuits) && circuits>0 || reject("Enter a positive integer circuit count.")
    fields["state"] in ("Open","Closed") || reject("Choose Open or Closed.")
    temperature = lowercase(fields["temperature"])=="unknown" ? nothing : number("temperature")
    branch = AIMORA.PowerFlowStudy.Cable(fields["id"],fields["from"],fields["to"],number("length_m")/1000,
        number("r"),number("x"),temperature,circuits,number("rating"),fields["state"]=="Closed",:series_only)
    revision = bytes2hex(sha256(JSON3.write([fields[key] for (key,_,_) in _CABLE_DRAFT_FIELDS])))
    receipt = AIMORA.PhysicalParameters.branch_receipt(branch,revision;source="manual.cable",
        base_mva=number("base"),kv_ll=number("voltage"),frequency_hz=number("frequency"))
    return Dict{String,Any}("source"=>receipt.source,"method"=>receipt.method,
        "signature"=>receipt.signature,"outputs"=>_series_rows(receipt))
end
