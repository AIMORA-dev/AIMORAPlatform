# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAProject
using Test
include("semantic_symbol_fixture.jl")

@testset "canonical semantic symbols enter the Julia drawing scene" begin
    fixture = semantic_symbol_fixture()
    project = fixture.project
    asset = fixture.asset
    projection = fixture.projection
    drawing_view_id = fixture.drawing_view_id

    scene = mktempdir() do directory
        destination = joinpath(directory, "semantic-symbol.aimora.yaml")
        saved = save_project(destination, project)
        @test saved.value !== nothing
        opened = open_project(destination)
        @test opened.value !== nothing
        @test opened.value.project.asset_library.assets == project.asset_library.assets
        @test opened.value.project.graphs.view_projections == project.graphs.view_projections
        AIMORAService._drafting_scene(opened.value.project, drawing_view_id, ServiceLimits())
    end
    @test isempty(scene["unsupported_owner_ids"])
    @test isempty(scene["items"])
    @test length(scene["symbol_geometries"]) == 1
    @test length(scene["symbol_instances"]) == 1
    geometry = only(scene["symbol_geometries"])
    instance = only(scene["symbol_instances"])
    @test geometry["symbol_id"] == "transformer.two_winding"
    @test geometry["content_sha256"] ==
          "d194ded22c53647033bf236493c41908e554ae404ecf09784233225c59f49552"
    @test instance["owner_id"] == asset.identity.id.value
    @test instance["projection_id"] == projection.identity.id.value
    @test instance["transform"] ≈ [0.0, 1.5, -1.5, 0.0, 25.0, 40.0]
end

@testset "split project sessions are isolated by canonical path" begin
    mktempdir() do root
        first_dir = joinpath(root, "first")
        second_dir = joinpath(root, "second")
        bad_dir = joinpath(root, "bad")
        @test save_project_directory(first_dir, semantic_symbol_fixture().project).value !== nothing
        cp(first_dir, second_dir)
        cp(first_dir, bad_dir)
        first_path = joinpath(first_dir, "project.aimora.yaml")
        second_path = joinpath(second_dir, "project.aimora.yaml")
        bad_path = joinpath(bad_dir, "project.aimora.yaml")
        snapshot(directory) = Dict(relpath(joinpath(folder, file), directory) => read(joinpath(folder, file))
            for (folder, _, files) in walkdir(directory) for file in files)
        original = snapshot(first_dir)
        @test snapshot(second_dir) == original

        state = AIMORAService.ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "isolated-projects.sock"), session_token = repeat("s", 64),
            allowed_roots = [root]))
        request(method, parameters) =
            AIMORAService.dispatch_request!(state, method, method, parameters).result
        open_drawing(path) = request("project.open", Dict("path" => path, "mode" => "drafting"))
        describe(id) = request("project.describe", Dict("project_id" => id))
        close_project(id) = request("project.close", Dict("project_id" => id))
        function draw_line(opened, name, x)
            request("semantic.commit", Dict{String,Any}(
                "project_id" => opened["project_id"], "base_revision" => opened["revision"],
                "transaction_id" => name, "operation" => "draw.line", "semantic_ids" => String[],
                "points" => [[x, 0], [x + 5, 15]], "attributes" => Dict{String,Any}()))
        end
        save(id, edited) = request("project.save", Dict(
            "project_id" => id, "base_revision" => edited["revision"]))

        first_open = open_drawing(first_path)
        second_open = open_drawing(second_path)
        first_id = first_open["project_id"]
        second_id = second_open["project_id"]
        @test first_id != second_id
        @test first_open["revision"] == second_open["revision"]
        @test first_open["drawing_scene"] == second_open["drawing_scene"]

        first_edit = draw_line(first_open, "first-line", 10)
        @test first_edit["status"] == "accepted"
        @test open_drawing(joinpath(first_dir, "..", "first", "project.aimora.yaml")) == describe(first_id)
        @test describe(first_id)["can_undo"]
        @test describe(second_id) == second_open
        @test save(first_id, first_edit)["saved"]
        @test snapshot(second_dir) == original
        first_saved = snapshot(first_dir)
        @test first_saved["views/drawings.yaml"] != original["views/drawings.yaml"]
        @test all(first_saved[key] == bytes for (key, bytes) in original if key != "views/drawings.yaml")

        second_edit = draw_line(second_open, "second-line", 30)
        @test second_edit["status"] == "accepted"
        @test save(second_id, second_edit)["saved"]
        @test snapshot(first_dir) == first_saved
        second_saved = snapshot(second_dir)
        @test second_saved["views/drawings.yaml"] != first_saved["views/drawings.yaml"]
        @test all(second_saved[key] == bytes for (key, bytes) in original if key != "views/drawings.yaml")

        existing = Dict(id => describe(id) for id in (first_id, second_id))
        bad_ref = request("project.open", Dict("path" => bad_path))
        bad_id = bad_ref["project_id"]
        old_bad_record = state.projects[bad_id]
        rm(joinpath(bad_dir, "views", "drawings.yaml"))
        open(bad_path, "a") do io
            write(io, "\n")
        end
        @test_throws ServiceError open_drawing(bad_path)
        @test state.projects[bad_id] === old_bad_record
        @test !haskey(state.semantic_edit_providers, bad_id)
        @test all(describe(id) == prior for (id, prior) in existing)

        open(first_path, "a") do io
            write(io, "\n")
        end
        @test_throws ServiceError open_drawing(first_path)
        @test_throws ServiceError save(first_id, first_edit)
        @test describe(first_id) == existing[first_id]
        write(first_path, first_saved["project.aimora.yaml"])

        @test close_project(first_id)["closed"]
        @test_throws ServiceError describe(first_id)
        @test describe(second_id) == existing[second_id]
        @test open_drawing(first_path)["drawing_scene"] == first_edit["drawing_scene"]
        @test close_project(second_id)["closed"]
        @test open_drawing(second_path)["drawing_scene"] == second_edit["drawing_scene"]
        @test snapshot(first_dir) == first_saved
        @test snapshot(second_dir) == second_saved
    end
end
