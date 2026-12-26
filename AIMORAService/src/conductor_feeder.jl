# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

const _WIRE_NAMES = (:A,:B,:C,:N)
const _WIRE_ASSETS = (:grid,:overhead,:leg)
_is_conductor_feeder(project) = any(a -> !isnothing(AIMORAProject.terminal_kind(a)) || any(k -> a.asset_type ==
    AIMORAProject.conductor_asset_type(k),_WIRE_ASSETS),project.asset_library.assets)

function _conductor_inputs(asset,kind)
    p = AIMORAProject
    id = asset.identity.id.value
    isempty(asset.overrides) && isempty(asset.common) && length(asset.realizations) == 1 ||
        _feeder_error("Resolve overrides or incompatible inputs on $id.")
    model = only(asset.realizations)
    model.model == p.conductor_model(kind) && model.id.value == id * ".phasor" &&
        model.representation == p.StaticPhasor && model.fidelity == p.AverageValue &&
        model.availability == p.ModelExecutable && isempty(model.derived_parameters) &&
        isempty(model.validity) || _feeder_error("Check the phase-domain model on $id.")
    inputs = Dict(string(field.path)=>field.value for field in model.parameters)
    length(inputs) == length(model.parameters) || _feeder_error("Duplicate field on $id.")
    return inputs
end

function _conductor_connections(graph)
    p = AIMORAProject
    ac = p.electrical_ac_domain()
    wires = Dict(p.CarrierIdentity(ac,p.ProjectId("carrier.$k"))=>k for k in _WIRE_NAMES)
    isempty(graph.signal_connections) && isempty(graph.workflow_dependencies) ||
        _feeder_error("Remove external control and workflow links for this feeder.")
    nodes = Set{String}()
    for node in graph.nodes
        id = node.identity.id.value
        node.domain == ac && allunique(node.carriers) && Set(node.carriers) == keys(wires) && !(id in nodes) ||
            _feeder_error("Require one ABCN bus for $id.")
        push!(nodes,id)
    end
    ports = Dict(port.identity.id.value=>port for port in graph.ports)
    length(ports) == length(graph.ports) || _feeder_error("Duplicate conductor port.")
    connected = Dict{String,Tuple{String,String,Set{Symbol}}}()
    for c in graph.physical_connections
        id = c.port.value
        port = get(ports,id,nothing)
        !isnothing(port) && port.domain == ac && allunique(port.carriers) && !haskey(connected,id) && c.node.value in nodes &&
            all(m -> m.port_carrier == m.node_carrier && haskey(wires,m.port_carrier),c.mappings) &&
            Set(m.port_carrier for m in c.mappings) == Set(port.carriers) &&
            length(c.mappings) == length(port.carriers) ||
            _feeder_error("Resolve missing, duplicate or transposed carrier mappings on $id.")
        connected[id] = (port.owner.value,c.node.value,Set(wires[k] for k in port.carriers))
    end
    keys(ports) == keys(connected) && Set(v[2] for v in values(connected)) == nodes ||
        _feeder_error("Connect every port and bus before solving.")
    return connected
end

function _conductor_case(project,scenario,revision)
    _require_conductor_api()
    scenario in ("Base","Peak") || _feeder_error("Choose Base or Peak.")
    p = AIMORAProject
    any(a -> !isnothing(p.terminal_kind(a)),project.asset_library.assets) &&
        return _terminal_case(project,scenario,revision)
    reference = p.conductor_feeder_units()
    connected = _conductor_connections(project.graphs)
    assets = project.asset_library.assets
    allunique(a.identity.id for a in assets) || _feeder_error("Resolve duplicate conductor assets.")
    grids = [a for a in assets if a.asset_type == p.conductor_asset_type(:grid)]
    length(grids) == 1 || _feeder_error("Supply exactly one ABCN source.")
    grid = only(grids)
    grid_id = grid.identity.id.value
    source = Dict{Symbol,ComplexF64}()
    source_bus = ""
    hz = 0.0
    ratings,bases = _Flow.ConductorRating[],_Flow.LegBase[]
    spans,loads = _Flow.FourWireSpan[],_Flow.ConductorLoad[]
    for asset in Iterators.flatten(((grid,), (a for a in assets if a.identity.id != grid.identity.id)))
        id = asset.identity.id.value
        index = findfirst(k -> asset.asset_type == p.conductor_asset_type(k),_WIRE_ASSETS)
        isnothing(index) && _feeder_error("Unsupported conductor asset $id.")
        kind = _WIRE_ASSETS[index]
        inputs = _conductor_inputs(asset,kind)
        field(path) = haskey(inputs,path) ? pop!(inputs,path) : _feeder_error("Missing $id $path.")
        quantity(path,unit) = _feeder_quantity(field(path),path,unit,project.units,reference)
        function bus(role,expected)
            port = "$id.$role"
            owner,node,carriers = haskey(connected,port) ? pop!(connected,port) : _feeder_error("Connect $port.")
            id == owner && Set(expected) == carriers || _feeder_error("Check conductor roles on $port.")
            return node
        end
        if kind === :grid
            source_bus = bus("terminal",_WIRE_NAMES)
            hz = quantity("frequency","Hz")
            field("neutral") == "solid" || _feeder_error("Provide a solid source neutral.")
            for k in _WIRE_NAMES
                source[k] = complex(quantity("source.$k.real","V"),quantity("source.$k.imag","V"))
            end
        elseif kind === :leg
            key(name) = only(k for k in _WIRE_NAMES if string(k) == name)
            first,second = field("phase"),field("return")
            first in ("A","B","C") && second in ("A","B","C","N") && first != second ||
                _feeder_error("Choose two distinct local conductors on $id.")
            pair = (key(first),key(second))
            values = [(quantity("$s.active","W"),quantity("$s.reactive","var")) for s in ("base","peak")]
            push!(loads,_Flow.ConductorLoad(id,bus("supply",pair),pair...,values[scenario=="Base" ? 1 : 2]...))
        else
            field("neutral") == "isolated" && field("shunt") == "zero_conductance" ||
                _feeder_error("Declare isolated receiving N and zero shunt conductance on $id.")
            order = collect(_WIRE_NAMES)
            line = AIMORA.LineParameters
            wires = [line.overhead_wire(i;name=string(k),
                resistance_ohm_m=quantity("wire.$k.resistance","ohm/m"),
                gmr_m=quantity("wire.$k.gmr","m"),diameter_m=quantity("wire.$k.diameter","m"),
                x_m=quantity("wire.$k.x","m"),height_m=quantity("wire.$k.height","m"))
                for (i,k) in enumerate(order)]
            span_id = Symbol(id)
            primitive_line = line.overhead_primitive(span_id,order,wires,quantity("length","m"),
                hz,quantity("soil","ohm*m"),zeros(4,4);source="Project $id at $revision")
            push!(spans,_Flow.FourWireSpan(bus("from",order),bus("to",order),primitive_line,:isolated))
            for k in order
                path = "wire.$k.rating"
                haskey(inputs,path) && push!(ratings,_Flow.ConductorRating(span_id,k,quantity(path,"A")))
            end
            for (a,b) in ((:A,:N),(:B,:N),(:C,:N),(:A,:B),(:B,:C),(:C,:A))
                path = "base.$a.$b"
                haskey(inputs,path) && push!(bases,_Flow.LegBase(span_id,a,b,quantity(path,"V")))
            end
        end
        isempty(inputs) || _feeder_error("Check unsupported inputs on $id.")
    end
    isempty(connected) && !isempty(spans) || _feeder_error("Check unused ports and missing spans.")
    tree = _Flow.ConductorTree(revision * "/" * scenario,grid_id,source_bus,source,:solid,
        collect(typeof(spans[1]),spans),loads,_Flow.NeutralGround[])
    return tree,ratings,bases
end

function _validated_conductors(project,scenario,revision)
    case,ratings,bases = try
        _conductor_case(project,scenario,revision)
    catch e
        e isa Union{ArgumentError,DomainError,AIMORAProject.SemanticValidationError} || rethrow()
        _feeder_error(sprint(showerror,e))
    end
    issues = _Flow.validate_case(case)
    isempty(issues) || _feeder_error(_feeder_reasons(issues))
    return case,ratings,bases
end

function _conductor_description(project)
    result = Dict{String,Any}()
    for scenario in ("Base","Peak")
        try
            case,_,_ = _validated_conductors(project,scenario,"readiness")
            owners = case isa _Flow.TerminalNetwork ? _terminal_owners(project) : Dict{String,String}()
            demands = map(case.loads) do leg
                id = get(owners,leg.id,leg.id)
                p,q = AIMORAProject.conductor_demand(project,AIMORAProject.ProjectId(id),scenario)
                pairs = AIMORAProject.conductor_pairs(project,AIMORAProject.ProjectId(id))
                Dict("id"=>id,"bus"=>leg.bus,"phase"=>string(leg.phase),
                    "connections"=>[Dict("phase"=>a,"return_conductor"=>b) for (a,b) in pairs],
                    "return_conductor"=>string(leg.return_conductor),"p_w"=>leg.p_w,"q_var"=>leg.q_var,
                    "p_text"=>_engineering_decimal_text(p),"q_text"=>_engineering_decimal_text(q))
            end
            result[scenario] = Dict("valid"=>true,"reason"=>"","study"=>"unbalanced_power_flow",
                "representation"=>"phase_domain","fidelity"=>string(_conductor_fidelity(case)),
                "loads"=>demands)
        catch e
            e isa Union{ServiceError,AIMORAProject.SemanticValidationError} || rethrow()
            result[scenario] = Dict("valid"=>false,"reason"=>e.message)
        end
    end
    return result
end

function _run_conductor_feeder(session,parameters,revision)
    session.feeder_display = nothing
    scenario = _required_string(parameters,"scenario";maximum_bytes=16)
    case,ratings,bases = _validated_conductors(session.revision.project,scenario,revision)
    point = _solve_conductors(case,parameters)
    response = _conductor_response(case,point,ratings,bases,revision,scenario)
    revision == drafting_revision(session) ||
        throw(ServiceError("REVISION_CONFLICT","The phase connections changed during the study."))
    response["terminal_owners"] = Dict(port.identity.id.value=>port.owner.value
        for port in session.revision.project.graphs.ports)
    captions = Dict{String,String}()
    fmt(x) = string(round(x;digits=2))
    for leg in case.loads
        t = only(t for t in point.terminals if t.id == leg.id * ".supply" && t.conductor == leg.phase)
        captions[leg.id] = "$(leg.phase)   $(fmt(abs(t.current_a))) A RMS"
    end
    for row in response["unbalance"]
        captions[row.bus] = isnothing(row.vuf_percent) ? "VUF unavailable" :
            "VUF   $(round(row.vuf_percent;digits=4)) %"
    end
    if case isa _Flow.TerminalNetwork
        _terminal_presentation!(response,captions,session.revision.project,case,point)
    end
    for span in (case isa _Flow.TerminalNetwork ? () : case.spans)
        id = string(span.line.id)
        ends = (id * ".from",id * ".to")
        rated = [t for t in response["terminals"] if t["id"] in ends && !isnothing(t["loading_percent"])]
        limit = isempty(rated) ? nothing : argmax(t -> t["loading_percent"],rated)
        captions[first(ends)] = if isnothing(limit)
            "No ratings supplied"
        else
            percent = limit["loading_percent"]
            status = percent > 100 ? "Overload" : "Highest rated load"
            "$status   $(limit["conductor"])   $(fmt(percent)) %"
        end
        unrated = [t["conductor"] for t in response["terminals"] if t["id"] == last(ends) &&
            isnothing(t["ampacity_a"])]
        captions[last(ends)] = isempty(unrated) ? "All ratings supplied" :
            "Rating unknown   $(join(unrated,", "))"
        n = only(t for t in point.terminals if t.id == id * ".to" && t.conductor == :N)
        captions[id] = "N to earth   $(fmt(abs(n.voltage_v))) V RMS"
    end
    presentation = FeederDisplay(revision,scenario,point.signature,captions,Dict{String,Tuple{String,String}}())
    response["drawing_scene"] = _drafting_scene(session.revision.project,session.view,session.limits;
        feeder=presentation,conventions=session.symbol_conventions)
    _bounded_drafting_response(session,response)
    session.feeder_display = presentation
    return response
end
