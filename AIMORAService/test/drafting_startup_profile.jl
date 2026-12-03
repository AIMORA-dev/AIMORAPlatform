# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const package_load_started = time_ns()
using AIMORAService
using AIMORAProject
using JSON3
const package_load_seconds = (time_ns() - package_load_started) / 1.0e9

function profile_drafting_startup()
    mktempdir() do root
        setup_started = time_ns()
        configuration = ServiceConfiguration(endpoint = joinpath(root, "startup-profile.sock"),
            session_token = repeat("s", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "startup-profile.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict{String,Any}("path" => path, "name" => "Drafting startup profile")).result
        setup_seconds = (time_ns() - setup_started) / 1.0e9
        project_id = opened["project_id"]
        revision = opened["revision"]
        timings = NamedTuple{(:operation, :seconds),Tuple{String,Float64}}[]
        selection = String[]
        for (index, (operation, points)) in enumerate((
            ("draw.circle", [[10.0, 20.0], [15.0, 20.0]]),
            ("draw.ellipse", [[30.0, 40.0], [50.0, 50.0]]),
            ("modify.move", [[0.0, 0.0], [1.0, 0.0]]),
            ("edit.undo", Vector{Float64}[]),
            ("edit.redo", Vector{Float64}[]),
            ("modify.erase", Vector{Float64}[]),
            ("edit.undo", Vector{Float64}[])))
            ids = startswith(operation, "modify.") ? selection : String[]
            parameters = Dict{String,Any}("project_id" => project_id,
                "base_revision" => revision, "transaction_id" => "startup-profile-$(index)",
                "operation" => operation, "semantic_ids" => ids, "points" => points,
                "attributes" => Dict{String,Any}())
            started = time_ns()
            response = AIMORAService.dispatch_request!(state, "edit-$(index)",
                "semantic.commit", parameters).result
            push!(timings, (operation = operation, seconds = (time_ns() - started) / 1.0e9))
            response["status"] == "accepted" || error("Drafting profile transaction was rejected")
            revision = response["revision"]
            startswith(operation, "draw.") && append!(selection, response["changed_owner_ids"])
        end
        started = time_ns()
        AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict{String,Any}("project_id" => project_id, "base_revision" => revision))
        saved_scene = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict{String,Any}("project_id" => project_id)).result["drawing_scene"]
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
            Dict{String,Any}("path" => path, "mode" => "drafting")).result
        reopened["drawing_scene"] == saved_scene || error("Drafting profile reopen changed the scene")
        persistence_seconds = (time_ns() - started) / 1.0e9
        println(JSON3.write((julia_version = string(VERSION),
            threads = Threads.nthreads(), package_load_seconds = package_load_seconds,
            create_seconds = setup_seconds, transactions = timings,
            save_reopen_seconds = persistence_seconds)))
    end
end

profile_drafting_startup()
