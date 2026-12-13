# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module ProjectCreationTests
using AIMORAService
using AIMORAProject
using Test
using UUIDs

@testset "generated drawing project identities accept every UUID leading digit" begin
    ids = ProjectId[]
    for digit in "0123456789abcdef"
        identity = UUID(string(digit) * "0000000-0000-4000-8000-000000000001")
        id = AIMORAService._new_drawing_project_id(identity)
        @test startswith(id.value, "project.p")
        @test id.value == "project.p" * replace(string(identity), "-" => "")
        push!(ids, id)
    end
    @test length(unique(ids)) == 16
end

@testset "service creates an empty editable drawing without replacing existing files" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "service.sock"),
            session_token = repeat("d", 64), allowed_roots = [root]))
        path = joinpath(root, "new.aimora.yaml")
        request = Dict("path" => path, "name" => "New Drawing")
        created = AIMORAService.dispatch_request!(state, "create-drawing", "project.create", request)
        @test created.result["can_save"]
        @test !created.result["modified"]
        @test !created.result["can_undo"] && !created.result["can_redo"]
        @test isempty(created.result["drawing_scene"]["items"])
        @test isfile(path)
        original = read(path)
        loaded = open_project(path)
        @test !isnothing(loaded.value)
        @test loaded.value.project.metadata.name == "New Drawing"
        @test isempty(loaded.value.project.records)
        @test_throws ServiceError AIMORAService.dispatch_request!(state, "create-existing", "project.create", request)
        @test read(path) == original
        @test length(state.projects) == 1
        invalid = Dict("path" => joinpath(root, "wrong.txt"), "name" => "Wrong extension")
        @test_throws ServiceError AIMORAService.dispatch_request!(state, "create-wrong-extension", "project.create", invalid)
        @test !ispath(invalid["path"])
        overwrite_request = Dict{String,Any}("path" => path, "name" => "Replacement", "overwrite" => true)
        @test_throws ServiceError AIMORAService.dispatch_request!(state, "create-with-overwrite", "project.create", overwrite_request)
        @test read(path) == original
        limited_state = AIMORAService.ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "limited.sock"), session_token = repeat("e", 64),
            allowed_roots = [root], limits = ServiceLimits(max_project_bytes = 1)))
        limited_path = joinpath(root, "over-budget.aimora.yaml")
        limited_request = Dict("path" => limited_path, "name" => "Over budget")
        @test_throws ServiceError AIMORAService.dispatch_request!(limited_state,
            "create-over-budget", "project.create", limited_request)
        @test !ispath(limited_path)
        @test isempty(limited_state.projects)
        @test isempty(limited_state.semantic_edit_providers)
    end
end

@testset "new circuit exposes supported placement and retains equipment identity" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "study.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        send(method, parameters) =
            AIMORAService.dispatch_request!(state, string(gensym(:equipment)), method, parameters).result
        path = joinpath(root, "circuit.aimora.yaml")
        opened = send("project.create", Dict("path" => path, "name" => "Untitled circuit", "mode" => "circuit"))
        project_id = opened["project_id"]
        resistor = "aimora://catalog/system/passive.resistor@1.0.0"
        transformer = "aimora://catalog/system/transformer.two_winding@1.0.0"
        @test opened["equipment_library"][resistor]["available"]
        @test !opened["equipment_library"][transformer]["available"]
        @test !opened["can_run_transient"]
        @test occursin("step voltage source", opened["transient_readiness"])
        function edit(operation, revision; entry = nothing)
            return send("semantic.commit", Dict(
                "project_id" => project_id, "base_revision" => revision,
                "transaction_id" => string(gensym(:equipment)), "operation" => operation,
                "semantic_ids" => isnothing(entry) ? [] : [entry],
                "points" => isnothing(entry) ? [] : [[10, 20]],
                "attributes" => isnothing(entry) ? Dict() : Dict("catalog_id" => entry, "assembly" => false)))
        end
        @test_throws ServiceError edit("equipment.place", opened["revision"]; entry = transformer)
        hidden = send("semantic.commit", Dict("project_id" => project_id,
            "base_revision" => opened["revision"], "transaction_id" => "hide-default",
            "operation" => "layer.update", "semantic_ids" => [], "points" => [],
            "attributes" => Dict("layer_id" => opened["drawing_layer_id"],
                "name" => "Circuit", "visible" => false, "printable" => true)))
        @test !hidden["equipment_library"][resistor]["available"]
        @test occursin("Circuit", hidden["equipment_library"][resistor]["reason"])
        @test !("conductor.connect" in hidden["edit_operations"])
        @test_throws ServiceError edit("equipment.place", hidden["revision"]; entry = resistor)
        shown = edit("edit.undo", hidden["revision"])
        @test shown["equipment_library"][resistor]["available"]
        @test "conductor.connect" in shown["edit_operations"]
        placed = edit("equipment.place", shown["revision"]; entry = resistor)
        @test placed["can_undo"] && !placed["can_run_transient"]
        @test only(placed["equipment"])["name"] == "R1"
        instance = only(placed["drawing_scene"]["symbol_instances"])
        @test length(instance["electrical_ports"]) == 2
        undone = edit("edit.undo", placed["revision"])
        @test isempty(undone["equipment"]) && !undone["modified"]
        redone = edit("edit.redo", undone["revision"])
        @test redone["equipment"] == placed["equipment"]
        @test redone["drawing_scene"] == placed["drawing_scene"]
        @test send("project.save", Dict("project_id" => project_id,
            "base_revision" => redone["revision"]))["saved"]
        send("project.close", Dict("project_id" => project_id))
        reopened = send("project.open", Dict("path" => path, "mode" => "drafting"))
        @test reopened["equipment"] == redone["equipment"]
        @test reopened["drawing_scene"] == redone["drawing_scene"]
        @test !reopened["modified"]

        cable = edit("equipment.place", reopened["revision"];
            entry = "aimora://catalog/system/network.cable@1.0.0")
        row = only(filter(r -> r["name"] == "W1", cable["equipment"]))
        inspected = send("inspector.describe", Dict("project_id" => project_id,
            "asset_id" => row["owner_id"], "projection_id" => row["projection_id"],
            "view_id" => reopened["drawing_view_id"]))
        @test inspected["values"]["rating.electrical.length"]["value"] == "100"
        @test !cable["can_run_transient"]
        function rename(value, revision = inspected["revision"])
            send("inspector.commit", Dict("project_id" => project_id, "asset_id" => row["owner_id"],
                "base_revision" => revision, "edits" => [Dict("path" => "asset.name", "value" => value)]))
        end
        for invalid in ("r1", "two\nlines", " padded", "x"^65)
            @test_throws ServiceError rename(invalid)
        end
        changed = rename("F-06")
        @test_throws ServiceError rename("STALE")
        @test any(item -> item["name"] == "F-06" && item["owner_id"] == row["owner_id"], changed["equipment"])
        @test any(item -> startswith(get(item, "text", ""), "F-06"), changed["drawing_scene"]["items"])
        undo = edit("edit.undo", changed["drawing_revision"])
        @test undo["equipment"] == cable["equipment"]
        redo = edit("edit.redo", undo["revision"])
        @test redo["equipment"] == changed["equipment"]
        feeder = redo
        for (symbol, tag, roles) in (("power.busbar", "B1", ["right"]),
                ("switching.circuit_breaker", "Q1", ["incoming", "outgoing"]),
                ("load.static", "L1", ["supply"]))
            entry = "aimora://catalog/system/$symbol@1.0.0"
            @test opened["equipment_library"][entry]["available"]
            feeder = edit("equipment.place", feeder["revision"]; entry)
            @test !feeder["can_run_transient"]
            device = only(filter(r -> r["name"] == tag, feeder["equipment"]))
            scene = feeder["drawing_scene"]
            instance = only(filter(r -> r["owner_id"] == device["owner_id"], scene["symbol_instances"]))
            @test [p["label"] for p in instance["electrical_ports"]] == [tag * " · " * role for role in roles]
            @test all(p -> p["open"], instance["electrical_ports"])
            @test any(item -> startswith(get(item, "text", ""), tag * " · ") &&
                endswith(item["text"], "visual only"), scene["items"])
        end
        @test send("project.save", Dict("project_id" => project_id, "base_revision" => feeder["revision"]))["saved"]
        send("project.close", Dict("project_id" => project_id))
        @test send("project.open", Dict("path" => path, "mode" => "drafting"))["equipment"] == feeder["equipment"]
    end
end

end
