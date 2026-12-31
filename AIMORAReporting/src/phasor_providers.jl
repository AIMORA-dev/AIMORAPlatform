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

Register the 16 canonical AIMORA Phasor study report providers (`PHASOR_REPORT_FAMILIES`)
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
