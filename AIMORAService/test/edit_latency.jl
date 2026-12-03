# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAService, AIMORAProject, Test
using Profile

function measure_edit_latency(extra_segments::Int; samples::Int = 20, profile_edits::Bool = false,
    profile_setup::Bool = false, profile_allocations::Bool = false)
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "latency.sock"),
            session_token = repeat("l", 64), allowed_roots = [root]))
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => joinpath(root, "latency.aimora.yaml"), "name" => "Edit latency fixture")).result
        revision = opened["revision"]
        serial = 0
        function edit(operation, owners, points; attributes = Dict{String,Any}())
            serial += 1
            response = AIMORAService.dispatch_request!(state, "latency-$serial", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision,
                    "transaction_id" => "latency-$serial", "operation" => operation,
                    "semantic_ids" => owners, "points" => points, "attributes" => attributes)).result
            response["status"] == "accepted" || error("Edit did not execute")
            revision = response["revision"]
            return response
        end
        owners = Pair{String,String}[]
        for (operation, points, attributes) in (
            ("draw.line", [[0., 0.], [50., 0.]], Dict{String,Any}()),
            ("draw.polyline", [[0., 10.], [50., 10.], [50., 30.]], Dict{String,Any}()),
            ("draw.circle", [[100., 100.], [120., 100.]], Dict{String,Any}()),
            ("draw.ellipse", [[150., 100.], [200., 130.]], Dict{String,Any}()),
            ("draw.text", [[0., 100.]], Dict{String,Any}("text" => "Engineering note\nSecond paragraph")))
            response = edit(operation, String[], points; attributes)
            push!(owners, operation => only(response["changed_owner_ids"]))
        end
        if extra_segments > 0
            setup_points = [[Float64(index), 200.] for index in 0:extra_segments]
            setup_seconds = @elapsed if profile_setup
                Profile.@profile edit("draw.line", String[], setup_points)
            else
                edit("draw.line", String[], setup_points)
            end
            println("SETUP segments=$extra_segments seconds=$setup_seconds")
        end
        describe() = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => opened["project_id"])).result["drawing_scene"]
        original = describe()
        println("FIXTURE extra_segments=$extra_segments items=$(length(original["items"])) samples=$samples")
        if samples == 0
            @test length(original["items"]) == length(owners) + extra_segments
            return
        end
        for (operation, owner) in owners
            cold = @timed edit("modify.move", [owner], [[0., 0.], [1., 0.]])
            edit("edit.undo", String[], Any[])
            timings = Float64[]
            allocations = Int[]
            for _ in 1:samples
                measured = if profile_allocations
                    Profile.Allocs.@profile sample_rate = 0.01 @timed edit("modify.move", [owner], [[0., 0.], [1., 0.]])
                elseif profile_edits
                    Profile.@profile @timed edit("modify.move", [owner], [[0., 0.], [1., 0.]])
                else
                    @timed edit("modify.move", [owner], [[0., 0.], [1., 0.]])
                end
                push!(timings, measured.time * 1000)
                push!(allocations, measured.bytes)
            end
            for _ in 1:samples
                edit("edit.undo", String[], Any[])
            end
            @test describe() == original
            sort!(timings)
            println("EDIT owner=$operation first_ms=$(cold.time * 1000) median_ms=$(timings[cld(samples, 2)]) p95_ms=$(timings[ceil(Int, samples * 0.95)]) max_ms=$(last(timings)) mean_bytes=$(sum(allocations) / samples)")
        end
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    @testset "canonical edit latency fixtures preserve exact history" begin
        if ARGS == ["--profile-allocations"]
            Profile.Allocs.clear()
            measure_edit_latency(250; samples = 3, profile_allocations = true)
            allocation_sites = Dict{String,Int}()
            allocation_types = Dict{String,Int}()
            for allocation in Profile.Allocs.fetch().allocs
                type_name = string(allocation.type)
                allocation_types[type_name] = get(allocation_types, type_name, 0) + allocation.size
                owner = findfirst(frame -> occursin("AIMORAProject", string(frame.file)) ||
                    occursin("AIMORAService", string(frame.file)), allocation.stacktrace)
                if !isnothing(owner)
                    frame = allocation.stacktrace[owner]
                    site = string(frame.file, ":", frame.line)
                    allocation_sites[site] = get(allocation_sites, site, 0) + allocation.size
                end
            end
            println("ALLOCATION_PROFILE sampled_bytes_only=true sample_rate=0.01 timings_perturbed=true")
            for (category, values) in (("site", allocation_sites), ("type", allocation_types))
                ordered = sort!(collect(values); by = pair -> (-last(pair), first(pair)))
                for (name, bytes) in Iterators.take(ordered, 15)
                    println("ALLOCATION category=$category sampled_bytes=$bytes owner=$name")
                end
            end
        elseif ARGS == ["--profile-setup"]
            Profile.clear()
            measure_edit_latency(250; samples = 0, profile_setup = true)
            Profile.print(format = :flat, sortedby = :count, mincount = 20)
        elseif ARGS == ["--profile"]
            Profile.clear()
            measure_edit_latency(250; samples = 3, profile_edits = true)
            Profile.print(format = :flat, sortedby = :count, mincount = 20)
        else
            isempty(ARGS) || error("Usage: edit_latency.jl [--profile|--profile-setup|--profile-allocations]")
            measure_edit_latency(0)
            measure_edit_latency(250)
        end
    end
    println("EDIT_LATENCY_MEASUREMENTS_COMPLETE")
end
