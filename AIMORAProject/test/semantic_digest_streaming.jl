module SemanticDigestStreamingTests
using Test
using SHA
using AIMORAProject

include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))

@testset "Direct project digests preserve canonical text and domain bytes" begin
    projects = [project, new_drawing_project(project.metadata, project.registry, project.units)]
    graph_fixture = Module(:GraphDigestFixture)
    Base.include(graph_fixture, joinpath(@__DIR__, "..", "examples", "semantic_graphs.jl"))
    graph_projects = CanonicalProject[
        getfield(graph_fixture, name) for name in names(graph_fixture; all = true)
        if isdefined(graph_fixture, name) && getfield(graph_fixture, name) isa CanonicalProject
    ]
    @test !isempty(graph_projects)
    append!(projects, graph_projects)
    for fixture in projects
        for (domain, layer, digest) in (
            ("aimora-project-resolved-v1", AIMORAProject.HashResolvedProject, project_resolved_hash),
            ("aimora-project-physics-v1", AIMORAProject.HashPhysicalModel, project_physics_hash),
            ("aimora-project-view-v1", AIMORAProject.HashViewModel, project_view_hash),
        )
            text = semantic_canonical_form(fixture, layer)
            @test text isa String
            expected = ContentDigest(bytes2hex(sha256(codeunits(string(domain, '\n', text)))))
            @test digest(fixture) == expected
            @test digest(fixture) == AIMORAProject._semantic_digest(domain, text)
        end
    end
end
end
