# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# Pin rows remain ordered even where several pins map to one earth carrier.
# Only the canonical connection identifies the local bus of a terminal.
function _terminal_case(project,scenario,revision; check_supply=true)
    p = AIMORAProject
    e = AIMORA.PhysicalParameters
    grid,assets = project.graphs,project.asset_library.assets
    ac = p.electrical_ac_domain()
    reference = p.terminal_feeder_units()
    isempty(grid.signal_connections) && isempty(grid.workflow_dependencies) ||
        _feeder_error("Remove controls and external dependencies from this fixed network.")
    wires = Dict(p.CarrierIdentity(ac,p.ProjectId("carrier.$k"))=>k for k in (:A,:B,:C,:N,:earth))
    allunique(a.identity.id for a in assets) || _feeder_error("Resolve duplicate equipment identities.")
    buses = Dict{p.ProjectId,String}()
    available = Dict{p.ProjectId,Set{p.CarrierIdentity}}()
    for node in grid.nodes
        id = node.identity.id
        node.domain == ac && startswith(id.value,"bus.b") && length(id.value)>5 &&
            allunique(node.carriers) && all(k -> haskey(wires,k),node.carriers) && !haskey(buses,id) ||
            _feeder_error("Check the bus identity and conductors at $id.")
        available[id] = Set(node.carriers)
        buses[id] = id.value[6:end]
    end
    ports = Dict(port.identity.id=>port for port in grid.ports)
    links = Dict(c.port=>c for c in grid.physical_connections)
    length(ports) == length(grid.ports) == length(links) == length(grid.physical_connections) &&
        keys(ports)==keys(links) && keys(buses)==Set(c.node for c in values(links)) ||
        _feeder_error("Resolve duplicate or unconnected terminals and buses.")
    function connect(owner,role,order)
        id = p.ProjectId(owner.value * "." * role)
        port = pop!(ports,id,nothing)
        !isnothing(port) && port.owner == owner && port.domain == ac ||
            _feeder_error("Connect $id to its AC bus.")
        link = links[id]
        allunique(port.carriers) && length(link.mappings)==length(port.carriers) &&
            Set(m.port_carrier for m in link.mappings)==Set(port.carriers) &&
            issubset(port.carriers,available[link.node]) &&
            all(m -> m.port_carrier==m.node_carrier && haskey(wires,m.port_carrier),link.mappings) &&
            Set(wires[m.port_carrier] for m in link.mappings)==Set(order) ||
            _feeder_error("Resolve the conductor mapping at $id.")
        return buses[link.node]
    end
    source = Dict{Symbol,ComplexF64}()
    devices = e.TerminalAdmittance[]
    loads,profiles = _Flow.ConductorLoad[],_Flow.ZIPProfile[]
    ids = Dict{String,String}()
    roots = [a for a in assets if a.asset_type == p.conductor_asset_type(:boundary)]
    length(roots)==1 || _feeder_error("Declare exactly one fixed source.")
    root = only(roots)
    frequency = 0.0
    source_bus,source_id = "",""
    band = nothing
    for asset in Iterators.flatten(((root,), (a for a in assets if a.identity.id != root.identity.id)))
        owner = asset.identity.id
        kind = p.terminal_kind(asset)
        isnothing(kind) && _feeder_error("Unsupported terminal asset $owner.")
        data = _conductor_inputs(asset,kind)
        field(path) = haskey(data,path) ? pop!(data,path) : _feeder_error("Missing $owner $path.")
        quantity(path,unit) = _feeder_quantity(field(path),path,unit,project.units,reference)
        function text(path)
            s = field(path)
            s isa String && !isempty(strip(s)) || _feeder_error("Check $owner $path.")
            return s
        end
        function order(path)
            names = split(text(path),',')
            1<=length(names)<=8 && all(s->s in ("A","B","C","earth","N"),names) ||
                _feeder_error("Check the ordered conductors on $owner.")
            keys = Symbol.(names)
            allunique(filter(!=(:earth),keys)) || _feeder_error("Repeated live phase on $owner.")
            return keys
        end
        id = text("equipment.id")
        haskey(ids,id) && _feeder_error("Duplicate terminal equipment ID $id.")
        ids[id] = owner.value
        if kind === :boundary
            source_id = id
            frequency = quantity("frequency","Hz")
            frequency > 0 || _feeder_error("Provide a positive frequency.")
            band = _Flow.VoltageBand((quantity("band.$s","1") for s in ("low","minimum","maximum"))...)
            phases = order("terminal.order")
            :earth in phases && _feeder_error("Use active source phases and explicit neutral only.")
            source_bus = connect(owner,"terminal",phases)
            for k in phases
                source[k] = complex(quantity("source.$k.real","V"),quantity("source.$k.imag","V"))
            end
        elseif kind === :zip
            pair = order("supply.order")
            length(pair)==2 || _feeder_error("Choose one oriented pair on $id.")
            bus = connect(owner,"supply",pair)
            key = lowercase(scenario)
            for s in ("base","peak")
                active,reactive = quantity("$s.active","W"),quantity("$s.reactive","var")
                active >= 0 || _feeder_error("Negative absorbed demand at $id.")
                s == key && push!(loads,_Flow.ConductorLoad(id,bus,pair...,active,reactive))
            end
            profile = _Flow.ZIPFractions((quantity("zip.$k","1") for k in ("z","i","p"))...)
            push!(profiles,_Flow.ZIPProfile(id,quantity("nominal","V"),profile,profile))
        else
            pins = Tuple{String,Symbol}[]
            for role in p.terminal_roles(kind)
                conductors = order("$role.order")
                bus = connect(owner,role,conductors)
                append!(pins,[(bus,k) for k in conductors])
            end
            n = length(pins)
            function admittance(label)
                y = Matrix{ComplexF64}(undef,n,n)
                for j in 1:n, i in 1:n
                    value = field("$label.r$i.c$j")
                    value isa p.PhysicalValue{p.ComplexQuantity} && isnothing(value.uncertainty) &&
                        isnothing(value.quantity.base) && value.quantity.unit == p.UnitId("S") &&
                        value.quantity.orientation == p.OrientationScalar &&
                        p.lookup_unit(project.units,p.UnitId("S")) == p.lookup_unit(reference,p.UnitId("S")) ||
                        _feeder_error("Check terminal admittance in siemens on $id.")
                    q = value.quantity
                    q.real isa p.ExactDecimal && q.imag isa p.ExactDecimal ||
                        _feeder_error("Use exact rectangular decimals for $id.")
                    y[i,j] = complex(parse(Float64,string(q.real)),parse(Float64,string(q.imag)))
                end
                return e.terminal_admittance(id,frequency,pins,y,text("$label.origin"))
            end
            device = if kind === :regulator
                quantity("primary.ratio","1")==1 || _feeder_error("Only unity primary is supported.")
                selected = quantity("secondary.ratio","1")
                options = [quantity("$s.ratio","1")=>admittance(s) for s in ("first","second")]
                all(x -> first(x)>0,options) || _feeder_error("Check the fixed tap ratios.")
                choices = [d for (ratio,d) in options if ratio == selected]
                !isempty(choices) && all(d -> d.y_s == first(choices).y_s,choices) ||
                    _feeder_error("Select a supplied unambiguous fixed tap on $id.")
                first(choices)
            else
                admittance("terminal")
            end
            if kind === :capacitor
                text("state") in ("off","on") || _feeder_error("Check the fixed capacitor state on $id.")
            end
            if kind === :link
                state = text("state")
                state in ("open","closed") || _feeder_error("Specify an explicit switch state for $id.")
                state == "closed" && push!(devices,device)
            else
                push!(devices,device)
            end
        end
        isempty(data) || _feeder_error("Unsupported inputs on $id.")
    end
    isempty(ports) || _feeder_error("Unexpected AC terminal.")
    network = _Flow.TerminalNetwork(revision * "/" * scenario,source_id,source_bus,source,
        devices,loads,profiles,band)
    check_supply && _check_terminal_supply(network)
    return network,_Flow.ConductorRating[],_Flow.LegBase[]
end

# Topological preflight only. Earth is a voltage reference, never a supply.
# Cross-phase transfer through a two-ended element is explicit in its matrix.
function _check_terminal_supply(network)
    Key = Tuple{String,Symbol}
    adjacent = Dict{Key,Set{Key}}()
    for element in network.elements
        for (i,pin) in pairs(element.pins)
            last(pin) === :earth && continue
            neighbours = get!(adjacent,pin,Set{Key}())
            for (j,other) in pairs(element.pins)
                last(other) === :earth && continue
                iszero(element.y_s[i,j]) || push!(neighbours,other)
            end
        end
    end
    pending = Key[(network.source_bus,k) for k in keys(network.source_v)]
    live = Set(pending)
    while !isempty(pending)
        for pin in get(adjacent,pop!(pending),())
            pin in live && continue
            push!(live,pin)
            push!(pending,pin)
        end
    end
    missing = sort!(unique(["$(leg.bus) ($(leg.id))" for leg in network.loads
        if any(k -> k !== :earth && !((leg.bus,k) in live),(leg.phase,leg.return_conductor))]))
    isempty(missing) || _feeder_error("Unsupplied loads at $(join(missing, ", ")). Reclose the supply switch or restore the phase path.")
end

function _terminal_owners(project)
    owners = Dict{String,String}()
    for a in project.asset_library.assets
        name = only(f.value for f in only(a.realizations).parameters if string(f.path)=="equipment.id")
        owners[name] = a.identity.id.value
    end
    return owners
end

function _terminal_presentation!(response,captions,project,case,point)
    owners = _terminal_owners(project)
    mapping = Dict{String,String}()
    mapping[case.grid_id*".terminal"] = owners[case.grid_id]
    for device in case.elements, i in eachindex(device.pins)
        mapping[device.id*"."*string(i)] = owners[device.id]
    end
    for leg in case.loads
        mapping[leg.id*".supply"] = owners[leg.id]
    end
    for row in point.terminals
        if startswith(row.id,case.grid_id*".earth.")
            mapping[row.id] = owners[case.grid_id]
        end
    end
    response["terminal_owners"] = mapping
    # Show each live conductor at the named first end. Remaining ends and
    # every earth return stay available in the linked complex terminal table.
    first_end = Set{String}([case.grid_id * ".terminal"])
    for asset in project.asset_library.assets
        kind = AIMORAProject.terminal_kind(asset)
        kind in (:boundary,:zip) && continue
        data = _conductor_inputs(asset,kind)
        role = first(AIMORAProject.terminal_roles(kind))
        for i in eachindex(split(data["$role.order"],','))
            push!(first_end,data["equipment.id"]*"."*string(i))
        end
    end
    union!(first_end,(leg.id*".supply" for leg in case.loads))
    fmt(x) = string(round(x;sigdigits=5))
    empty!(captions)
    lines = Dict{String,Vector{String}}()
    for row in point.terminals
        row.id in first_end && row.conductor !== :earth || continue
        text = "$(row.conductor)  $(fmt(abs(row.voltage_v))) V  $(fmt(abs(row.current_a))) A  $(fmt(real(row.power_va)/1000)) kW"
        push!(get!(lines,mapping[row.id],String[]),text)
    end
    for (owner,rows) in lines
        captions[owner] = join(rows,"\n")
    end
end

function _terminal_inspector!(fields,choices,editable,asset,kind,writable)
    params = _conductor_inputs(asset,kind)
    ratings = get!(fields,"ratings",Tuple{String,String,String}[])
    choice = _DraftingInspection.InspectionChoice
    function value(path)
        v = get(params,path,nothing)
        v isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
            v.quantity.value isa AIMORAProject.ExactDecimal || _feeder_error("Check the scalar input $path.")
        return _engineering_decimal_text(v.quantity.value)
    end
    function text(path)
        v = get(params,path,nothing)
        v isa String && !isempty(v) || _feeder_error("Check the text input $path.")
        return v
    end
    for name in AIMORAProject.terminal_roles(kind)
        push!(fields["connections_terminals"],("pin.$name","$name order",text("$name.order")))
    end
    if kind === :zip
        for scope in ("base","peak"), (field,label) in (("active","Active (W)"),("reactive","Reactive (var)"))
            path = "$scope.$field"
            push!(ratings,("terminal.$path","$(uppercasefirst(scope)) $label",value(path)))
            writable && push!(editable,"terminal.$path")
        end
        push!(ratings,("terminal.nominal","Leg voltage (V RMS)",value("nominal")))
        push!(ratings,("terminal.zip","Z / I / P",join((value("zip.$k") for k in ("z","i","p")), " / ")))
    elseif kind === :regulator
        path = "terminal.secondary.ratio"
        push!(ratings,("terminal.primary.ratio","Primary ratio",value("primary.ratio")))
        push!(ratings,(path,"Secondary ratio (fixed tap)",value("secondary.ratio")))
        available = unique([value("first.ratio"),value("second.ratio")])
        choices[path] = [choice(;value=r,label=r) for r in available]
        writable && length(available)>1 && push!(editable,path)
    elseif kind === :capacitor
        push!(ratings,("terminal.capacitor","Fixed capacitor state",text("state")))
    elseif kind === :link
        path = "terminal.closed"
        push!(ratings,(path,"Switch state",text("state")))
        choices[path] = [choice(;value=r,label=uppercasefirst(r)) for r in ("closed","open")]
        writable && push!(editable,path)
    end
end

function _terminal_inspector_plan(session,action,owner,edits)
    p = AIMORAProject
    project = session.revision.project
    asset = p.canonical_asset(project,owner)
    kind = p.terminal_kind(asset)
    !isnothing(kind) && _drafting_rating_asset_is_visible(session,owner.value) ||
        _feeder_error("Choose a visible terminal asset.")
    edits isa AbstractVector && 1 <= length(edits) <= 2 ||
        _feeder_error("Select one setting or a single demand pair.")
    pairs = Pair{String,String}[]
    for entry in edits
        entry isa AbstractDict && all(k -> k in ("path","value","display_unit"),keys(entry)) &&
            get(entry,"display_unit","") == "" || _feeder_error("Use the displayed units.")
        push!(pairs,_required_string(entry,"path";maximum_bytes=64) =>
            _required_string(entry,"value";maximum_bytes=64))
    end
    allunique(first.(pairs)) || _feeder_error("Duplicate terminal edit.")
    _terminal_case(project,"Base",drafting_revision(session);check_supply=false)
    if kind === :zip
        length(pairs)<=2 || _feeder_error("Edit one demand scenario at a time.")
        for scope in ("base","peak")
            all(t -> first(t) in ("terminal.$scope.active","terminal.$scope.reactive"),pairs) || continue
            active,reactive = p.conductor_demand(project,owner,uppercasefirst(scope))
            for (key,value) in pairs
                number = p.parse_exact_decimal(value)
                if endswith(key,".active")
                    active = number
                else
                    reactive = number
                end
            end
            return p.plan_conductor_demand(project,action,owner,uppercasefirst(scope),active,reactive,
                _feeder_input(action,"conductor demand"))
        end
    elseif length(pairs)==1
        path,value = only(pairs)
        if path=="terminal.closed" && kind===:link && value in ("closed","open")
            return p.terminal_setting(project,action,owner,"state",value,
                _feeder_input(action,"terminal contact state"))
        elseif path=="terminal.secondary.ratio" && kind===:regulator
            return p.terminal_setting(project,action,owner,"secondary.ratio",p.parse_exact_decimal(value),
                _feeder_input(action,"regulator tap"))
        end
    end
    _feeder_error("Choose a supported setting for this device and scenario.")
end
