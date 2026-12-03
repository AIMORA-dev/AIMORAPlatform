module ProjectPreferencesTests
using AIMORAFormats, Test

@testset "Project JSON preferences stay outside canonical engineering documents" begin
    mktempdir() do directory
        root = joinpath(directory, "project.aimora.yaml")
        write(root, "name: preference_fixture\n")
        baseline = resolve_project_documents(directory)
        @test format_succeeded(baseline)
        mkpath(joinpath(directory, ".aimora"))
        settings = joinpath(directory, ".aimora", "settings.json")
        write(settings, "{\"appearance.theme\":\"light\"}")
        resolved = resolve_project_documents(directory)
        @test format_succeeded(resolved)
        @test resolved.value.source_sha256 == baseline.value.source_sha256
        @test resolved.value.resolved_sha256 == baseline.value.resolved_sha256
        @test only(file for file in resolved.value.files if file.path == ".aimora/settings.json").role ==
            ProjectPreferencesResource
        write(settings, "{malformed UI data is not executed or interpreted as a model")
        @test format_succeeded(resolve_project_documents(directory))
        write(root, "preferences:\n  \$include: .aimora/settings.json\n")
        @test !format_succeeded(resolve_project_documents(directory))
    end
    for name in ("unexpected.json", "model.yaml")
        mktempdir() do directory
            write(joinpath(directory, "project.aimora.yaml"), "name: preference_fixture\n")
            mkpath(joinpath(directory, ".aimora"))
            write(joinpath(directory, ".aimora", name), "{}")
            @test !format_succeeded(resolve_project_documents(directory))
        end
    end
end
end
