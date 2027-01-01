using Test
using Dates
using AIMORAReporting

function sample_binding(; result_id = "result-emt-001", family = :emt, upstream = String[])
    payload = Dict("result_id" => result_id, "values" => [0.0, 1.0, 0.5])
    return ResultBinding(
        project_id = "project-001",
        project_revision = "project@42",
        scenario_id = "scenario-energization",
        study_id = "study-$result_id",
        study_family = family,
        result_id = result_id,
        solver_revision = "solver@abc123",
        payload_hash = hash_payload(payload),
        upstream_hashes = upstream,
        units_base = "SI and per unit",
        assumptions = ["Accepted test assumption"],
        validity_domain = ["Public deterministic fixture"],
    )
end

function sample_metadata()
    return ReportMetadata(
        title = "AIMORA Reporting Test",
        report_number = "TEST-001",
        revision_label = "D1",
        prepared_by = ["Test Engineer"],
        issued_at = DateTime(2026, 8, 20),
    )
end

function sample_report()
    binding = sample_binding()
    x = collect(range(0.0, 0.01; length = 101))
    y = 1 .- exp.(-500 .* x) .* cos.(4000 .* x)
    series = PlotSeries(
        "series-voltage",
        "Voltage",
        x,
        y;
        x_unit = "s",
        y_unit = "pu",
        source_hash = binding.payload_hash,
        event_indices = [1, 51],
        style_key = "solid",
    )
    figure = FigureBlock(
        "figure-voltage",
        "Voltage transient from the bound result.",
        "Voltage starts at zero and approaches a damped steady value.",
        PlotSpec(
            "plot-voltage",
            "Voltage transient",
            AxisSpec("Time"; unit = "s"),
            AxisSpec("Voltage"; unit = "pu"),
            [series],
        );
        source_ids = [binding.result_id],
    )
    table = ReportTable(
        "table-summary",
        "Summary values",
        ["quantity", "value"],
        [["peak_voltage", maximum(y)], ["samples", length(y)]];
        units = ["", "pu or count"],
        source_ids = [binding.result_id],
    )
    return build_report(
        :emt,
        sample_metadata(),
        [binding],
        Dict(
            "report_id" => "report-test-001",
            "summary" => "A deterministic reporting fixture.",
            "inputs" => Dict("duration_s" => 0.01, "samples" => length(x)),
            "method" => "Manufactured fixed-step trace.",
            "tables" => [table],
            "figures" => [figure],
            "quality" => Dict("finite" => true, "events_preserved" => true),
            "findings" => ["The report is generated from typed result data."],
            "limitations" => ["This is a manufactured reporting fixture."],
        ),
    )
end

@testset "canonical result binding" begin
    binding = sample_binding()
    @test length(binding.payload_hash) == 64
    @test hash_payload(Dict("b" => 2, "a" => 1)) == hash_payload(Dict("a" => 1, "b" => 2))
    @test occursin("project-001", canonical_json(binding))
end

@testset "provider and semantic QA" begin
    report = sample_report()
    quality = qa_report(report; required_roles = required_section_roles(:emt))
    @test ispassing(quality)
    @test isempty(filter(issue -> issue.severity in (:error, :fatal), quality.issues))
    @test :emt in available_providers()
    @test_throws ArgumentError build_report(:power_flow, sample_metadata(), [sample_binding()], Dict())
end

@testset "event-preserving sampling" begin
    x = collect(1.0:1000.0)
    y = sin.(x ./ 20)
    y[500] = 25.0
    indices = event_preserving_indices(x, y, 50; events = [500])
    @test 1 in indices
    @test 1000 in indices
    @test all(index -> index in indices, (499, 500, 501))
    @test 500 in indices
    @test issorted(indices)
end

@testset "QA refuses invalid numerical presentation" begin
    report = sample_report()
    bad = PlotSeries(
        "bad-series",
        "Bad",
        [0.0, 1.0],
        [1.0, NaN];
        x_unit = "s",
        y_unit = "pu",
        source_hash = report.bindings[1].payload_hash,
    )
    bad_figure = FigureBlock(
        "bad-figure",
        "Bad figure",
        "Contains a non-finite value.",
        PlotSpec("bad-plot", "Bad", AxisSpec("x"; unit = "s"), AxisSpec("y"; unit = "pu", scale = :log10), [bad]),
    )
    push!(report.sections[4].blocks, bad_figure)
    quality = qa_report(report)
    @test !ispassing(quality)
    @test :nonfinite_value in getfield.(quality.issues, :code)
    @test :invalid_log_domain in getfield.(quality.issues, :code)
end

@testset "review, approval, freeze, and correction" begin
    report = sample_report()
    submit_for_review!(report)
    comment = add_comment!(report, "summary", "Reviewer", "Clarify the summary"; severity = :warning)
    resolve_comment!(report, comment.id, "Summary confirmed")
    approval = approve!(report, "Approver"; timestamp = DateTime(2026, 8, 20))
    @test approval.report_hash == content_hash(report)
    frozen_hash = freeze!(report)
    @test verify_frozen(report)
    @test frozen_hash == content_hash(report)
    correction = revised_copy(report; new_id = "report-test-002", revision_label = "R2")
    @test correction.state == :draft
    @test correction.supersedes == report.id
    supersede!(report, correction)
    @test report.state == :superseded
end

@testset "deterministic render bundle" begin
    report = sample_report()
    submit_for_review!(report)
    approve!(report, "Approver"; timestamp = DateTime(2026, 8, 20))
    freeze!(report)
    mktempdir() do first
        mktempdir() do second
            manifest_a = render_bundle(report, first; generated_at = DateTime(2026, 8, 20))
            manifest_b = render_bundle(report, second; generated_at = DateTime(2026, 8, 20))
            @test manifest_a.report_hash == manifest_b.report_hash
            @test manifest_a.artifacts == manifest_b.artifacts
            @test read(joinpath(first, "report.json"), String) == read(joinpath(second, "report.json"), String)
            @test read(joinpath(first, "report.md"), String) == read(joinpath(second, "report.md"), String)
            @test isfile(joinpath(first, "figures", "figure-voltage.svg"))
            @test isfile(joinpath(first, "data", "table-summary.csv"))
            @test isfile(joinpath(first, "manifest.toml"))
        end
    end
end

@testset "template validation" begin
    mktempdir() do directory
        path = joinpath(directory, "template.toml")
        write(
            path,
            """
            id = "engineering-standard"
            version = "1.0.0"
            licence = "PolyForm-Noncommercial-1.0.0"
            family = "engineering"
            supported_studies = ["emt", "line_constants"]
            required_roles = ["executive-summary", "results", "provenance"]
            output_profiles = ["markdown", "html", "tex"]
            """,
        )
        template = load_template(path; trusted = true)
        @test isempty(validate_template(template))
        @test length(template_hash(template)) == 64
    end
end

@testset "canonical Phasor report providers and deterministic bundles" begin
    @test length(PHASOR_REPORT_FAMILIES) == 17
    @test !(:power_flow in PHASOR_REPORT_FAMILIES)
    registered = register_phasor_providers!()
    @test length(registered) == 17
    for fam in PHASOR_REPORT_FAMILIES
        @test fam in available_providers()
        @test "provenance" in phasor_required_section_roles(fam)
    end
    b_sc = sample_binding(; result_id = "res-sc-001", family = :short_circuit)
    b_pc = sample_binding(; result_id = "res-pc-001", family = :protection_coordination, upstream = [b_sc.payload_hash])
    rep = build_phasor_report(
        :short_circuit,
        sample_metadata(),
        [b_sc],
        Dict(
            "report_id" => "phasor-sc-001",
            "summary" => "IEC 60909 short-circuit duty summary.",
            "inputs" => Dict("frequency_hz" => 50.0, "regime" => "max_fault"),
            "method" => "Sparse IEC 60909-0:2016 analytical implementation.",
            "tables" => [ReportTable("sc-buses", "Bus Fault Duties", ["bus", "ik_ka"], [["MV", 11.45]]; units = ["", "kA"], source_ids = [b_sc.result_id])],
            "quality" => Dict("converged" => true),
            "findings" => ["All switchgear ratings passed."],
            "limitations" => ["Analytical implementation; independent qualification pending."],
        ),
    )
    @test ispassing(qa_report(rep; required_roles = phasor_required_section_roles(:short_circuit)))

    # Unresolved arc-flash clearing report preservation (must pass QA and explicitly surface UNRESOLVED_NO_CLEARING)
    b_af = sample_binding(; result_id = "res-af-unres", family = :arc_flash_screening)
    mock_af = (
        status = :unresolved_clearing,
        converged = false,
        all_within_domain = true,
        all_clearing_resolved = false,
        worst_incident_energy_cal_cm2 = Inf,
        worst_bus_id = "MCC_UNPROT",
        source_fault_duty_hash = b_sc.payload_hash,
        source_protection_hash = b_pc.payload_hash,
        non_certification_notice = "Analytical engineering screening output only.",
        warnings = ["Bus MCC_UNPROT: UNRESOLVED CLEARING — device did not pick up I_arc_min."],
        diagnostics = Dict{String,Any}("all_clearing_resolved" => false, "unresolved_clearing_buses" => ["MCC_UNPROT"]),
        bus_results = [
            (
                bus_id = "MCC_UNPROT", method_used = :ieee_1584_2018,
                clearing_resolved = false, nominal_arc_cleared = true, min_arc_cleared = false,
                clearing_time_nom_s = 0.05, clearing_time_min_arc_s = Inf, governing_clearing_time_s = Inf,
                incident_energy_cal_cm2 = Inf, arc_flash_boundary_mm = Inf,
                governing_scenario = :unresolved_clearing_min_arc, advisory_energy_band = :unresolved_no_clearing,
                two_second_cap_applied = false,
            ),
        ],
    )
    af_payload = arc_flash_report_payload(mock_af; source_ids = [b_af.result_id])
    af_rep = build_phasor_report(:arc_flash_screening, sample_metadata(), [b_af], af_payload)
    @test ispassing(qa_report(af_rep; required_roles = phasor_required_section_roles(:arc_flash_screening)))
    af_md = render_markdown(af_rep)
    af_json = render_json(af_rep)
    @test occursin("UNRESOLVED PROTECTION CLEARING", af_md)
    @test occursin("UNRESOLVED_NO_CLEARING", af_md)
    @test occursin("NO_PICKUP", af_md)
    @test occursin("unresolved_clearing", af_json)
    @test occursin("MCC_UNPROT", af_json)

    # Invalid contingency base dispatch report preservation
    b_ct = sample_binding(; result_id = "res-ct-invalid", family = :opf_security_hosting)
    mock_ct = (
        status = :invalid_base_dispatch_infeasible,
        converged = false,
        n_contingencies = 3,
        n_secure = 0,
        n_violated = 3,
        n_islanded = 0,
        all_secure = false,
        events = Any[],
        diagnostics = Dict{String,Any}("base_dispatch_valid" => false, "base_dispatch_source" => "dc_opf_failed"),
    )
    ct_rep = build_phasor_report(:opf_security_hosting, sample_metadata(), [b_ct], contingency_security_report_payload(mock_ct; source_ids = [b_ct.result_id]))
    @test ispassing(qa_report(ct_rep; required_roles = phasor_required_section_roles(:opf_security_hosting)))
    @test occursin("INVALID BASE DISPATCH", render_markdown(ct_rep))

    comb = build_phasor_report(
        :combined,
        sample_metadata(),
        [b_sc, b_pc],
        Dict(
            "report_id" => "phasor-combined-001",
            "summary" => "Coupled FaultDuty -> ProtectionClearing report.",
            "tables" => [ReportTable("dag-summary", "Coupled Summary", ["stage", "status"], [["IEC 60909", "pass"], ["TCC", "pass"]]; units = ["", ""], source_ids = [b_sc.result_id, b_pc.result_id])],
            "findings" => ["Downstream protection clearing bound to upstream short-circuit hash."],
            "limitations" => ["Independent Core qualification pending."],
        );
        dependencies = Dict("res-pc-001" => ["res-sc-001"]),
    )
    @test ispassing(qa_report(comb; required_roles = required_section_roles(:combined)))
end

