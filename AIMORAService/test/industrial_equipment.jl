# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module IndustrialEquipmentTests
using AIMORAProject, AIMORAService, Test

const example = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "AIMORACases",
    "examples", "core", "industrial_feeder", "pump_station.aimora.yaml")

function connections(project)
    result = Dict{Tuple{String,String},Tuple{String,Int,Int}}()
    asset = canonical_asset(project, ProjectId("asset.t01"))
    props = Dict(string(item.path) => item.value for item in asset.common)
    projection = only(d for d in project.drawings.projections if d.identity.id == ProjectId("drawing.overview.T01"))
    for pin in project.graphs.ports
        pin.owner == asset.identity.id || continue
        role = only(binding.visual_port for binding in projection.terminal_bindings if binding.terminal == pin.identity.id)
        edges = filter(c -> c.port == pin.identity.id, collect(project.graphs.physical_connections))
        @test pin.domain == electrical_ac_domain()
        @test only(pin.carriers).name == ProjectId("carrier.three_phase")
        @test props["terminal.$role.phases"] == "ABC"
        for phase in ("A", "B", "C")
            result[(role, phase)] = (isempty(edges) ? "open" : only(edges).node.value,
                props["terminal.$role.end_number"], props["terminal.$role.sequence"])
        end
    end
    return result
end

@testset "Transformer terminal identity across nameplate edits and winding changes" begin
    mktempdir() do root
        path = cp(example, joinpath(root, "station.aimora.yaml"))
        chmod(path, 0o600)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "station.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        send(method, args) = AIMORAService.dispatch_request!(state, string(gensym(:req)), method, args).result
        start() = send("project.open", Dict("path" => path, "mode" => "drafting"))
        initial = start()
        pid = initial["project_id"]
        revision = Ref(initial["revision"])
        identity = Dict("project_id" => pid, "asset_id" => "asset.t01")
        inspect() = send("inspector.describe", merge(identity, Dict("projection_id" => "drawing.overview.T01",
            "view_id" => "model.overview")))
        function apply(method, pairs...)
            req = Dict{String,Any}(identity..., "base_revision" => inspect()["revision"])
            isempty(pairs) || (req["edits"] = [Dict("path" => k, "value" => v) for (k,v) in pairs])
            result = send("inspector." * method, req)
            @test result["status"] == "accepted"
            revision[] = result["drawing_revision"]
            return result
        end
        before = open_project(path).value.project
        baseline = connections(before)
        for phase in ("A", "B", "C")
            @test baseline[("primary", phase)] == ("node.primary", 1, 2)
            @test baseline[("secondary", phase)] == ("node.lv", 2, 1)
        end
        @test any(row -> row["name"] == "M01", initial["equipment"])
        first = inspect()
        @test first["values"]["model.version"]["value"] == "1.0.0"
        @test first["values"]["model.definition_sha256"]["value"] ==
            AIMORAService._TRANSFORMER_SIGNATURES["transformer.two_winding"]
        @test all(isempty(first["values"]["nameplate.$role.current"]["value"]) for role in ("primary","secondary"))
        @test first["values"]["nameplate.primary.voltage"]["value"] == "11"
        @test first["values"]["nameplate.secondary.voltage"]["value"] == "0.4"
        @test first["values"]["nameplate.primary.rating"]["value"] == "0.63"
        @test_throws ServiceError apply("commit", "model.id" => "transformer.three_winding")
        @test_throws ServiceError apply("commit", "nameplate.primary.voltage" => "-1")
        @test_throws ServiceError apply("commit", "nameplate.primary.tap_min" => "1",
            "nameplate.primary.tap_neutral" => "0")
        @test_throws ServiceError apply("commit", "model.id" => "transformer.two_winding_tests",
            "nameplate.test.impedance" => "5%")
        @test inspect() == first
        apply("commit", "model.id" => "transformer.two_winding_tests", "nameplate.test.impedance" => "5%",
            "nameplate.test.reference" => "0.63", "nameplate.test.pair" => "primary-secondary",
            "nameplate.test.primary_tap" => "0", "nameplate.test.secondary_tap" => "0")
        @test inspect()["values"]["nameplate.test.impedance"]["value"] == "0.05"
        @test inspect()["values"]["model.id"]["value"] == "transformer.two_winding_tests"
        @test_throws ServiceError apply("commit", "model.id" => "transformer.two_winding")
        apply("undo")
        @test inspect()["values"]["model.id"]["value"] == "transformer.two_winding"
        loading = [Dict("row_id" => "load-1", "primary" => "0.63", "secondary" => "0.53", "tertiary" => "0.1")]
        result = apply("commit", "model.id" => "transformer.three_winding",
            "nameplate.loading" => loading,
            "nameplate.primary.tap_min" => "-2", "nameplate.primary.tap_neutral" => "0",
            "nameplate.primary.tap_max" => "2", "nameplate.primary.tap_step" => "2.5",
            "nameplate.secondary.displacement" => "11", "nameplate.tertiary.displacement" => "1",
            "nameplate.secondary.current" => "0.9 kA",
            "nameplate.tertiary.voltage" => "0.23", "nameplate.tertiary.rating" => "0.1")
        function pins(result)
            symbol = only(filter(s -> s["owner_id"] == "asset.t01", result["drawing_scene"]["symbol_instances"]))
            Dict(pin["id"] => (pin["point"],pin["open"]) for pin in symbol["electrical_ports"])
        end
        @test pins(result)["asset.t01.tertiary"][2]
        @test pins(apply("undo")) == pins(initial)
        @test pins(apply("redo")) == pins(result)
        apply("commit", "nameplate.primary.voltage" => "0.4")
        tied = inspect()
        @test !haskey(tied["values"], "exchange.primary")
        @test_throws ServiceError apply("commit", "nameplate.primary.exchange_end" => "2")
        @test inspect() == tied
        apply("commit", "nameplate.primary.exchange_end" => "2",
            "nameplate.secondary.exchange_end" => "1", "nameplate.tertiary.exchange_end" => "3")
        function check_exchange(doc)
            for (role, number, sequence, clock) in (("tertiary",3,3,2), ("primary",2,2,1), ("secondary",1,1,0))
                @test doc["values"]["exchange.$role"]["value"] ==
                    "End $number · terminal sequence $sequence · clock $clock"
            end
        end
        check_exchange(inspect())
        stepup = apply("commit", "nameplate.secondary.voltage" => "11")
        @test pins(stepup) == pins(result)
        check_exchange(inspect())
        apply("commit", "nameplate.secondary.displacement" => "")
        @test !haskey(inspect()["values"], "exchange.secondary")
        apply("undo")
        check_exchange(inspect())
        @test send("project.save", Dict("project_id" => pid, "base_revision" => revision[]))["saved"]
        send("project.close", Dict("project_id" => pid))
        final = open_project(path).value.project
        after = connections(final)
        @test all(after[key] == value for (key,value) in baseline)
        @test all(after[("tertiary", phase)] == ("open", 3, 3) for phase in ("A","B","C"))
        @test before.graphs.physical_connections == final.graphs.physical_connections
        @test before.drawings.sheets == final.drawings.sheets
        @test before.drawings.routes == final.drawings.routes
        reopened = start()
        pid = reopened["project_id"]
        identity["project_id"] = pid
        @test pins(reopened) == pins(result)
        check_exchange(inspect())
        values = inspect()["values"]
        @test values["nameplate.primary.voltage"]["value"] == "0.4"
        @test values["nameplate.secondary.voltage"]["value"] == "11"
        @test values["model.definition_sha256"]["value"] ==
            AIMORAService._TRANSFORMER_SIGNATURES["transformer.three_winding"]
        @test values["model.id"]["value"] == "transformer.three_winding"
        @test values["model.version"]["value"] == "1.0.0"
        @test values["nameplate.loading"]["value"] == loading
        @test values["nameplate.primary.current"]["value"] == ""
        @test values["nameplate.secondary.current"]["value"] == "900"
        @test values["nameplate.secondary.displacement"]["value"] == "11"
        @test values["nameplate.tertiary.displacement"]["value"] == "1"
        @test values["nameplate.primary.tap_step"]["value"] == "2.5"
        send("project.close", Dict("project_id" => pid))
    end
end
end
