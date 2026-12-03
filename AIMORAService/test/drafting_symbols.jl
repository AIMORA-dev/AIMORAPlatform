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
