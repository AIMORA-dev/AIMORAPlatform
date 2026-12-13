# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Connected test. Supply AIMORA_STUDY_SOLVER_PATH in a configured engineering workspace.
module SeriesRLCInspectorTests
using AIMORAProject, AIMORAService, JSON3, Test

const example = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "AIMORACases",
    "examples", "classic_emtp", "case0001_series_rlc_step")

@testset "Editing series resistance changes calculated current and voltage" begin
    mktempdir() do root
        path = cp(joinpath(example, "project.aimora.yaml"), joinpath(root, "series.aimora.yaml"))
        chmod(path, 0o600)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "series.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        send(method, args) = AIMORAService.dispatch_request!(state, string(gensym(:req)), method, args).result
        start() = send("project.open", Dict("path" => path, "mode" => "drafting"))
        initial = start()
        pid = initial["project_id"]
        solve(revision) = send("study.run", Dict("project_id" => pid, "base_revision" => revision))
        destination = get(ENV, "AIMORA_RLC_TRACE_DIRECTORY", "")
        traces = isempty(destination) ? nothing : mktempdir(destination; prefix = "series-", cleanup = false)
        function retain(label, trace)
            if !isnothing(traces)
                output = joinpath(traces, label * ".json")
                write(output, JSON3.write(trace))
                @info "Retained time, current, voltage and revision" output
            end
            return trace
        end
        baseline = retain("baseline", solve(initial["revision"]))
        csv = joinpath(example, "outputs", "classic_case0001_series_rlc_step_timeseries.csv")
        reference = [parse.(Float64, split(line, ',')) for line in readlines(csv)[2:end]]
        @test length(baseline["time_s"]) == 1001 == length(reference)
        @test maximum(abs.(baseline["time_s"] - getindex.(reference, 1))) < 5e-14
        @test maximum(abs.(baseline["voltage"]["values"] - getindex.(reference, 3))) < 6e-12
        @test maximum(abs.(baseline["current"]["values"] - getindex.(reference, 5))) < 6e-12
        @test baseline["current"]["unit"] == "A"
        @test baseline["voltage"]["unit"] == "V"
        capacitor(result) = only(i for i in result["drawing_scene"]["symbol_instances"] if i["owner_id"] == "device.capacitor")
        capacitor_id = Dict("project_id" => pid, "asset_id" => "device.capacitor")
        describe() = send("inspector.describe", merge(capacitor_id, Dict(
            "projection_id" => capacitor(initial)["projection_id"], "view_id" => initial["drawing_view_id"])))
        original = describe()
        graphic(value) = send("inspector.commit", merge(capacitor_id, Dict("base_revision" => original["revision"],
            "edits" => [Dict("path" => "drawing.convention", "value" => value)])))
        @test_throws ServiceError graphic("unverified")
        @test describe() == original
        alternate = graphic("iec_sld")
        @test alternate["drawing_revision"] == baseline["revision"] == initial["revision"]
        @test alternate["can_run_transient"] && !alternate["modified"] && !alternate["can_undo"]
        @test isempty(alternate["invalidated_result_ids"]) && isempty(alternate["affected_model_paths"])
        @test capacitor(alternate)["geometry_id"] != capacitor(initial)["geometry_id"]
        @test capacitor(alternate)["electrical_ports"] == capacitor(initial)["electrical_ports"]
        @test alternate["drawing_scene"]["items"] == initial["drawing_scene"]["items"]
        @test describe()["values"]["drawing.convention"]["value"] == "iec_sld"
        @test send("project.describe", Dict("project_id" => pid))["drawing_scene"] == alternate["drawing_scene"]
        @test retain("alternate_symbol", solve(baseline["revision"])) == baseline
        @test graphic("detail")["drawing_scene"] == initial["drawing_scene"]
        @test describe() == original
        symbol = only(i for i in initial["drawing_scene"]["symbol_instances"] if i["owner_id"] == "device.series")
        identity = Dict("project_id" => pid, "asset_id" => "device.series")
        doc = send("inspector.describe", merge(identity, Dict("projection_id" => symbol["projection_id"],
            "view_id" => initial["drawing_view_id"])))
        field = "rating.electrical.resistance"
        @test doc["values"][field]["value"] == "1.5811"
        edit(value) = send("inspector.commit", merge(identity, Dict("base_revision" => doc["revision"],
            "edits" => [Dict("path" => field, "value" => value)])))
        @test_throws ServiceError edit("0")
        edited = edit("3.1622")
        @test_throws ServiceError solve(initial["revision"])
        trial = retain("resistance_doubled", solve(edited["drawing_revision"]))
        for channel in ("current", "voltage")
            previous = maximum(abs, baseline[channel]["values"])
            changed = maximum(abs, trial[channel]["values"])
            @test 0 < changed < previous
            @info "Peak after doubling series resistance" channel previous changed
        end
        @test send("project.save", Dict("project_id" => pid, "base_revision" => edited["drawing_revision"]))["saved"]
        send("project.close", Dict("project_id" => pid))
        reopened = start()
        pid = reopened["project_id"]
        @test reopened["drawing_scene"] == edited["drawing_scene"]
        result = retain("reopened", solve(reopened["revision"]))
        @test all(result[key] == trial[key] for key in ("current", "voltage", "time_s"))
        send("project.close", Dict("project_id" => pid))
    end
end
end
