# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingInspectionTests

using AIMORAProject, Test
using AIMORAService: ServiceConfiguration, ServiceError, ServiceState, dispatch_request!
include("semantic_symbol_fixture.jl")

@testset "Ordinary drafting inspection resolves the current canonical selection" begin
    fixture = semantic_symbol_fixture()
    mktempdir() do directory
        path = joinpath(directory, "registered")
        @test save_project_directory(path, fixture.project).value !== nothing
        root = joinpath(path, "project.aimora.yaml")
        project_bytes = read(root)
        service = ServiceState(ServiceConfiguration(endpoint = joinpath(directory, "inspector.sock"),
            session_token = repeat("a", 64), allowed_roots = [directory]))
        function dispatch(method, parameters)
            return dispatch_request!(service, string(gensym(:inspect)), method, parameters).result
        end
        opened = dispatch("project.open", Dict("path" => root, "mode" => "drafting"))
        symbol = only(opened["drawing_scene"]["symbol_instances"])
        targets = Dict("project_id" => opened["project_id"], "asset_id" => symbol["owner_id"],
            "projection_id" => symbol["projection_id"], "view_id" => opened["drawing_view_id"])
        described = dispatch("inspector.describe", targets)
        @test described["identity"]["asset_id"] == fixture.asset.identity.id.value
        @test described["identity"]["projection_id"] == fixture.projection.identity.id.value
        @test described["revision"] == "1"
        @test described["values"]["asset.id"]["value"] == fixture.asset.identity.id.value
        @test described["values"]["rating.nameplate.rating"]["value"] == "1e2 MVA"
        @test described["values"]["asset.catalogue"]["value"] ==
            "aimora://catalog/system/transformer.two_winding@1.0.0"
        @test all(field -> field["read_only"],
            [field for section in described["sections"] for field in section["fields"]])
        @test_throws ServiceError dispatch("inspector.describe",
            merge(targets, Dict("projection_id" => "drawing.projection.unknown")))
        @test_throws ServiceError dispatch("inspector.commit", Dict(
            "project_id" => opened["project_id"], "asset_id" => symbol["owner_id"],
            "base_revision" => described["revision"],
            "edits" => [Dict("path" => "asset.id", "value" => "different.asset")]))
        moved = dispatch("semantic.commit", Dict(
            "project_id" => opened["project_id"], "base_revision" => opened["revision"],
            "transaction_id" => "move-inspected-equipment", "operation" => "modify.move",
            "semantic_ids" => [symbol["owner_id"]], "points" => [[0, 0], [4, 8]],
            "attributes" => Dict{String,Any}()))
        @test moved["status"] == "accepted"
        @test dispatch("inspector.describe", targets)["revision"] == "2"
        @test read(root) == project_bytes
        dispatch("project.close", Dict("project_id" => opened["project_id"]))
        @test_throws ServiceError dispatch("inspector.describe", targets)
        dispatch("project.open", Dict("path" => root, "mode" => "drafting"))
        reopened = dispatch("inspector.describe", targets)
        @test reopened["identity"] == described["identity"]
        @test reopened["values"] == described["values"]
    end
end

end
