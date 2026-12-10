# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module PhysicalGraphFormatTests
using AIMORAProject
using Dates
using UUIDs
using Test

@testset "physical graph project round trip preserves typed multi-carrier topology" begin
    licence = LicenceIdentity("CC0-1.0", "Original test data")
    provenance = ProvenanceSource(ProjectId("source.physical-format"), "Physical graph fixture", licence)
    namespace = NamespaceId("physical-format")
    schema_id = SemanticSchemaIdentity(UUID("195c02d1-6eaa-43f0-879e-45f6e2c53a22"),
        namespace, ProjectId("component"), v"1.0.0")
    registry = SemanticSchemaRegistry([
        NamespaceRegistration(namespace, UUID("66dd0120-c0f7-4dfd-938c-6c20bb878092"), licence, provenance),
        NamespaceRegistration(NamespaceId("aimora"), UUID("bc4f1a46-10d5-4dc6-9cbd-bbd33572fb70"), licence, provenance),
    ], [SemanticSchema(schema_id, [SchemaField("role", SchemaString; required = true)], provenance)])
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.physical-format")),
        "Physical graph round trip", namespace, v"2.0.0", DateTime(2026, 1, 1), provenance)
    record = CanonicalRecord(ObjectIdentity(ProjectId("component.source")), schema_id,
        [CanonicalField("role", "source")], provenance)
    for domain in (electrical_ac_domain(), electrical_dc_domain())
        carriers = [CarrierIdentity(domain, ProjectId("carrier.a")),
            CarrierIdentity(domain, ProjectId("carrier.b"))]
        node = GraphNode(ObjectIdentity(ProjectId("node.bus")), domain, carriers, provenance)
        port = SemanticPort(ObjectIdentity(ProjectId("terminal.source")), record.identity.id,
            domain, PortBidirectional, carriers, provenance)
        connection = PhysicalConnection(ObjectIdentity(ProjectId("connection.source-bus")),
            port.identity.id, node.identity.id,
            [CarrierMapping(carrier, carrier) for carrier in carriers], provenance)
        project = unsafe_project(metadata, registry, UnitRegistry(), [record],
            SemanticGraphs(nodes = [node], ports = [port], physical_connections = [connection]))
        @test validate_project(project)
        mktempdir() do root
            path = joinpath(root, "project.aimora.yaml")
            saved = save_project(path, project)
            @test !isnothing(saved.value)
            reopened = open_project(path)
            @test !isnothing(reopened.value)
            restored = reopened.value.project
            @test validate_project(restored)
            @test restored.graphs == project.graphs
            @test project_physics_hash(restored) == project_physics_hash(project)
            @test only(restored.graphs.ports).owner == record.identity.id
            @test only(restored.graphs.physical_connections).mappings == connection.mappings
            duplicate = joinpath(root, "duplicate.aimora.yaml")
            @test !isnothing(save_project(duplicate, restored).value)
            @test read(path) == read(duplicate)
            directory = joinpath(root, "GeneratedProject")
            @test !isnothing(save_project_directory(directory, project).value)
            split_project = open_project(directory)
            @test !isnothing(split_project.value)
            @test split_project.value.project.graphs == project.graphs
            @test project_physics_hash(split_project.value.project) == project_physics_hash(project)
            @test occursin("\$include", read(joinpath(directory, "project.aimora.yaml"), String))
            @test isfile(joinpath(directory, "model", "ports.yaml"))
            before = read(joinpath(directory, "project.aimora.yaml"))
            @test_throws SemanticValidationError save_project_directory(directory, project)
            @test read(joinpath(directory, "project.aimora.yaml")) == before
            relocated = joinpath(root, "RelocatedProject")
            @test dirname(abspath(directory)) == dirname(abspath(relocated)) == abspath(root)
            mv(directory, relocated; force = false)
            @test open_project(relocated).value.project.graphs == project.graphs
            cache = joinpath(relocated, ".aimora-cache")
            mkpath(cache)
            write(joinpath(cache, "disposable.bin"), "derived-only")
            @test project_physics_hash(open_project(relocated).value.project) == project_physics_hash(project)
            @test dirname(abspath(cache)) == abspath(relocated) && basename(cache) == ".aimora-cache"
            rm(cache; recursive = true)
            @test project_view_hash(open_project(relocated).value.project) == project_view_hash(project)
            if domain == electrical_ac_domain()
                stage = mkdir(joinpath(root, "ConcurrentStage"))
                write(joinpath(stage, "project.aimora.yaml"), before)
                occupied = mkdir(joinpath(root, "ConcurrentDestination"))
                @test_throws SemanticValidationError AIMORAProject._publish_new_project_directory(
                    stage, occupied)
                @test isempty(readdir(occupied))
                @test read(joinpath(stage, "project.aimora.yaml")) == before

                verifier = joinpath(@__DIR__, "project_directory_verifier.jl")
                owner_environment = dirname(Base.active_project())
                command = `$(Base.julia_cmd()) --startup-file=no --threads=1 --project=$owner_environment $verifier $relocated $(project_physics_hash(project).sha256) $(project_view_hash(project).sha256)`
                elapsed = @elapsed terminal = read(command, String)
                @test strip(terminal) == "PROJECT_DIRECTORY_VERIFIED"
                @info "fresh project-directory verifier completed" seconds = elapsed
            end
            failed_target = joinpath(root, "RejectedPublication")
            existing_names = sort(readdir(root))
            restrictive = AIMORAProject.AIMORAFormats.FormatInputPolicy(max_scalar_bytes = 24)
            @test_throws SemanticValidationError save_project_directory(failed_target, project;
                policy = restrictive)
            @test !ispath(failed_target)
            @test sort(readdir(root)) == existing_names
            @test read(joinpath(relocated, "project.aimora.yaml")) == before
        end
    end
end
end
