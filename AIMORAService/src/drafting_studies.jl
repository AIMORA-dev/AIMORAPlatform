# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

function _activate_drafting_study_backend!()
    AIMORA.solver_available() && return
    configured = get(ENV, "AIMORA_STUDY_SOLVER_PATH", "")
    if isempty(configured) || !isfile(joinpath(configured, "src", "AIMORASolvers.jl"))
        throw(ServiceError("STUDY_UNAVAILABLE",
            "Set AIMORA_STUDY_SOLVER_PATH to the installed AIMORA production solver and restart Studio."))
    end
    previous = copy(LOAD_PATH)
    try
        pushfirst!(LOAD_PATH, abspath(configured))
        solver = Base.require(Main, :AIMORASolvers)
        factory = Base.invokelatest(getproperty, solver, :production_backend)
        Base.invokelatest(AIMORA.activate_solver!, Base.invokelatest(factory))
    catch
        throw(ServiceError("STUDY_UNAVAILABLE", "The configured AIMORA production solver could not be activated."))
    finally
        empty!(LOAD_PATH)
        append!(LOAD_PATH, previous)
    end
end

function _validate_drafting_series_rlc(input)
    dt = parse(Float64, string(input.timestep))
    duration = parse(Float64, string(input.duration))
    step_count = duration / dt
    all(isfinite, (dt, duration, step_count)) && dt > 0 && duration > 0 &&
        1 <= step_count <= 2000 && isapprox(step_count, round(step_count); atol = 1e-10, rtol = 0) ||
        throw(ServiceError("STUDY_REJECTED", "The study requires an integer horizon of 1–2,000 fixed steps."))
    for value in (input.voltage, input.resistance, input.inductance, input.capacitance)
        numeric = tryparse(Float64, string(value))
        !isnothing(numeric) && isfinite(numeric) && numeric > 0 ||
            throw(ServiceError("STUDY_REJECTED", "An equipment value is outside the solver's numeric range."))
    end
    return dt, duration
end

function _drafting_study_readiness(project)
    if !any(AIMORAProject._series_rlc_study_record, project.records)
        return (input = nothing, reason = "This project has no supported transient study.", settings = nothing)
    end
    settings = nothing
    try
        settings = AIMORAProject._series_rlc_settings(project)
        input = AIMORAProject.series_rlc_study_input(project)
        common = ("asset.step_voltage_source","asset.shunt_capacitor")
        types = input.combined ? common :
            (common...,"asset.resistor","asset.inductor","asset.circuit_reference")
        for type in types
            asset = AIMORAProject._series_rlc_asset(project,type)
            options = _fixed_port_models(asset)
            if !isempty(options)
                _fixed_port_model(project,asset,options)
            elseif any(p -> startswith(string(p.path),"model."),asset.common)
                _nameplate_error("Resolve the $type catalogue binding before running this circuit.")
            end
        end
        _validate_drafting_series_rlc(input)
        return (input = input, reason = "", settings = settings)
    catch error
        error isa Union{AIMORAProject.SemanticValidationError,ServiceError} || rethrow()
        return (input = nothing, reason = error.message, settings = settings)
    end
end

function _drafting_study_description(project; writable = false)
    readiness = _drafting_study_readiness(project)
    result = Dict{String,Any}(
        "can_run_transient" => !isnothing(readiness.input),
        "transient_readiness" => readiness.reason,
    )
    if project.metadata.identity.id.value == "project.pump_station" &&
            !_is_balanced_feeder(project) && !_is_conductor_feeder(project)
        result["training_drawing"] = "pump_station"
    end
    if _is_conductor_feeder(project)
        result["conductor_feeder"] = _conductor_description(project)
        result["can_edit_demand"] = writable
    elseif _is_balanced_feeder(project)
        result["balanced_feeder"] = _feeder_description(project)
        result["switchable_links"] = _switchable_links(project)
        result["can_edit_demand"] = writable
    end
    if !isnothing(readiness.settings)
        result["transient_settings"] = Dict(
            "timestep_s" => string(readiness.settings.timestep),
            "duration_s" => string(readiness.settings.duration),
        )
    end
    return result
end

function _run_drafting_series_rlc(input)
    dt, duration = _validate_drafting_series_rlc(input)
    voltage = string(input.voltage)
    ncodeunits(voltage) <= 10 ||
        throw(ServiceError("STUDY_REJECTED", "The declared step voltage exceeds the supported source precision."))
    # Node aliases are local to the EMT parser. Project connectivity was resolved from physical ports.
    branches = input.combined ?
        ["rl branch SOURCE CAP $(string(input.resistance)) $(string(input.inductance))"] :
        ["resistor resistance SOURCE SERIES $(string(input.resistance))",
         "inductor branch SERIES CAP $(string(input.inductance))"]
    lines = [
        branches...,
        "capacitor capacitor CAP 0 $(string(input.capacitance))",
        "BLANK CARD ENDING BRANCHES",
        "BLANK CARD ENDING SWITCHES",
        "11SOURCE  " * lpad(voltage, 10),
        "BLANK CARD ENDING SOURCES",
        "output voltage capacitor_voltage CAP",
        "output branch_current series_current branch",
    ]
    parsed = AIMORA.DeckParser.parse_deck_lines(lines; source = "Canonical series RLC project")
    AIMORA.DeckParser.assert_deck_valid!(parsed)
    trace = AIMORA.EMTStudy.run_deck_emt(parsed; dt_s = dt, t_end_s = duration,
        initial_voltage_source = :zero)
    return trace
end

function _run_drafting_study(session::DraftingSession, parameters)
    revision = _required_semantic_revision(parameters)
    revision == drafting_revision(session) ||
        throw(ServiceError("REVISION_CONFLICT", "The circuit changed before the study started."))
    project = session.revision.project
    _is_conductor_feeder(project) && return _run_conductor_feeder(session,parameters,revision)
    _is_balanced_feeder(project) && return _run_balanced_feeder(session,parameters,revision)
    all(key -> key in ("project_id","base_revision"),keys(parameters)) ||
        throw(ServiceError("STUDY_REJECTED", "The series RLC transient accepts only the project and revision."))
    readiness = _drafting_study_readiness(project)
    input = readiness.input
    isnothing(input) && throw(ServiceError("STUDY_REJECTED", readiness.reason))
    _activate_drafting_study_backend!()
    trace = Base.invokelatest(_run_drafting_series_rlc, input)
    revision == drafting_revision(session) ||
        throw(ServiceError("REVISION_CONFLICT", "The circuit changed while the study ran."))
    voltage_index = findfirst(==(:capacitor_voltage), trace.output_channel_names)
    current_index = findfirst(==(:series_current), trace.output_channel_names)
    any(isnothing, (voltage_index, current_index)) &&
        throw(ServiceError("STUDY_REJECTED", "The solver omitted a requested voltage or current channel."))
    voltage = trace.output_pu[voltage_index, :]
    current = trace.output_pu[current_index, :]
    all(isfinite, voltage) && all(isfinite, current) ||
        throw(ServiceError("STUDY_REJECTED", "The solver returned a nonfinite waveform."))
    return _bounded_drafting_response(session, Dict{String,Any}(
        "revision" => revision,
        "time_s" => trace.time_s,
        "voltage" => Dict("name" => "Capacitor voltage", "unit" => "V",
            "owner_id" => input.capacitor_node.value, "values" => voltage),
        "current" => Dict("name" => "Series branch current", "unit" => "A",
            "owner_id" => input.series_branch.value, "values" => current),
    ))
end
