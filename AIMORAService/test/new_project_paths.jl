# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module NewProjectPathTests
using AIMORAService
using Test

@testset "new project destinations are confined and never overwrite existing entries" begin
    mktempdir() do root
        approved = joinpath(root, "approved")
        mkdir(approved)
        policy = AIMORAService.PathPolicy([approved], 4096)
        @test policy.allowed_roots == [realpath(approved)]
        @test_throws AIMORAService.ServiceError AIMORAService.PathPolicy(String[], 4096)
        @test_throws AIMORAService.ServiceError AIMORAService.PathPolicy([approved], 255)
        if !Sys.iswindows()
            alias = joinpath(root, "approved-alias")
            symlink(approved, alias)
            aliased_policy = AIMORAService.PathPolicy([alias, approved], 4096)
            @test aliased_policy.allowed_roots == [realpath(approved)]
            @test AIMORAService.confine_new_project_file(aliased_policy,
                joinpath(alias, "alias.aimora.yaml")) == joinpath(realpath(approved), "alias.aimora.yaml")
            outside = joinpath(approved, "outside-alias")
            symlink(root, outside)
            @test_throws AIMORAService.ServiceError AIMORAService.confine_new_project_file(
                aliased_policy, joinpath(outside, "denied.aimora.yaml"))
        end
        destination = joinpath(approved, "new.aimora.yaml")
        @test AIMORAService.confine_new_project_file(policy, destination) == joinpath(realpath(approved), "new.aimora.yaml")
        @test !ispath(destination)
        write(destination, "existing project bytes")
        @test_throws AIMORAService.ServiceError AIMORAService.confine_new_project_file(policy, destination)
        @test read(destination, String) == "existing project bytes"
        for path in (joinpath(root, "outside.aimora.yaml"),
            joinpath(approved, "..", "outside.aimora.yaml"),
            joinpath(approved, "missing", "new.aimora.yaml"),
            joinpath(approved, "CON.aimora.yaml"), joinpath(approved, "new.aimora.yaml:stream"),
            joinpath(approved, "bad.aimora.yaml "), joinpath(approved, "bad\nname.aimora.yaml"),
            joinpath(approved, "bad\tname.aimora.yaml"), "relative.aimora.yaml", destination * "\0")
            @test_throws AIMORAService.ServiceError AIMORAService.confine_new_project_file(policy, path)
        end
        @test !ispath(joinpath(root, "outside.aimora.yaml"))
    end
end
end
