module SplitProjectSavePreservationTests
using AIMORAProject
using Test

@testset "Compact replacement cannot orphan split project sections" begin
    revision = Base.include(Module(gensym(:ElectricalGraphExample)),
        joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    project = revision.project
    @test !isempty(project.graphs.physical_connections)
    mktempdir() do parent
        directory = joinpath(parent, "ElectricalProject")
        @test save_project_directory(directory, project).value !== nothing
        path = joinpath(directory, "project.aimora.yaml")
        original = read(path)
        mkpath(joinpath(directory, ".aimora"))
        write(joinpath(directory, ".aimora", "settings.json"),
            "{\"appearance.theme\":\"light\",\"interface.scalePercent\":110}")
        with_preferences = open_project(path)
        @test with_preferences.value !== nothing
        isnothing(with_preferences.value) && error("Project preferences prevented canonical reopening")
        @test project_resolved_hash(with_preferences.value.project) == project_resolved_hash(project)
        @test_throws AIMORAProject.SemanticValidationError save_project(path, project; overwrite = true)
        @test_throws AIMORAProject.SemanticValidationError save_project(path, project;
            overwrite = true, expected_project = ContentDigest(repeat("0", 64)))
        @test read(path) == original
        @test save_project(path, project; overwrite = true,
            expected_project = project_resolved_hash(project)).value !== nothing
        @test read(path) == original
        reopened = open_project(path)
        @test reopened.value !== nothing
        isnothing(reopened.value) && error("Preserved project failed reopen: $(reopened.diagnostics)")
        @test reopened.value.project.graphs == project.graphs
        @test project_physics_hash(reopened.value.project) == project_physics_hash(project)
    end
end
end
