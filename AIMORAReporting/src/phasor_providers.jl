const PHASOR_REPORT_FAMILIES = (
    :balanced_power_flow,
    :dc_power_flow,
    :rms_dynamics,
    :small_signal,
    :short_circuit,
    :protection_coordination,
    :arc_flash_screening,
    :harmonic_analysis,
    :opf_security_hosting,
    :hybrid_emt_phasor,
    :reliability_probabilistic,
    :equipment_sizing_thermal,
    :renewable_microgrid_compliance,
    :unit_commitment_reconfig,
    :motor_starting_pq,
    :grounding_planning,
    :resilience_asset_twin,
)

const _PHASOR_REQUIRED_ROLES = [
    "executive-summary",
    "study-definition",
    "method",
    "results",
    "quality",
    "limitations",
    "provenance",
]

"""Return the canonical required semantic section roles for a Phasor study report family."""
function phasor_required_section_roles(family::Symbol)
    family in PHASOR_REPORT_FAMILIES ||
        throw(ArgumentError("unsupported Phasor report family: $family"))
    return copy(_PHASOR_REQUIRED_ROLES)
end

"""
    register_phasor_providers!(; replace = true)

Register the 17 canonical AIMORA Phasor study report providers (`PHASOR_REPORT_FAMILIES`)
into `AIMORAReporting` without modifying the default EMT provider set.
"""
function register_phasor_providers!(; replace::Bool = true)
    for family in PHASOR_REPORT_FAMILIES
        _PROVIDER_REQUIRED_ROLES[family] = copy(_PHASOR_REQUIRED_ROLES)
        register_provider!(
            family,
            (metadata, bindings, payload; dependencies = Dict{String,Vector{String}}()) ->
                _study_provider(family, metadata, bindings, payload; dependencies = dependencies);
            replace = replace,
        )
    end
    return collect(PHASOR_REPORT_FAMILIES)
end

"""
    build_phasor_report(family, metadata, bindings, payload; dependencies = Dict{String,Vector{String}}())

Build and QA-validate a canonical semantic engineering report for any registered
Phasor study family (`PHASOR_REPORT_FAMILIES`) or `:combined` multi-study report.
"""
function build_phasor_report(
    family::Symbol,
    metadata::ReportMetadata,
    bindings::AbstractVector{<:ResultBinding},
    payload;
    dependencies = Dict{String,Vector{String}}(),
)
    if family in PHASOR_REPORT_FAMILIES && !(family in available_providers())
        register_phasor_providers!(; replace = true)
    end
    return build_report(family, metadata, bindings, payload; dependencies = dependencies)
end

function _fmt_metric_or_unresolved(val::Real, resolved::Bool; digits::Int = 3, unresolved_label::String = "UNRESOLVED (NO PICKUP)")
    (!resolved || !isfinite(val)) && return unresolved_label
    return string(round(Float64(val); digits = digits))
end

"""
    arc_flash_report_payload(result; report_id = "arc-flash-screening-report", source_ids = String[])

Build a canonical `AIMORAReporting` payload from an `ArcFlashScreeningResult` (or
duck-typed equivalent), explicitly preserving unresolved protection clearing
(`all_clearing_resolved == false`, per-bus `clearing_resolved`, `nominal_arc_cleared`,
`min_arc_cleared`, and `two_second_cap_applied`) through tables, quality metrics,
findings, and exported JSON/Markdown/HTML/LaTeX/CSV artifacts without substituting
inferred protection or capped finite numbers.
"""
function arc_flash_report_payload(
    result;
    report_id::AbstractString = "arc-flash-screening-report",
    source_ids::AbstractVector{<:AbstractString} = String[],
)
    all_resolved = hasproperty(result, :all_clearing_resolved) ? Bool(result.all_clearing_resolved) :
        Bool(get(result.diagnostics, "all_clearing_resolved", true))
    unresolved_buses = String[]
    rows = Vector{Any}[]
    any_cap = false
    for b in result.bus_results
        b_res = hasproperty(b, :clearing_resolved) ? Bool(b.clearing_resolved) : isfinite(b.governing_clearing_time_s)
        b_nom_ok = hasproperty(b, :nominal_arc_cleared) ? Bool(b.nominal_arc_cleared) : isfinite(b.clearing_time_nom_s)
        b_min_ok = hasproperty(b, :min_arc_cleared) ? Bool(b.min_arc_cleared) : isfinite(b.clearing_time_min_arc_s)
        !b_res && push!(unresolved_buses, String(b.bus_id))
        any_cap |= Bool(b.two_second_cap_applied)
        push!(rows, Any[
            String(b.bus_id),
            String(b.method_used),
            b_res ? "RESOLVED" : "UNRESOLVED_NO_CLEARING",
            b_nom_ok ? string(round(Float64(b.clearing_time_nom_s); digits = 4)) : "NO_PICKUP",
            b_min_ok ? string(round(Float64(b.clearing_time_min_arc_s); digits = 4)) : "NO_PICKUP",
            _fmt_metric_or_unresolved(b.governing_clearing_time_s, b_res; digits = 4),
            _fmt_metric_or_unresolved(b.incident_energy_cal_cm2, b_res; digits = 3),
            _fmt_metric_or_unresolved(b.arc_flash_boundary_mm, b_res; digits = 1),
            String(b.governing_scenario),
            String(b.advisory_energy_band),
            Bool(b.two_second_cap_applied) ? "true" : "false",
        ])
    end

    summary = if !all_resolved
        "UNRESOLVED PROTECTION CLEARING on bus(es) $(join(unresolved_buses, ", ")): protecting device did not pick up / clear nominal and/or reduced minimum arcing current. No protection was inferred and no finite incident energy or arc-flash boundary is assigned."
    else
        "Arc-flash screening completed across $(length(result.bus_results)) bus(es); worst governing incident energy is $(round(Float64(result.worst_incident_energy_cal_cm2); digits = 3)) cal/cm^2 at $(result.worst_bus_id)."
    end

    findings = String[]
    if !all_resolved
        push!(findings, "CRITICAL SAFETY FINDING: Unresolved protection clearing detected on $(join(unresolved_buses, ", ")). PPE / arc-flash labeling CANNOT be assigned until upstream protection pickup and clearing are engineered and verified.")
    end
    for w in result.warnings
        push!(findings, String(w))
    end
    isempty(findings) && push!(findings, "All evaluated buses achieved resolved protection clearing within declared screening scope.")

    limitations = String[
        String(result.non_certification_notice),
        "Unresolved protection non-pickup is never substituted with a reaction-time cap or inferred backup protection.",
    ]
    if hasproperty(result, :standard) && hasproperty(result.standard, :validity_limits)
        append!(limitations, String[String(x) for x in result.standard.validity_limits])
    end

    table = ReportTable(
        "arc-flash-bus-results",
        "Arc-Flash Screening Bus Results",
        [
            "bus_id", "method", "clearing_status", "t_nom_s", "t_min_arc_s",
            "t_gov_s", "incident_energy_cal_cm2", "afb_mm",
            "governing_scenario", "advisory_band", "two_second_cap_applied",
        ],
        rows;
        units = ["", "", "", "s", "s", "s", "cal/cm^2", "mm", "", "", ""],
        source_ids = String[String(s) for s in source_ids],
    )

    return Dict{String,Any}(
        "report_id" => String(report_id),
        "summary" => summary,
        "inputs" => Dict{String,Any}(
            "n_buses" => length(result.bus_results),
            "source_fault_duty_hash" => String(result.source_fault_duty_hash),
            "source_protection_hash" => String(result.source_protection_hash),
        ),
        "method" => "IEEE 1584-2018 empirical AC (0.208-15 kV), Ralph Lee (>15 kV), and Ammerman-Doan / Stokes-Oppenlander DC screening with explicit non-pickup / unresolved-clearing preservation.",
        "tables" => [table],
        "quality" => Dict{String,Any}(
            "status" => String(result.status),
            "converged" => Bool(result.converged),
            "all_within_domain" => Bool(result.all_within_domain),
            "all_clearing_resolved" => all_resolved,
            "unresolved_clearing_buses" => unresolved_buses,
            "two_second_cap_applied_any" => any_cap,
        ),
        "findings" => findings,
        "limitations" => limitations,
    )
end

"""
    contingency_security_report_payload(result; report_id = "contingency-security-report", source_ids = String[])

Build a canonical `AIMORAReporting` payload from a `ContingencySecurityResult`
explicitly surfacing invalid base-case dispatch failures without ever reporting an
invalid base as secure.
"""
function contingency_security_report_payload(
    result;
    report_id::AbstractString = "contingency-security-report",
    source_ids::AbstractVector{<:AbstractString} = String[],
)
    base_valid = Bool(get(result.diagnostics, "base_dispatch_valid", result.converged))
    base_source = String(get(result.diagnostics, "base_dispatch_source", "unspecified"))
    rows = Vector{Any}[]
    if !base_valid
        push!(rows, Any[
            "BASE_CASE",
            "INVALID_BASE_DISPATCH",
            String(result.status),
            "UNVERIFIED",
            "UNVERIFIED",
            "false",
        ])
    else
        for ev in result.events
            push!(rows, Any[
                String(ev.contingency_id),
                join(ev.outaged_branches, ", "),
                ev.islanded ? "ISLANDED" : (ev.secure ? "SECURE" : "VIOLATION"),
                isfinite(ev.dc_max_loading_pct) ? string(round(Float64(ev.dc_max_loading_pct); digits = 2)) : "N/A",
                isfinite(ev.ac_max_loading_pct) ? string(round(Float64(ev.ac_max_loading_pct); digits = 2)) : "N/A",
                ev.secure ? "true" : "false",
            ])
        end
    end
    summary = if !base_valid
        "INVALID BASE DISPATCH ($(result.status)): contingency security assessment refused because no valid base operating point was established (source=$(base_source)). System is NOT declared N-1/N-k secure."
    else
        "Contingency security evaluated $(result.n_contingencies) outage(s): $(result.n_secure) secure, $(result.n_violated) violated, $(result.n_islanded) islanded (all_secure=$(result.all_secure))."
    end
    findings = String[]
    if !base_valid
        push!(findings, "CRITICAL DECISION-INTEGRITY FINDING: Base-case dispatch failed ($(result.status)); silent slack substitution is prohibited and contingency security is invalid.")
    else
        push!(findings, "Base-case dispatch verified via $(base_source); $(result.n_violated) violated and $(result.n_islanded) islanding contingencies identified.")
    end
    table = ReportTable(
        "contingency-security-events",
        "Contingency Security Assessment Summary",
        ["contingency_id", "outaged_branches", "verdict", "dc_max_loading_pct", "ac_max_loading_pct", "secure"],
        rows;
        units = ["", "", "", "%", "%", ""],
        source_ids = String[String(s) for s in source_ids],
    )
    return Dict{String,Any}(
        "report_id" => String(report_id),
        "summary" => summary,
        "inputs" => Dict{String,Any}(
            "n_contingencies" => Int(result.n_contingencies),
            "base_dispatch_source" => base_source,
        ),
        "method" => "Verified base dispatch followed by sparse LODF N-1 / sparse post-outage DC N-k screening and full AC Newton-Raphson verification.",
        "tables" => [table],
        "quality" => Dict{String,Any}(
            "status" => String(result.status),
            "converged" => Bool(result.converged),
            "base_dispatch_valid" => base_valid,
            "all_secure" => Bool(result.all_secure),
        ),
        "findings" => findings,
        "limitations" => String["Static post-contingency steady-state assessment; invalid base cases are never substituted with unlimited slack supply."],
    )
end

"""
    grounding_report_payload(result; report_id = "grounding-grid-report", source_ids = String[])

Build a canonical `AIMORAReporting` payload from a `GroundingGridResult` explicitly
reporting bare-soil vs surface-layer contact resistivity, two-layer screening status,
and IEEE Std 80-2013 touch/step/conductor verdicts.
"""
function grounding_report_payload(
    result;
    report_id::AbstractString = "grounding-grid-report",
    source_ids::AbstractVector{<:AbstractString} = String[],
)
    bare_soil = Bool(get(result.diagnostics, "bare_soil", false))
    rho_contact = Float64(get(result.diagnostics, "effective_contact_rho_ohm_m", result.effective_rho_ohm_m))
    soil_model = String(get(result.diagnostics, "soil_model", "uniform"))
    rows = Vector{Any}[
        Any["Effective Soil Resistivity", round(Float64(result.effective_rho_ohm_m); digits = 3), "ohm-m"],
        Any["Effective Surface Contact Resistivity", round(rho_contact; digits = 3), "ohm-m"],
        Any["Surface Derating Factor Cs", round(Float64(result.surface_derating_cs); digits = 4), "pu"],
        Any["Grid Resistance Rg", round(Float64(result.grid_resistance_ohm); digits = 4), "ohm"],
        Any["Mesh Voltage Em / Tolerable Touch", "$(round(Float64(result.e_mesh_v); digits = 2)) / $(round(Float64(result.e_touch_tolerable_v); digits = 2))", "V"],
        Any["Step Voltage Es / Tolerable Step", "$(round(Float64(result.e_step_v); digits = 2)) / $(round(Float64(result.e_step_tolerable_v); digits = 2))", "V"],
        Any["Overall Verdict", result.overall_safe ? "SAFE" : "UNSAFE", ""],
    ]
    table = ReportTable(
        "grounding-grid-summary",
        "IEEE Std 80-2013 Substation Grounding Summary",
        ["metric", "value", "unit"],
        rows;
        units = ["", "mixed", ""],
        source_ids = String[String(s) for s in source_ids],
    )
    findings = String[String(w) for w in result.warnings]
    isempty(findings) && push!(findings, "Substation grounding grid satisfies IEEE Std 80-2013 touch, step, and conductor thermal criteria.")
    return Dict{String,Any}(
        "report_id" => String(report_id),
        "summary" => "IEEE Std 80-2013 grounding evaluation ($(soil_model), bare_soil=$(bare_soil)): Em=$(round(Float64(result.e_mesh_v); digits=2)) V vs Et_tol=$(round(Float64(result.e_touch_tolerable_v); digits=2)) V -> $(result.overall_safe ? "SAFE" : "UNSAFE").",
        "inputs" => Dict{String,Any}(
            "bare_soil" => bare_soil,
            "effective_contact_rho_ohm_m" => rho_contact,
            "soil_model" => soil_model,
        ),
        "method" => "IEEE Std 80-2013 Sverak grid resistance, Cs surface derating (strict bare-soil invariance when h_s = 0), Sunde method-of-images two-layer screening, and mesh/step voltage criteria.",
        "tables" => [table],
        "quality" => Dict{String,Any}(
            "status" => String(result.status),
            "overall_safe" => Bool(result.overall_safe),
            "bare_soil" => bare_soil,
            "two_layer_screening_only" => Bool(get(result.diagnostics, "two_layer_screening_only", false)),
        ),
        "findings" => findings,
        "limitations" => String["Two-layer soil apparent resistivity is analytical screening only; final stratified-soil design requires 3D boundary-element and fall-of-potential site verification."],
    )
end
