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


@testset "Compact inspection rating shares canonical save and history" begin
    fixture = semantic_symbol_fixture()
    mktempdir() do directory
        project = fixture.project
        path = joinpath(directory, "rating.aimora.yaml")
        @test save_project(path, project).value !== nothing
        before_bytes = read(path)
        service = ServiceState(ServiceConfiguration(endpoint = joinpath(directory, "inspect.sock"),
            session_token = repeat("a", 64), allowed_roots = [directory]))
        dispatch(method, params) =
            dispatch_request!(service, string(gensym(:inspect)), method, params).result
        opened = dispatch("project.open", Dict("path" => path, "mode" => "drafting"))
        project_id = opened["project_id"]
        asset_id = fixture.asset.identity.id.value
        targets = Dict("project_id" => project_id, "asset_id" => asset_id,
            "projection_id" => fixture.projection.identity.id.value, "view_id" => opened["drawing_view_id"])
        describe() = dispatch("inspector.describe", targets)
        rating_path = "rating.nameplate.rating"
        rating(doc) = doc["values"][rating_path]["value"]
        function submit(operation, revision; value = nothing)
            params = Dict{String,Any}("project_id" => project_id, "asset_id" => asset_id,
                "base_revision" => revision)
            isnothing(value) || (params["edits"] = [Dict("path" => rating_path, "value" => value)])
            return dispatch(operation, params)
        end
        before = describe()
        @test rating(before) == "1e2"
        @test !only(field["read_only"] for section in before["sections"]
            for field in section["fields"] if field["path"] == rating_path)
        invalid = try
            submit("inspector.commit", before["revision"]; value = "0")
            nothing
        catch error
            error
        end
        @test invalid isa ServiceError && invalid.code == "INSPECTOR_VALIDATION_REJECTED"
        @test only(invalid.details["issues"])["code"] == "invalid_apparent_power_rating"
        @test describe() == before
        @test read(path) == before_bytes

        accepted = submit("inspector.commit", before["revision"]; value = "101.25")
        @test accepted["status"] == "accepted"
        @test accepted["modified"] && accepted["can_undo"]
        @test rating(describe()) == "10125e-2"
        @test_throws "revision conflict" submit("inspector.commit", before["revision"]; value = "102")
        @test describe()["revision"] == accepted["revision"]
        undone = submit("inspector.undo", accepted["revision"])
        @test !undone["modified"]
        @test rating(describe()) == "1e2"
        redone = submit("inspector.redo", undone["revision"])
        @test rating(describe()) == "10125e-2"
        @test read(path) == before_bytes
        @test dispatch("project.save", Dict("project_id" => project_id,
            "base_revision" => redone["drawing_revision"]))["saved"]

        reopened = open_project(path).value.project
        @test reopened.graphs == project.graphs
        @test reopened.drawings == project.drawings
        @test reopened.records == project.records
        rated = only(item for item in canonical_asset(reopened, fixture.asset.identity.id).common
            if item.path == FieldPath("nameplate.rating"))
        @test rated.value.quantity.value == parse_exact_decimal("101.25")
        @test rated.value.quantity.unit == UnitId("MVA")
        dispatch("project.close", Dict("project_id" => project_id))
        dispatch("project.open", Dict("path" => path, "mode" => "drafting"))
        @test rating(describe()) == "10125e-2"
    end
end

end
