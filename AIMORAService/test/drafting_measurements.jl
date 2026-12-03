module DraftingMeasurementServiceTests
using AIMORAService, AIMORAProject, Test
@testset "Read only revision checked drafting measurements" begin
    for (input, expected) in (("5", "5"), ("0.005", "0.005"), ("-1.25", "-1.25"),
        ("1e3", "1000"), ("-0", "-0"))
        @test AIMORAService._drawing_measurement_decimal(parse_exact_decimal(input)) == expected
    end
    @test ncodeunits(AIMORAService._drawing_measurement_decimal(parse_exact_decimal("1e10000"))) < 64
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "measure.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "measure.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Measurements")).result
        published_bytes = read(path)
        function measure(operation, points; revision = opened["revision"])
            return AIMORAService.dispatch_request!(state, "measurement", "semantic.commit",
                Dict{String,Any}("project_id" => opened["project_id"], "base_revision" => revision,
                    "transaction_id" => "measurement", "operation" => operation,
                    "semantic_ids" => String[], "points" => points, "attributes" => Dict{String,Any}())).result
        end
        distance = measure("measure.distance", [[0.0,0.0], [3.0,4.0]])
        @test distance["status"] == "accepted"
        @test occursin("5 (exact)", distance["measurement_text"])
        @test distance["revision"] == opened["revision"]
        @test !distance["modified"] && !distance["can_undo"] && !distance["can_redo"]
        @test isempty(distance["changed_owner_ids"]) && isempty(distance["invalidations"])
        @test distance["drawing_scene"] == opened["drawing_scene"]
        @test occursin("approximate", measure("measure.distance", [[0.0,0.0], [1.0,1.0]])["measurement_text"])
        area = measure("measure.area", [[0.0,0.0], [3.0,0.0], [3.0,4.0], [0.0,4.0]])
        @test occursin("12", area["measurement_text"])
        @test area["revision"] == opened["revision"] && !area["modified"]
        @test_throws ServiceError measure("measure.area", [[0.0,0.0], [3.0,4.0], [3.0,0.0], [0.0,4.0]])
        @test_throws ServiceError measure("measure.distance", [[0.0,0.0]])
        @test_throws ServiceError measure("measure.distance", [[0.0,0.0], [3.0,4.0]]; revision = "sha256:" * repeat("0",64))
        described = AIMORAService.dispatch_request!(state, "after-rejection", "project.describe",
            Dict("project_id" => opened["project_id"])).result
        @test described["revision"] == opened["revision"]
        @test described["drawing_scene"] == opened["drawing_scene"]
        @test read(path) == published_bytes
        corrected = measure("measure.distance", [[0.0,0.0], [30.0,40.0]])
        @test occursin("50 (exact)", corrected["measurement_text"])
        @test corrected["revision"] == opened["revision"]
        @test !corrected["modified"] && !corrected["can_undo"] && !corrected["can_redo"]
        @test corrected["drawing_scene"] == opened["drawing_scene"]
    end
end
end
