# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module IndustrialEquipmentTests
using AIMORAProject, AIMORAService, JSON3, Test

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

function check_editors(doc)
    fields = [f for section in doc["sections"] for f in section["fields"]]
    for option in doc["model_options"]
        schema = AIMORAService._EQUIPMENT_MODELS[option["id"]]
        @test Set(f["field"] for f in option["required"]) == Set(schema["required"])
        @test length(option["paths"]) == length(schema["fields"])
        for (path,spec) in zip(option["paths"],schema["fields"])
            field = only(f for f in fields if f["path"] == path)
            @test !field["read_only"]
            @test haskey(doc["values"],path)
            unit = get(spec,"unit","")
            @test occursin(unit == "1" ? "pu" : unit,field["label"])
        end
    end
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
        check_editors(first)
        @test first["values"]["model.version"]["value"] == "1.0.0"
        @test first["values"]["model.definition_sha256"]["value"] ==
            AIMORAService._MODEL_SIGNATURES["transformer.two_winding"]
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
        options = Dict(option["id"] => option for option in first["model_options"])
        @test options["transformer.two_winding"]["geometry_id"] ==
            options["transformer.two_winding_tests"]["geometry_id"]
        preview = options["transformer.three_winding"]
        @test preview["geometry_id"] != options["transformer.two_winding"]["geometry_id"]
        @test preview["snap_role"] == "primary"
        @test !haskey(pins(initial), "asset.t01.tertiary")
        a, b, c, d, x, y = preview["projection_transform"]
        for (role, (u,v)) in zip(preview["terminals"], preview["terminal_points"])
            @test [a*u + c*v + x, b*u + d*v + y] ≈ pins(result)["asset.t01." * role][1]
        end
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
        original = inspect()
        @test_throws ServiceError apply("commit","nameplate.test_pt.reference"=>"0.1",
            "nameplate.test_pt.impedance"=>"5%","nameplate.test_pt.load_loss"=>"5001")
        @test_throws ServiceError apply("commit","nameplate.excitation.current"=>"0.2",
            "nameplate.excitation.reference"=>"0.1","nameplate.excitation.loss"=>"201")
        @test_throws ServiceError apply("commit","nameplate.secondary.ground_resistance"=>"10")
        @test inspect() == original
        saturation = [Dict("row_id"=>"pt1","line_kV"=>"10","current_A"=>"1.5"),
            Dict("row_id"=>"pt2","line_kV"=>"11","current_A"=>"2.1")]
        taps = [Dict("row_id"=>"tap1","position"=>"-1","signed_ratio"=>"0.975"),
            Dict("row_id"=>"tap2","position"=>"0","signed_ratio"=>"1")]
        apply("commit","nameplate.test_pt.reference"=>"0.1","nameplate.test_pt.impedance"=>"5%",
            "nameplate.test_pt.load_loss"=>"500","nameplate.test_pt.source"=>"Synthetic input",
            "nameplate.test_st.frequency"=>"50","nameplate.test.primary_voltage"=>"0.4",
            "nameplate.excitation.current"=>"0.2","nameplate.excitation.reference"=>"0.1",
            "nameplate.excitation.loss"=>"110","nameplate.saturation"=>saturation,
            "nameplate.secondary.grounding"=>"impedance","nameplate.secondary.ground_resistance"=>"10",
            "nameplate.primary.temperature"=>"75","nameplate.control.winding"=>"primary",
            "nameplate.control.delay"=>"2","nameplate.tap_schedule"=>taps)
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
            AIMORAService._MODEL_SIGNATURES["transformer.three_winding"]
        @test values["model.id"]["value"] == "transformer.three_winding"
        @test values["model.version"]["value"] == "1.1.0"
        @test values["nameplate.loading"]["value"] == loading
        @test values["nameplate.saturation"]["value"] == saturation
        @test values["nameplate.tap_schedule"]["value"] == taps
        for (field,input) in (("test_pt.impedance","0.05"),("test_pt.load_loss","500"),
                ("test_pt.source","Synthetic input"),("test_st.frequency","50"),("test.primary_voltage","0.4"),
                ("primary.temperature","75"),("control.delay","2"),("excitation.loss","110"),
                ("secondary.ground_resistance","10"))
            @test values["nameplate." * field]["value"] == input
        end
        @test values["nameplate.primary.current"]["value"] == ""
        @test values["nameplate.secondary.current"]["value"] == "900"
        @test values["nameplate.secondary.displacement"]["value"] == "11"
        @test values["nameplate.tertiary.displacement"]["value"] == "1"
        @test values["nameplate.primary.tap_step"]["value"] == "2.5"
        revision[] = reopened["revision"]
        function transform(op, points = []; attrs = Dict())
            reply = send("semantic.commit", Dict("project_id" => pid, "base_revision" => revision[],
                "transaction_id" => string(gensym(:transform)), "operation" => op,
                "semantic_ids" => isempty(points) ? String[] : ["asset.t01"],
                "points" => points, "attributes" => attrs))
            @test reply["status"] == "accepted"
            @test reply["selected_equipment_id"] == "asset.t01"
            revision[] = reply["revision"]
            return reply
        end
        function issued()
            sheets = send("project.describe", Dict("project_id" => pid, "base_revision" => revision[],
                "sheet_range" => Dict("first" => 1, "last" => 2)))["pages"]
            @test length(sheets) == 2
            return [only(page["scene"]["paper"]["viewports"])["model"] for page in sheets]
        end
        panel = last(issued())
        function check_geometry(response, center, factor)
            pages = issued()
            @test last(pages) == panel
            for scene in (response["drawing_scene"], pages[1])
                ports = pins(Dict("drawing_scene" => scene))
                @test length(ports) == 3
                for (id, (xy, unused)) in pins(reopened)
                    expected = center .+ factor .* (xy .- [110, 278])
                    @test ports[id] == (expected, unused)
                    unused && continue
                    node = endswith(id, ".primary") ? "node.primary" : "node.lv"
                    @test any(row -> get(row, "electrical_node", "") == node &&
                        row["points"][1] == expected, scene["items"])
                end
                tag = only(row for row in scene["items"] if get(row, "text", "") == "T01")
                @test only(tag["points"]) == center .+ factor .* [17, -2]
            end
        end
        scale() = transform("modify.scale", [[110,278]]; attrs = Dict("factor" => "1.5"))
        original_pages = issued()
        original_inspector = inspect()
        for factor in ("0", "2.8", "3.0")
            @test_throws ServiceError transform("modify.scale", [[110,278]]; attrs = Dict("factor" => factor))
            @test inspect() == original_inspector
            @test issued() == original_pages
        end
        check_geometry(scale(), [110,278], 1.5)
        check_geometry(transform("edit.undo"), [110,278], 1)
        check_geometry(transform("edit.redo"), [110,278], 1.5)
        check_geometry(transform("modify.move", [[0,0],[4,2]]), [114,280], 1.5)
        check_geometry(scale(), [116,281], 2.25)
        check_geometry(transform("edit.undo"), [114,280], 1.5)
        check_geometry(transform("edit.redo"), [116,281], 2.25)
        @test send("project.save", Dict("project_id" => pid, "base_revision" => revision[]))["saved"]
        send("project.close", Dict("project_id" => pid))
        resized = start()
        pid = resized["project_id"]
        revision[] = resized["revision"]
        check_geometry(resized, [116,281], 2.25)
        restored = open_project(path).value.project
        @test connections(restored) == after
        @test canonical_asset(restored, ProjectId("asset.t01")) == canonical_asset(final, ProjectId("asset.t01"))
        send("project.close", Dict("project_id" => pid))
    end
end
@testset "Saved transformer definition versions require explicit transitions" begin
    # Use the frozen definition digests independently of the current resolver.
    for (model, fingerprint, inputs) in (
            ("transformer.two_winding_tests", "d7ff095069ab0353125064f496f59854a635c569a3870d819e25c0257ee03476",
                ["test.impedance" => "0.05", "test.reference" => "0.63", "test.pair" => "primary-secondary",
                 "test.primary_tap" => "0", "test.secondary_tap" => "0"]),
            ("transformer.three_winding", "163f34a60743ff35eb4cfddf931a33ae6af7f74757ad1ea9bd8dd7bdb0e41663",
                ["tertiary.voltage" => "0.23", "tertiary.rating" => "0.1"]))
        mktempdir() do root
            path = cp(example, joinpath(root, "legacy.aimora.yaml"))
            chmod(path, 0o600)
            state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "legacy.sock"),
                session_token = repeat("a",64), allowed_roots = [root]))
            send(method, args) = AIMORAService.dispatch_request!(state, string(gensym(:req)), method, args).result
            start() = send("project.open", Dict("path" => path, "mode" => "drafting"))
            opened = start()
            identity = Dict("project_id" => opened["project_id"], "asset_id" => "asset.t01")
            inspect() = send("inspector.describe", merge(identity, Dict("projection_id" => "drawing.overview.T01",
                "view_id" => "model.overview")))
            function apply(method, edits...)
                req = Dict{String,Any}(identity..., "base_revision" => inspect()["revision"])
                isempty(edits) || (req["edits"] = [Dict("path" => k, "value" => v) for (k,v) in edits])
                response = send("inspector." * method, req)
                @test response["status"] == "accepted"
                return response
            end
            function save_close(reply)
                @test send("project.save", Dict("project_id" => identity["project_id"],
                    "base_revision" => reply["drawing_revision"]))["saved"]
                send("project.close", Dict("project_id" => identity["project_id"]))
            end
            @test inspect()["values"]["model.definition_sha256"]["value"] ==
                "b5ec0427fb159fb3cf0d63b7091045d2413832c9c1520d9c969b6337299f03bd"
            save_close(apply("commit", "model.id" => model, ("nameplate." * key => value for (key,value) in inputs)...))
            # Both versions share these original input paths and port associations.
            data = copy(JSON3.read(read(path, String)))
            asset = only(a for a in data[:semantic_views][:assets] if a[:identity][:id] == "asset.t01")
            for (key, value) in (("model.version", "1.0.0"), ("model.definition_sha256", fingerprint))
                only(item for item in asset[:common] if item[:path] == key)[:value][:value] = value
            end
            write(path, JSON3.write(data))
            bytes = read(path)
            old = start()
            identity["project_id"] = old["project_id"]
            function check_version(version, digest)
                doc = inspect()
                opt = only(option for option in doc["model_options"] if option["id"] == model)
                @test opt["version"] == doc["values"]["model.version"]["value"] == version
                @test opt["definition_sha256"] == doc["values"]["model.definition_sha256"]["value"] == digest
                @test ("nameplate.saturation" in opt["paths"]) == (version == "1.1.0")
                for (key,value) in inputs
                    @test doc["values"]["nameplate." * key]["value"] == value
                end
            end
            check_version("1.0.0", fingerprint)
            @test !old["modified"] && read(path) == bytes
            @test_throws ServiceError apply("commit", "nameplate.excitation.loss" => "100")
            @test_throws ServiceError apply("commit", "model.version" => "2.0.0")
            apply("commit", "nameplate.primary.voltage" => "10")
            check_version("1.0.0", fingerprint)
            upgraded = apply("commit", "model.version" => "1.1.0")
            @test upgraded["drawing_scene"]["symbol_instances"] == old["drawing_scene"]["symbol_instances"]
            check_version("1.1.0", AIMORAService._MODEL_SIGNATURES[model])
            apply("undo")
            check_version("1.0.0", fingerprint)
            save_close(apply("redo"))
            identity["project_id"] = start()["project_id"]
            check_version("1.1.0", AIMORAService._MODEL_SIGNATURES[model])
            @test inspect()["values"]["nameplate.primary.voltage"]["value"] == "10"
            if model == "transformer.two_winding_tests"
                # The two-winding pair selector is retired explicitly. The primary/secondary
                # test data remain attached to that named pair on the three-winding model.
                earlier = connections(open_project(path).value.project)
                switch = ["model.id" => "transformer.three_winding",
                    "nameplate.tertiary.voltage" => "0.23", "nameplate.tertiary.rating" => "0.1"]
                @test_throws ServiceError apply("commit", switch...)
                check_version("1.1.0", AIMORAService._MODEL_SIGNATURES[model])
                save_close(apply("commit", switch..., "nameplate.test.pair" => ""))
                identity["project_id"] = start()["project_id"]
                changed = inspect()["values"]
                @test changed["model.id"]["value"] == "transformer.three_winding"
                @test changed["model.version"]["value"] == "1.1.0"
                for (key,value) in inputs
                    key == "test.pair" && continue
                    @test changed["nameplate." * key]["value"] == value
                end
                later = connections(open_project(path).value.project)
                @test all(later[key] == value for (key,value) in earlier)
                for phase in ("A","B","C")
                    @test later[("primary", phase)] == ("node.primary", 1, 2)
                    @test later[("secondary", phase)] == ("node.lv", 2, 1)
                    @test later[("tertiary", phase)] == ("open", 3, 3)
                end
            end
            send("project.close", Dict("project_id" => identity["project_id"]))
        end
    end
end

include("fixed_nameplates.jl")
end
