# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

_feeder_error(message) = throw(ServiceError("STUDY_REJECTED",message))

# Project canonicalizes integer properties to BigInt. Bool compares equal to 0 or 1.
_feeder_integer(value, expected) = value isa BigInt && value == expected

function _feeder_quantity(item, path, unit, registry, reference)
    p = AIMORAProject
    expected = unit == "Cel" ? p.OrientationAbsoluteTemperature : p.OrientationScalar
    item isa p.PhysicalValue{p.ScalarQuantity} && isnothing(item.uncertainty) &&
        isnothing(item.quantity.base) && item.quantity.orientation == expected &&
        item.quantity.unit == p.UnitId(unit) && item.quantity.value isa p.ExactDecimal &&
        p.lookup_unit(registry,p.UnitId(unit)) == p.lookup_unit(reference,p.UnitId(unit)) ||
        _feeder_error("Supply $path in $unit with the declared basis.")
    value = tryparse(Float64,string(item.quantity.value))
    !isnothing(value) && isfinite(value) || _feeder_error("$path exceeds the supported range.")
    return value
end

function _feeder_model(project,asset)
    if asset.asset_type in _TRANSFORMER_TYPES
        model = _transformer_model(asset)
        _check_transformer_associations(asset.common,model)
        _check_equipment_ports(project,asset,model)
        props = Dict(string(item.path)=>item.value for item in asset.common)
        _validate_transformer_fields(model,keys(props))
        _check_measurements(model,props)
        return model
    end
    options = _fixed_port_models(asset)
    isempty(options) && _feeder_error("Unsupported equipment $(asset.identity.id.value).")
    model,bound = _fixed_port_model(project,asset,options)
    bound || _feeder_error("Bind $(asset.identity.id.value) to a versioned equipment model.")
    return model
end

"""Read one balanced operating point from physical graph connections and versioned equipment."""
function _balanced_case(project,scenario,revision; refreshing=nothing)
    p, flow = AIMORAProject,AIMORA.PowerFlowStudy
    scenario in ("Base","Peak") || _feeder_error("Choose Base or Peak.")
    reference = p.balanced_feeder_units()
    domain = p.electrical_ac_domain()
    abc = p.CarrierIdentity(domain,p.ProjectId("carrier.three_phase"))
    graph = project.graphs
    isempty(graph.signal_connections) && isempty(graph.workflow_dependencies) ||
        _feeder_error("Control and workflow connections are unsupported for balanced feeders.")
    buses,grids,loads,branches = flow.Bus[],flow.Grid[],flow.Load[],flow.Branch[]
    voltage = Dict{String,Float64}()
    for node in graph.nodes
        name = node.identity.id.value
        node.domain == domain && length(node.carriers) == 1 && only(node.carriers) == abc ||
            _feeder_error("Check the ABC carrier on $name.")
        kv = _feeder_quantity(node.nominal_level,name,"kV",project.units,reference)
        voltage[name] = kv
        push!(buses,flow.Bus(name,kv))
    end
    connected = Dict{String,String}()
    for connection in graph.physical_connections
        id = connection.port.value
        !haskey(connected,id) && length(connection.mappings) == 1 &&
            only(connection.mappings) == p.CarrierMapping(abc,abc) &&
            haskey(voltage,connection.node.value) ||
            _feeder_error("Resolve duplicate or incompatible connections on $id.")
        connected[id] = connection.node.value
    end
    used = Set{String}()
    frequency = base = nothing
    for asset in project.asset_library.assets
        id = asset.identity.id.value
        isempty(asset.overrides) || _feeder_error("Resolve overrides on $id before running.")
        model = _feeder_model(project,asset)
        type = model["id"]
        props = Dict(string(item.path)=>item.value for item in asset.common)
        consumed = Set{String}()
        function require(key)
            push!(consumed,key)
            return get(() -> _feeder_error("Supply $id $key."),props,key)
        end
        number(key,unit) = _feeder_quantity(require(key),"$id $key",unit,project.units,reference)
        function bus(role)
            port = id * "." * role
            require("terminal.$role.phases") == "ABC" || _feeder_error("Check ABC phases on $port.")
            push!(used,port)
            return get(() -> _feeder_error("Connect $port before running."),connected,port)
        end
        type in ("load.static","cable.length","transformer.two_winding_tests") || isempty(asset.realizations) ||
            _feeder_error("Unsupported study realization on $id.")
        if type == "supply.nominal_grid"
            isempty(grids) || _feeder_error("This feeder requires one fixed slack supply.")
            at = bus("terminal")
            number("nameplate.voltage","kV") == voltage[at] || _feeder_error("Check $id line voltage.")
            require("flow.sequence") == "ABC" && _feeder_integer(require("flow.angle_degrees"),0) ||
                _feeder_error("Use an ABC positive-sequence supply with a zero-degree reference.")
            frequency,base = number("nameplate.frequency","Hz"),number("flow.base","MVA")
            push!(grids,flow.Grid(id,at,number("flow.voltage_ratio","1"),0.0))
        elseif type == "load.static"
            length(asset.realizations) == 1 || _feeder_error("Supply Base and Peak demand for $id.")
            demand = p.balanced_load_demand(project,asset.identity.id,scenario)
            p.balanced_load_demand(project,asset.identity.id,scenario == "Base" ? "Peak" : "Base")
            push!(loads,flow.Load(id,bus("supply"),parse(Float64,string(demand.p_kw)),
                parse(Float64,string(demand.q_kvar))))
        elseif type in ("breaker.rated_open","breaker.rated_closed")
            a,b = bus("incoming"),bus("outgoing")
            voltage[a] == voltage[b] == number("nameplate.voltage","kV") ||
                _feeder_error("Check $id breaker and bus line voltage.")
            push!(branches,flow.Breaker(id,a,b,number("nameplate.current","A"),
                get(model,"contact_state","open") == "closed"))
        elseif type == "cable.length"
            a,b = bus("from"),bus("to")
            voltage[a] == voltage[b] == number("flow.voltage","kV") ||
                _feeder_error("Check $id cable and bus line voltage.")
            require("flow.model") == "series_only" && _feeder_integer(require("flow.circuits"),1) ||
                _feeder_error("Declare a single series-only circuit for $id.")
            # A fixed-R circuit declares switching independently of its resistance basis.
            closed = if haskey(props,"flow.resistance_basis") || haskey(props,"flow.closed")
                state = require("flow.closed")
                state isa Bool || _feeder_error("Declare the cable state as open or closed on $id.")
                state
            else
                # Original industrial series links have no switching element on the cable.
                true
            end
            temperature = if haskey(props,"flow.resistance_basis")
                require("flow.resistance_basis") == "fixed_unknown_temperature" &&
                    !haskey(props,"flow.temperature") ||
                    _feeder_error("Choose a supplied fixed resistance or a known operating temperature for $id.")
                nothing
            else
                number("flow.temperature","Cel")
            end
            push!(branches,flow.Cable(id,a,b,number("electrical.length","m") / 1000,
                number("flow.resistance","ohm/km"),number("flow.reactance","ohm/km"),
                temperature,1,number("flow.ampacity","A"),closed,:series_only))
        elseif type == "transformer.two_winding_tests"
            any(k -> startswith(k,"nameplate.tap_") || occursin(r"^nameplate\.(primary|secondary)\.(tap_|ground)",k),
                keys(props)) && _feeder_error("Resolve tap or grounding data on $id. Only a fixed nominal Yy0 link is supported.")
            for (key,expected) in (("primary.connection","Y"),("secondary.connection","Y"),
                    ("secondary.displacement",0),("test.primary_tap",0),("test.secondary_tap",0),
                    ("test.pair","primary-secondary"),("test.reactance_sign","inductive"))
                value = require("nameplate." * key)
                valid = expected isa Integer ? _feeder_integer(value,expected) : value == expected
                valid || _feeder_error("Check $id $key for nominal Yy0.")
            end
            require("flow.tap_side") == "primary" && require("flow.model") == "series_only" ||
                _feeder_error("Declare the series-only model and primary tap for $id.")
            rating = number("nameplate.primary.rating","MVA")
            rating == number("nameplate.secondary.rating","MVA") ||
                _feeder_error("Check the two winding ratings on $id.")
            push!(branches,flow.Transformer(id,bus("primary"),bus("secondary"),
                number("nameplate.primary.voltage","kV"),number("nameplate.secondary.voltage","kV"),
                rating,:Yy0,0.0,:primary,number("flow.tap_ratio","1"),
                number("nameplate.test.reference","MVA"),number("nameplate.test.temperature","Cel"),
                number("nameplate.test.impedance","1"),number("nameplate.test.load_loss","W") / 1000,
                :series_only))
        else
            _feeder_error("No balanced feeder adapter for $id ($type).")
        end
        for key in keys(props)
            startswith(key,"flow.") && !(key in consumed) &&
                _feeder_error("Unsupported study input $id $key.")
        end
    end
    used == Set(keys(connected)) == Set(port.identity.id.value for port in graph.ports) ||
        _feeder_error("Resolve unused or unidentified feeder terminals.")
    length(grids) == 1 && !isempty(loads) || _feeder_error("Provide a grid and a connected PQ load.")
    for asset in project.asset_library.assets
        asset.asset_type in _TRANSFORMER_TYPES || continue
        for path in ("nameplate.frequency","nameplate.test.frequency")
            matches = [item.value for item in asset.common if string(item.path) == path]
            length(matches) == 1 || _feeder_error("Supply one $(asset.identity.id.value) $path.")
            prop = only(matches)
            _feeder_quantity(prop,path,"Hz",project.units,reference) == frequency ||
                _feeder_error("Check $(asset.identity.id.value) $path against the grid.")
        end
    end
    case = flow.BalancedCase(revision * "/" * scenario,frequency,base,:ABC,buses,grids,loads,branches)
    for branch in branches
        branch isa flow.Breaker && continue
        owner = p.ProjectId(branch.id)
        record = p._series_record(p.canonical_asset(project,owner))
        isnothing(record) && continue
        refreshing == branch.id && continue
        _series_current(project,case,owner,record) ||
            _feeder_error("Recalculate $(branch.id) after changing its series inputs.")
    end
    return case
end

function _is_balanced_feeder(project)
    return any(asset -> any(r -> r.model == AIMORAProject._PQ_MODEL,asset.realizations) ||
        any(p -> string(p.path) == "flow.sequence",asset.common),project.asset_library.assets)
end

_feeder_reasons(issues) = join((d.id * " · " * string(d.code) * " · " * d.message for d in issues),"\n")

function _feeder_reasons(issues,case)
    missing = Set(d.id for d in issues if d.code === :unsupplied_bus)
    loads = sort!([l.id for l in case.loads if l.bus in missing])
    reasons = _feeder_reasons(issues)
    isempty(loads) && return reasons
    return "Unsupplied loads: $(join(loads, ", ")). Restore the supply path before running.\n" * reasons
end

function _feeder_description(project)
    result = Dict{String,Any}()
    for scenario in AIMORAProject._BALANCED_CASES
        try
            case = _balanced_case(project,scenario,"readiness")
            issues = AIMORA.PowerFlowStudy.validate_case(case)
            loads = map(case.loads) do l
                demand = AIMORAProject.balanced_load_demand(project,AIMORAProject.ProjectId(l.id),scenario)
                Dict("id"=>l.id,"p_kw"=>l.p_kw,"q_kvar"=>l.q_kvar,
                    "p_text"=>_engineering_decimal_text(demand.p_kw),
                    "q_text"=>_engineering_decimal_text(demand.q_kvar))
            end
            result[scenario] = Dict("valid"=>isempty(issues),"loads"=>loads,"nominal_load_preview"=>true,
                "reason"=>_feeder_reasons(issues,case))
        catch err
            err isa Union{ServiceError,AIMORAProject.SemanticValidationError} || rethrow()
            result[scenario] = Dict("valid"=>false,"reason"=>err.message,"loads"=>Any[])
        end
    end
    return result
end

function _switchable_links(project)
    links = Dict{String,Bool}()
    for a in project.asset_library.assets
        state = [x.value for x in a.common if string(x.path)=="flow.closed"]
        length(state)==1 && only(state) isa Bool || continue
        any(x->string(x.path)=="model.id" && x.value=="cable.length",a.common) || continue
        links[a.identity.id.value] = only(state)
    end
    return links
end

# The action identifies the user transaction. The model retains its original source.
_feeder_input(action, description) = AIMORAProject.ProvenanceSource(
    AIMORAProject.ProjectId(action.value * ".input"), "User-entered $description",
    _project_owner_licence())

function _switch_link(session,action,request)
    p = AIMORAProject
    session.inline_updates && length(request["semantic_ids"])==1 && isempty(request["points"]) ||
        _feeder_error("Select one writable cable with a declared switching state.")
    attrs = request["attributes"]
    Set(keys(attrs))==Set(["closed"]) && attrs["closed"] isa Bool ||
        _feeder_error("Specify the cable state as open or closed.")
    project = session.revision.project
    id = only(request["semantic_ids"])
    owner = p.ProjectId(id)
    current = get(_switchable_links(project),id,nothing)
    isnothing(current) && _feeder_error("Select a cable with an explicit contact state.")
    _balanced_case(project,"Base",drafting_revision(session);refreshing=id)
    current==attrs["closed"] && return nothing
    commands = p.ProjectCommand[]
    record = p._series_record(p.canonical_asset(project,owner))
    if !isnothing(record)
        push!(commands,p._semantic_sld_command(action,1,"invalidate",p.RemoveStudyRealizationPatch(owner,record.id)))
    end
    property = p.AssetProperty(p.FieldPath("flow.closed"),attrs["closed"],
        _feeder_input(action,"cable contact state"))
    push!(commands,p._semantic_sld_command(action,length(commands)+1,"switch",p.SetAssetCommonPropertyPatch(owner,property)))
    return p._semantic_sld_plan(project,commands;physical_topology_changed=false)
end

function _feeder_demand_edit(session,action,request)
    p = AIMORAProject
    session.inline_updates && length(request["semantic_ids"]) == 1 && isempty(request["points"]) ||
        _feeder_error("Select one editable feeder load.")
    attrs = request["attributes"]
    text(key) = _required_string(attrs,key;maximum_bytes=64)
    owner = p.ProjectId(only(request["semantic_ids"]))
    if _is_conductor_feeder(session.revision.project)
        connection = if Set(keys(attrs)) == Set(("scenario","p_w","q_var","phase","return_conductor"))
            _validated_conductors(session.revision.project,text("scenario"),drafting_revision(session))
            (String(text("phase")),String(text("return_conductor")))
        elseif Set(keys(attrs)) == Set(("scenario","p_w","q_var"))
            nothing
        else
            _feeder_error("Supply one leg demand in W and var and both conductors when reconnecting.")
        end
        return p.plan_conductor_demand(session.revision.project,action,owner,text("scenario"),
            p.parse_exact_decimal(text("p_w")),p.parse_exact_decimal(text("q_var")),
            _feeder_input(action,isnothing(connection) ? "conductor demand" : "conductor settings");
            connection)
    end
    reviewed = Set(keys(attrs)) == Set(("scenario","p_kw","q_kvar","baseline","reviewed"))
    reviewed || Set(keys(attrs)) == Set(("scenario","p_kw","q_kvar")) ||
        _feeder_error("Supply one scenario with both kW and kvar.")
    scenario = text("scenario")
    active,reactive = p.parse_exact_decimal(text("p_kw")),p.parse_exact_decimal(text("q_kvar"))
    if reviewed
        current = _load_calculation(session,owner.value,scenario,active,reactive)
        all(k -> current[k] == text(k), ("baseline","reviewed")) ||
            throw(ServiceError("REVISION_CONFLICT","Review the changed load calculation again."))
    end
    return p.plan_balanced_demand(session.revision.project,action,owner,scenario,
        active,reactive,_feeder_input(action,"balanced demand"))
end

function _feeder_result(case,result)
    flow = AIMORA.PowerFlowStudy
    result isa AIMORA.SolverUnavailableResult &&
        throw(ServiceError("STUDY_UNAVAILABLE","Activate a solver supporting balanced radial power flow."))
    result isa flow.OperatingPointResult && result.revision == case.revision &&
        result.signature == flow.signature(case) || _feeder_error("Operating point does not match the selected inputs.")
    result.status === :converged || _feeder_error(string(result.status) * " · " *
        _feeder_reasons(result.diagnostics))
    isdefined(flow,:current_result) && applicable(flow.current_result,case,result) &&
        flow.current_result(case,result) ||
        _feeder_error("Cannot verify the operating point. Check Engine compatibility and rerun the study.")
    !isnothing(result.mismatch_pu) && isfinite(result.mismatch_pu) ||
        _feeder_error("Missing or nonfinite power mismatch.")
    function verify_ids(rows,expected)
        length(rows) == length(expected) && Set(r.id for r in rows) == Set(expected) ||
            _feeder_error("Operating point has missing, duplicated or unknown identities.")
    end
    terminal_bus = Dict(g.id * ".terminal" => g.bus for g in case.grids)
    for l in case.loads
        terminal_bus[l.id * ".supply"] = l.bus
    end
    ends = Dict{String,Tuple{String,String}}()
    for b in case.branches
        left,right = flow.roles(b)
        a,z = b.id * "." * left,b.id * "." * right
        terminal_bus[a],terminal_bus[z] = b.from,b.to
        ends[b.id] = (a,z)
    end
    verify_ids(result.buses,[b.id for b in case.buses])
    verify_ids(result.terminals,keys(terminal_bus))
    verify_ids(result.branches,keys(ends))
    all(t -> terminal_bus[t.id] == t.bus && all(isfinite,(t.current_a,t.p_kw,t.q_kvar)) &&
        t.current_a >= 0,result.terminals) || _feeder_error("Check terminal bus assignments and power values.")
    all(b -> ends[b.id] == (b.from_port,b.to_port) && b.closed &&
        all(isfinite,(b.p_loss_kw,b.q_loss_kvar,b.loading_percent)),result.branches) ||
        _feeder_error("Check equipment end roles, loading and losses.")
    all(b -> b.island == only(case.grids).id && isfinite(b.voltage_kv) &&
        b.voltage_kv > 0 && isfinite(b.angle_deg),result.buses) ||
        _feeder_error("Check the supply island and bus voltages.")
    rows(records) = [Dict(string(k)=>getfield(r,k) for k in fieldnames(typeof(r))) for r in records]
    ratings = Dict{String,Any}()
    for branch in case.branches
        row = only(x for x in result.branches if x.id==branch.id)
        rating = branch isa flow.Transformer ? string(branch.rating_mva," MVA") :
            branch isa flow.Cable ? string(branch.ampacity_a," A") : string(branch.rating_a," A")
        ratings[branch.id] = Dict("rating"=>rating,"status"=>row.loading_percent>100 ? "Overload" : "Within rating")
    end
    return Dict{String,Any}("ratings"=>ratings,"signature"=>result.signature,"status"=>"converged",
        "iterations"=>result.iterations,"mismatch_pu"=>result.mismatch_pu,
        "buses"=>rows(result.buses),"branches"=>rows(result.branches),"terminals"=>rows(result.terminals))
end

function _run_balanced_feeder(session,parameters,revision)
    all(key -> key in ("project_id","base_revision","scenario"),keys(parameters)) ||
        _feeder_error("This feeder supports balanced radial power flow only. Supply the project, revision and scenario without extra study options.")
    scenario = _required_string(parameters,"scenario";maximum_bytes=16)
    case = _balanced_case(session.revision.project,scenario,revision)
    issues = AIMORA.PowerFlowStudy.validate_case(case)
    isempty(issues) || _feeder_error(_feeder_reasons(issues,case))
    _activate_drafting_study_backend!()
    point = Base.invokelatest(AIMORA.PowerFlowStudy.run_power_flow,case)
    revision == drafting_revision(session) ||
        throw(ServiceError("REVISION_CONFLICT","The feeder changed during the study."))
    current = _balanced_case(session.revision.project,scenario,drafting_revision(session))
    response = _feeder_result(current,point)
    response["cable_phasors"] = _cable_phasors(current,point)
    response["terminal_owners"] = Dict(port.identity.id.value=>port.owner.value
        for port in session.revision.project.graphs.ports)
    response["scenario"] = scenario
    response["revision"] = revision
    presentation = _feeder_display(current,point,scenario,revision)
    response["drawing_scene"] = _drafting_scene(session.revision.project,session.view,session.limits;
        feeder=presentation,conventions=session.symbol_conventions)
    _bounded_drafting_response(session,response)
    session.feeder_display = presentation
    return response
end

function _feeder_display(case,point,scenario,revision)
    buses = Dict(b.id=>b for b in point.buses)
    ports = Dict(t.id=>t for t in point.terminals)
    captions = Dict{String,String}()
    fmt(x) = string(round(x;digits=2))
    function operating(id)
        t = ports[id]
        v = buses[t.bus].voltage_kv
        volts = v < 1 ? fmt(1000*v) * " V" : fmt(v) * " kV"
        return "$volts  $(fmt(t.current_a)) A\n$(fmt(t.p_kw)) kW  $(fmt(t.q_kvar)) kvar"
    end
    for g in case.grids
        captions[g.id] = operating(g.id * ".terminal")
    end
    for l in case.loads
        captions[l.id] = operating(l.id * ".supply")
    end
    receiving = Dict{String,Tuple{String,String}}()
    for branch in point.branches
        summary = "\n$(fmt(branch.loading_percent))%   Loss $(fmt(branch.p_loss_kw)) kW"
        branch.loading_percent > 100 && (summary *= "  OVERLOAD")
        captions[branch.id] = "From  " * operating(branch.from_port) * summary
        receiving[branch.to_port] = (branch.id,"To  " * operating(branch.to_port) * summary)
    end
    return FeederDisplay(revision,scenario,point.signature,captions,receiving)
end
