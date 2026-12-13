# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module WindingMetadataTests
using AIMORAService, JSON3, Test

@testset "Incomplete saved windings cannot acquire phases through a voltage edit" begin
    mktempdir() do root
        example = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "AIMORACases",
            "examples", "core", "industrial_feeder", "pump_station.aimora.yaml")
        data = copy(JSON3.read(read(example, String)))
        asset = only(a for a in data[:semantic_views][:assets] if a[:identity][:id] == "asset.t01")
        common = asset[:common]
        index = only(findall(p -> p[:path] == "terminal.primary.phases", common))
        deleteat!(common, index)
        path = joinpath(root, "incomplete.aimora.yaml")
        write(path, JSON3.write(data))
        original = read(path)
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "station.sock"),
            session_token = repeat("a", 64), allowed_roots = [root]))
        send(method, args) = AIMORAService.dispatch_request!(state, string(gensym(:req)), method, args).result
        for attempt in 1:2
            opened = send("project.open", Dict("path" => path, "mode" => "drafting"))
            project = Dict("project_id" => opened["project_id"])
            before = send("project.describe", project)
            identity = merge(project, Dict("asset_id" => "asset.t01"))
            inspect() = send("inspector.describe", merge(identity, Dict("projection_id" => "drawing.overview.T01",
                "view_id" => "model.overview")))
            current = inspect()
            @test occursin("terminal.primary.phases", current["values"]["model.association_issue"]["value"])
            @test !haskey(current["values"], "exchange.primary")
            request = merge(identity, Dict("base_revision" => current["revision"],
                "edits" => [Dict("path" => "nameplate.primary.voltage", "value" => "12")]))
            @test_throws ServiceError send("inspector.commit", request)
            @test inspect() == current
            @test send("project.describe", project) == before
            @test !before["modified"] && !before["can_undo"] && !before["can_redo"]
            send("project.close", project)
            @test read(path) == original
        end
        # Reload a complete binding and add clock fields in the saved representation.
        source = copy(JSON3.read(read(example, String)))
        transformer = only(a for a in source[:semantic_views][:assets] if a[:identity][:id] == "asset.t01")
        properties = transformer[:common]
        function clock(role, n)
            item = deepcopy(only(p for p in properties if p[:path] == "terminal.primary.sequence"))
            item[:path] = "nameplate.$role.displacement"
            item[:value][:value] = n
            return item
        end
        push!(properties, clock("secondary", 11))
        for role in ("primary", "auxiliary", nothing)
            isnothing(role) || push!(properties, clock(role,12))
            write(path, JSON3.write(source))
            bytes = read(path)
            opened = send("project.open", Dict("path"=>path, "mode"=>"drafting"))
            project = Dict("project_id"=>opened["project_id"])
            identity = merge(project, Dict("asset_id"=>"asset.t01"))
            target = merge(identity, Dict("projection_id"=>"drawing.overview.T01","view_id"=>"model.overview"))
            doc = send("inspector.describe", target)
            if isnothing(role)
                @test !haskey(doc["values"], "model.association_issue")
                @test endswith(doc["values"]["exchange.primary"]["value"], "clock 0")
                @test endswith(doc["values"]["exchange.secondary"]["value"], "clock 11")
            else
                @test occursin("nameplate.$role.displacement", doc["values"]["model.association_issue"]["value"])
                @test !any(startswith("exchange."), keys(doc["values"]))
                before = send("project.describe", project)
                request = merge(identity, Dict("base_revision"=>doc["revision"],
                    "edits"=>[Dict("path"=>"nameplate.primary.voltage","value"=>"12")]))
                @test_throws ServiceError send("inspector.commit", request)
                @test send("project.describe", project) == before
                @test send("inspector.describe", target) == doc
                pop!(properties)
            end
            send("project.close", project)
            @test read(path) == bytes
        end
    end
end
end
