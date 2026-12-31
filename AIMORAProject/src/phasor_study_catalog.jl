# Canonical versioned StudyRequestSchema & ResultContract declarations for AIMORA Phasor studies

const _PHASOR_SCHEMA_NAMESPACE_UUID = UUID("6ba7b811-9dad-11d1-80b4-00c04fd430c8")
const _PHASOR_SCHEMA_NAMESPACE = NamespaceId("aimora.phasor")

function _phasor_schema_provenance()
    return ProvenanceSource(
        ProjectId("aimora.phasor.catalog"),
        "AIMORA Canonical Phasor Study Schema Catalog v1",
        LicenceIdentity("PolyForm-Noncommercial-1.0.0", "PolyForm Noncommercial License 1.0.0");
        source_version = "1.0.0",
    )
end

function _phasor_schema_id(name::AbstractString, version::VersionNumber = v"1.0.0")
    u = uuid5(_PHASOR_SCHEMA_NAMESPACE_UUID, "aimora.phasor.$(name).$(version)")
    return SemanticSchemaIdentity(u, _PHASOR_SCHEMA_NAMESPACE, ProjectId(name), version)
end

"""
    phasor_study_schemas() -> Vector{StudyRequestSchema}

Return canonical versioned `StudyRequestSchema` declarations for AIMORA Phasor
studies mapped to exact `ModelRepresentation` and `ModelFidelity` domains for
zero-execution `study_readiness` validation in `AIMORAProject`.
"""
function phasor_study_schemas()
    prov = _phasor_schema_provenance()
    entries = (
        ("balanced_power_flow", [StaticPhasor], [AverageValue],
            [SchemaField("tolerance_pu", SchemaDecimal; required = true, description = "Power mismatch tolerance in pu"),
             SchemaField("max_iterations", SchemaInteger; required = false, description = "Maximum Newton-Raphson iterations")],
            [SchemaField("flat_start", SchemaBoolean; required = false, description = "Initialize flat voltage profile")]),
        ("dc_power_flow", [StaticPhasor], [AverageValue],
            [SchemaField("formulation", SchemaString; required = true, description = "Linearized AC or nonlinear physical DC")],
            SchemaField[]),
        ("rms_dynamics", [DynamicPhasorDAE], [AverageValue],
            [SchemaField("t_end_s", SchemaDecimal; required = true, description = "Simulation horizon in seconds"),
             SchemaField("dt_s", SchemaDecimal; required = true, description = "Integrator step size in seconds")],
            [SchemaField("initialize_from_power_flow", SchemaBoolean; required = true, description = "Consistent DAE initialization from AC power flow")]),
        ("small_signal_modal", [DynamicPhasorDAE], [AverageValue],
            [SchemaField("perturbation_eps", SchemaDecimal; required = false, description = "Linearization perturbation step")],
            [SchemaField("operating_point_equilibrium", SchemaBoolean; required = true, description = "Linearize at verified DAE equilibrium")]),
        ("short_circuit_fault_duty", [ShortCircuit], [AverageValue],
            [SchemaField("standard_family", SchemaString; required = true, description = "IEC 60909, ANSI C37, general unbalanced, or DC IEC 61660"),
             SchemaField("regime", SchemaString; required = true, description = "Maximum or minimum fault duty regime")],
            SchemaField[]),
        ("protection_coordination", [ProtectionMeasurement], [AverageValue],
            [SchemaField("cti_s", SchemaDecimal; required = true, description = "Coordination time interval in seconds")],
            SchemaField[]),
        ("arc_flash_screening", [ProtectionMeasurement], [AverageValue],
            [SchemaField("standard_family", SchemaString; required = true, description = "IEEE 1584-2018, Ralph Lee, or DC arc flash")],
            SchemaField[]),
        ("harmonic_analysis", [HarmonicFrequencyDomain], [AverageValue],
            [SchemaField("max_harmonic_order", SchemaInteger; required = true, description = "Maximum harmonic order")],
            SchemaField[]),
        ("opf_security_hosting", [EconomicOptimization], [AverageValue],
            [SchemaField("objective", SchemaString; required = true, description = "Cost minimization, loss minimization, N-k security, or DER hosting")],
            SchemaField[]),
        ("hybrid_emt_phasor", [DynamicPhasorDAE, InstantaneousEMT], [AverageValue, SwitchingDetailed],
            [SchemaField("dt_macro_s", SchemaDecimal; required = true, description = "Phasor macro communication interval"),
             SchemaField("substeps_per_macro", SchemaInteger; required = true, description = "EMT micro substeps per macro step")],
            [SchemaField("steady_state_coupled_init", SchemaBoolean; required = true, description = "Zero-transient coupled steady-state initialization")]),
        ("reliability_probabilistic", [ReliabilityAsset], [AverageValue],
            [SchemaField("method", SchemaString; required = true, description = "Analytical radial, cutset, COPT, SMC, or correlated PPF")],
            SchemaField[]),
        ("equipment_sizing_thermal", [ThermalField], [AverageValue],
            [SchemaField("standard_family", SchemaString; required = true, description = "IEC 60287/60949 cable sizing or IEEE C57.91 transformer thermal")],
            SchemaField[]),
        ("renewable_microgrid_compliance", [DynamicPhasorDAE], [AverageValue],
            [SchemaField("standard_family", SchemaString; required = true, description = "PV/BESS plant, microgrid transition, or IEEE 1547-2018 screening")],
            SchemaField[]),
        ("unit_commitment_reconfig", [EconomicOptimization], [AverageValue],
            [SchemaField("study_mode", SchemaString; required = true, description = "Unit commitment/ED, feeder reconfiguration, or contingency restoration")],
            SchemaField[]),
        ("motor_starting_pq", [DynamicPhasorDAE], [AverageValue],
            [SchemaField("study_mode", SchemaString; required = true, description = "Motor starting, switchgear duty/TRV, or IEEE 1159/IEC 61000 PQ")],
            SchemaField[]),
        ("grounding_planning", [StaticPhasor], [AverageValue],
            [SchemaField("study_mode", SchemaString; required = true, description = "IEEE 80 grounding, capacitor/DER placement, or multi-year expansion")],
            SchemaField[]),
        ("resilience_asset_twin", [ReliabilityAsset], [AverageValue],
            [SchemaField("study_mode", SchemaString; required = true, description = "Extreme event resilience, IEC 60599/Weibull asset health, or digital twin RLS")],
            SchemaField[]),
    )

    schemas = StudyRequestSchema[]
    for (name, reps, fids, settings, inits) in entries
        push!(schemas, StudyRequestSchema(
            _phasor_schema_id("study." * name),
            reps,
            fids,
            settings,
            inits,
            prov,
        ))
    end
    return schemas
end

"""
    phasor_result_contracts() -> Vector{ResultContract}

Return canonical versioned `ResultContract` declarations for reusable AIMORA Phasor
outputs, including explicit safety and decision-integrity fields for arc-flash
unresolved clearing, contingency base-dispatch validity, and bare-soil grounding.
"""
function phasor_result_contracts()
    prov = _phasor_schema_provenance()
    defs = (
        ("power_flow_result", [
            SchemaField("converged", SchemaBoolean; required = true),
            SchemaField("max_mismatch_pu", SchemaDecimal; required = true),
            SchemaField("total_loss_mw", SchemaDecimal; required = true),
        ]),
        ("fault_duty_result", [
            SchemaField("standard_id", SchemaString; required = true),
            SchemaField("ik_double_prime_ka", SchemaDecimal; required = true),
            SchemaField("ip_ka", SchemaDecimal; required = true),
            SchemaField("ith_ka", SchemaDecimal; required = true),
        ]),
        ("protection_clearing_result", [
            SchemaField("all_coordinated", SchemaBoolean; required = true),
            SchemaField("min_overall_margin_s", SchemaDecimal; required = true),
            SchemaField("source_fault_duty_hash", SchemaString; required = true),
        ]),
        ("arc_flash_result", [
            SchemaField("status", SchemaString; required = true),
            SchemaField("all_clearing_resolved", SchemaBoolean; required = true),
            SchemaField("unresolved_clearing_buses", SchemaString; required = true),
            SchemaField("two_second_cap_applied_any", SchemaBoolean; required = true),
            SchemaField("source_protection_hash", SchemaString; required = true),
        ]),
        ("harmonic_result", [
            SchemaField("max_thd_pct", SchemaDecimal; required = true),
            SchemaField("ieee519_compliant", SchemaBoolean; required = true),
        ]),
        ("economic_schedule_result", [
            SchemaField("objective_cost", SchemaDecimal; required = true),
            SchemaField("primal_feasible", SchemaBoolean; required = true),
        ]),
        ("contingency_security_result", [
            SchemaField("status", SchemaString; required = true),
            SchemaField("base_dispatch_valid", SchemaBoolean; required = true),
            SchemaField("all_secure", SchemaBoolean; required = true),
            SchemaField("n_violated", SchemaInteger; required = true),
            SchemaField("n_islanded", SchemaInteger; required = true),
        ]),
        ("reliability_result", [
            SchemaField("saifi", SchemaDecimal; required = true),
            SchemaField("saidi_hr", SchemaDecimal; required = true),
            SchemaField("ens_kwh_per_yr", SchemaDecimal; required = true),
            SchemaField("lolp", SchemaDecimal; required = true),
        ]),
        ("thermal_state_result", [
            SchemaField("peak_top_oil_c", SchemaDecimal; required = true),
            SchemaField("peak_hot_spot_c", SchemaDecimal; required = true),
            SchemaField("equivalent_aging_factor_feqa", SchemaDecimal; required = true),
            SchemaField("loss_of_life_pct", SchemaDecimal; required = true),
        ]),
        ("grounding_grid_result", [
            SchemaField("status", SchemaString; required = true),
            SchemaField("overall_safe", SchemaBoolean; required = true),
            SchemaField("bare_soil_mode", SchemaBoolean; required = true),
            SchemaField("effective_contact_rho_ohm_m", SchemaDecimal; required = true),
            SchemaField("two_layer_screening_only", SchemaBoolean; required = true),
        ]),
    )
    return ResultContract[
        ResultContract(_phasor_schema_id("result." * name), fields, prov)
        for (name, fields) in defs
    ]
end

"""Look up a canonical Phasor `StudyRequestSchema` by short study name (e.g. `"balanced_power_flow"`)."""
function phasor_study_schema_by_name(name::AbstractString)
    target = ProjectId("study." * String(name))
    for s in phasor_study_schemas()
        s.identity.name == target && return s
    end
    throw(ArgumentError("unknown canonical Phasor study schema: $name"))
end
