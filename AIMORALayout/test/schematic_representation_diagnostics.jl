# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using Test
using AIMORAProject
using AIMORALayout

@testset "Canonical schematic representation diagnostics" begin
    fixture = include(joinpath(pkgdir(AIMORAProject), "examples", "canonical_assets.jl"))
    project = fixture.project
    physics_before = project_physics_hash(project)
    diagnostics = schematic_representation_diagnostics(project)
    @test length(diagnostics) == length(project.asset_library.assets)
    @test eltype(diagnostics) === SchematicRepresentationDiagnostic
    @test getproperty.(diagnostics, :owner) == schematic_component_inventory(project)
    diagnostic = only(filter(item -> item.owner == fixture.asset.identity.id, diagnostics))
    @test diagnostic.code == :missing_catalogue_symbol_binding
    @test occursin(string(fixture.asset.asset_type.name), diagnostic.model_type)
    @test !isempty(diagnostic.message)
    @test project_physics_hash(project) == physics_before
    repeated = schematic_representation_diagnostics(project)
    @test [(item.owner, item.model_type, item.code, item.message) for item in repeated] ==
          [(item.owner, item.model_type, item.code, item.message) for item in diagnostics]
end
@testset "Connected record representation diagnostics preserve schema identity" begin
    revision = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    project = revision.project
    physics_before = project_physics_hash(project)
    ports_before = collect(project.graphs.ports)
    connections_before = collect(project.graphs.physical_connections)
    diagnostics = schematic_representation_diagnostics(project)
    record = project_record(project, ProjectId("bus.demo"))
    diagnostic = only(filter(item -> item.owner == record.identity.id, diagnostics))
    @test diagnostic.code == :unregistered_record_representation
    @test diagnostic.model_type == string("canonical schema ", record.schema)
    @test !occursin("unknown", diagnostic.model_type)
    @test occursin("unresolved", diagnostic.message)
    node = only(filter(item -> item.owner == ProjectId("node.demo"), diagnostics))
    @test node.code == :unregistered_graph_node_representation
    @test node.model_type == "GraphNode"
    @test getproperty.(diagnostics, :owner) == schematic_component_inventory(project)
    @test project_physics_hash(project) == physics_before
    @test collect(project.graphs.ports) == ports_before
    @test collect(project.graphs.physical_connections) == connections_before
end
println("SCHEMATIC_REPRESENTATION_DIAGNOSTICS_VERIFIED")
