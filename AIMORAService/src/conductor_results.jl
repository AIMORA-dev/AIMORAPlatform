# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

const _Flow = AIMORA.PowerFlowStudy

function _require_conductor_api()
    for name in (:ConductorTree,:FourWireResult,:FourWireSpan,:ConductorLoad,:NeutralGround,
                 :ConductorRating,:LegBase,:conductor_loading,:current_loading,:current_result,
                 :voltage_unbalance,:current_unbalance,:RegulatedTree,:TapControlCase,
                 :TapControlResult,:settled_feeder,:TerminalNetwork)
        isdefined(_Flow,name) ||
            _feeder_error("Install the compatible phase-domain Engine. Missing $name.")
    end
end

function _conductor_fidelity(case)
    _require_conductor_api()
    case isa _Flow.TerminalNetwork && return :terminal_network
    case isa _Flow.ConductorTree && return :conductor_tree
    if case isa _Flow.TapControlCase
        case.feeder.feeder isa _Flow.ConductorTree ||
            _feeder_error("Tap reporting requires a conductor tree with constant-power loads.")
        return :tap_control
    end
    _feeder_error("Unsupported conductor study. Check the selected feeder model.")
end

function _solve_conductors(case, parameters)
    fidelity = _conductor_fidelity(case)
    scenario = get(parameters,"scenario",nothing)
    revision = get(parameters,"base_revision",nothing)
    input = case isa _Flow.TapControlCase ? case.feeder.feeder : case
    revision isa AbstractString && !isempty(revision) && scenario in ("Base","Peak") &&
        input.revision == revision * "/" * scenario ||
        _feeder_error("Select the active project revision and scenario.")
    all(k -> k in ("project_id","base_revision","scenario","study","representation","fidelity"),
        keys(parameters)) && get(parameters,"study",nothing) == "unbalanced_power_flow" &&
        get(parameters,"representation",nothing) == "phase_domain" &&
        get(parameters,"fidelity",nothing) == string(fidelity) ||
        _feeder_error("Select unbalanced phase-domain power flow with $fidelity.")
    _activate_drafting_study_backend!()
    any(c -> c.id === :unbalanced_power_flow && c.representation === :phase_domain &&
        c.fidelity === fidelity && c.version == v"0.1.0",
        Base.invokelatest(AIMORA.solver_capabilities)) ||
        throw(ServiceError("STUDY_UNAVAILABLE","Activate a phase-domain backend supporting $fidelity 0.1.0."))
    return Base.invokelatest(_Flow.run_power_flow,case)
end

function _conductor_report(case,result,ratings,bases)
    controlled = _conductor_fidelity(case) === :tap_control
    expected = controlled ? _Flow.TapControlResult : _Flow.FourWireResult
    result isa expected || _feeder_error("Missing or incompatible conductor result.")
    result.status === :converged || _feeder_error(string(result.status," · ",_feeder_reasons(result.diagnostics)))
    _Flow.current_result(case,result) || _feeder_error("The conductor result has changed. Run again.")
    fixed = controlled ? _Flow.settled_feeder(case,result) : case
    point = controlled ? result.point : result
    !isnothing(point.mismatch_a) && isfinite(point.mismatch_a) &&
        !isnothing(point.loss_va) && isfinite(point.loss_va) ||
        _feeder_error("Missing or invalid conductor losses or current mismatch.")
    if fixed isa _Flow.TerminalNetwork
        isempty(ratings) && isempty(bases) ||
            _feeder_error("Span ratings and voltage bases do not apply to a terminal network.")
        return point,nothing
    end
    report = try
        _Flow.conductor_loading(fixed,point,ratings,bases)
    catch e
        e isa ArgumentError || rethrow()
        _feeder_error(e.msg)
    end
    _Flow.current_loading(fixed,point,ratings,bases,report) ||
        _feeder_error("The conductor loading report has changed. Run again.")
    return point,report
end

function _terminal_bindings(fixed)
    regulated = fixed isa _Flow.RegulatedTree
    tree = regulated ? fixed.feeder : fixed
    expected = Dict{Tuple{String,Symbol},String}()
    function bind(id,bus,wire)
        haskey(expected,(id,wire)) && _feeder_error("Ambiguous terminal $id on $wire.")
        expected[(id,wire)] = bus
    end
    for wire in keys(tree.source_v)
        bind(tree.grid_id * ".terminal",tree.source_bus,wire)
    end
    earth = Set{String}()
    for leg in tree.loads
        for wire in (leg.phase,leg.return_conductor)
            bind(leg.id * ".supply",leg.bus,wire)
            wire === :earth && push!(earth,leg.bus)
        end
    end
    if tree isa _Flow.TerminalNetwork
        for device in tree.elements, (i,(bus,wire)) in pairs(device.pins)
            bind(string(device.id,".",i),bus,wire)
            wire === :earth && push!(earth,bus)
        end
        for bus in earth
            bind(tree.grid_id * ".earth." * bus,bus,:earth)
        end
    else
        for ground in tree.grounds
            bind(ground.id * ".terminal",ground.bus,:N)
        end
        for span in tree.spans
            from = span.from_bus
            if regulated
                for bank in fixed.regulators
                    bank.span == span.line.id || continue
                    for wire in span.line.order
                        bind(bank.id * ".from",from,wire)
                        bind(bank.id * ".to",bank.output_bus,wire)
                    end
                    from = bank.output_bus
                end
            end
            for wire in span.line.order
                bind(string(span.line.id,".from"),from,wire)
                bind(string(span.line.id,".to"),span.to_bus,wire)
            end
        end
    end
    return expected
end

function _conductor_rows(fixed,point,report)
    limits = Dict{Tuple{String,Symbol},Tuple{Union{Nothing,Float64},Union{Nothing,Float64}}}()
    for c in (isnothing(report) ? () : report.conductors)
        limits[(c.from.id,c.conductor)] = (c.ampacity_a,c.from_percent)
        limits[(c.to.id,c.conductor)] = (c.ampacity_a,c.to_percent)
    end
    rows = Dict{String,Any}[]
    expected = _terminal_bindings(fixed)
    for t in point.terminals
        key = (t.id,t.conductor)
        pop!(expected,key,nothing) == t.bus ||
            _feeder_error("Duplicate, unexpected or misconnected terminal $(t.id) on $(t.conductor).")
        all(isfinite,(t.voltage_v,t.current_a,t.power_va)) ||
            _feeder_error("Invalid phasors at $(t.id) on $(t.conductor).")
        rating,loading = get(limits,key,(nothing,nothing))
        push!(rows,Dict{String,Any}("id"=>t.id,"conductor"=>string(t.conductor),"bus"=>t.bus,
            "voltage_real_v"=>real(t.voltage_v),"voltage_imag_v"=>imag(t.voltage_v),
            "current_real_a"=>real(t.current_a),"current_imag_a"=>imag(t.current_a),
            "p_w"=>real(t.power_va),"q_var"=>imag(t.power_va),
            "ampacity_a"=>rating,"loading_percent"=>loading))
    end
    isempty(expected) || _feeder_error("Missing conductor terminals.")
    return rows
end

function _unbalance_rows(fixed,point)
    isdefined(_Flow,:voltage_unbalance) && isdefined(_Flow,:current_unbalance) ||
        _feeder_error("A compatible voltage unbalance report is required.")
    rows = try
        _Flow.voltage_unbalance(fixed,point)
    catch e
        e isa ArgumentError || rethrow()
        _feeder_error(e.msg)
    end
    _Flow.current_unbalance(fixed,point,rows) ||
        _feeder_error("Voltage unbalance no longer matches the operating point.")
    component(f,z) = isnothing(z) ? nothing : f(z)
    return [(bus=r.bus,phase_order=string.(r.phase_order),status=string(r.status),
        positive_real_v=component(real,r.positive_v),positive_imag_v=component(imag,r.positive_v),
        negative_real_v=component(real,r.negative_v),negative_imag_v=component(imag,r.negative_v),
        vuf_percent=r.vuf_percent,result_digest=r.result_digest) for r in rows]
end

function _conductor_response(case,result,ratings,bases,revision,scenario)
    point,loading = _conductor_report(case,result,ratings,bases)
    point.revision == revision * "/" * scenario ||
        throw(ServiceError("REVISION_CONFLICT","The active feeder changed during the study."))
    controlled = case isa _Flow.TapControlCase
    fixed = controlled ? _Flow.settled_feeder(case,result) : case
    limit = isnothing(loading) ? nothing : loading.limiting
    return Dict{String,Any}(
        "revision"=>revision,"scenario"=>scenario,"signature"=>result.signature,
        "study"=>"unbalanced_power_flow","representation"=>"phase_domain",
        "fidelity"=>string(_conductor_fidelity(case)),"status"=>"converged",
        "iterations"=>point.iterations,"mismatch_a"=>point.mismatch_a,
        "loss_w"=>real(point.loss_va),"loss_var"=>imag(point.loss_va),
        "terminals"=>_conductor_rows(fixed,point,loading),
        "unbalance"=>_unbalance_rows(fixed,point),
        "ratings_complete"=>!isnothing(loading) && loading.ratings_complete,
        "bases_complete"=>!isnothing(loading) && loading.bases_complete,
        "maximum_percent"=>isnothing(loading) ? nothing : loading.maximum_percent,
        "limiting"=>isnothing(limit) ? nothing : (id=limit.id,conductor=string(limit.conductor)),
        "spans"=>isnothing(loading) ? nothing : [(span=string(s.span),from_w=real(s.from_va),from_var=imag(s.from_va),
            to_w=real(s.to_va),to_var=imag(s.to_va),reverse=s.reverse_delivery) for s in loading.spans],
        "legs"=>isnothing(loading) ? nothing : [(span=string(l.span),phase=string(l.phase),return_conductor=string(l.return_conductor),
            from_v=abs(l.from_v),to_v=abs(l.to_v),drop_real_v=real(l.drop_v),
            drop_imag_v=imag(l.drop_v),magnitude_drop_v=l.magnitude_drop_v,
            nominal_v=l.nominal_v,drop_percent=l.drop_percent) for l in loading.legs],
        "control_steps"=>controlled ? [(positions=copy(s.positions),sensed_v=copy(s.sensed_v),
            move=s.move) for s in result.steps] : nothing)
end
