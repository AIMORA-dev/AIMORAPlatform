# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module StudyParticipationTests
using AIMORAProject, Dates, UUIDs, Test

function connected_asset_readiness_project(; availability = nothing,
    include_outputs = true, include_unobserved_connection = true)
    primitive = Base.include(Module(gensym(:StudyPrimitiveExample)),
        joinpath(@__DIR__, "..", "examples", "canonical_primitives.jl"))
    source = primitive.schema.provenance
    namespace = primitive.schema.identity.namespace
    semantic_type(name) = SemanticTypeId(namespace, ProjectId(name), v"1.0.0")
    metadata = ProjectMetadata(ObjectIdentity(ProjectId("project.study_participation")),
        "Connected asset readiness", namespace, v"1.0.0", DateTime(2026, 1, 1), source)
    records = [CanonicalRecord(ObjectIdentity(ProjectId(id)), primitive.schema.identity,
        [CanonicalField("id", id), CanonicalField("nominal_voltage", primitive.voltage)], source)
        for id in ("bus.observed", "bus.unobserved")]
    realization = StudyRealization(ProjectId("realization.static"),
        semantic_type("model.bus.static_phasor"), StaticPhasor, AverageValue,
        ModelExecutable, ModelQualified, AssetProperty[], DerivedAssetProperty[], ValidityLimit[], source)
    unobserved_realizations = isnothing(availability) ? StudyRealization[] :
        [StudyRealization(realization.id, realization.model, realization.representation,
            realization.fidelity, availability, realization.qualification,
            collect(realization.parameters), collect(realization.derived_parameters),
            collect(realization.validity), source)]
    assets = [CanonicalAsset(record.identity, semantic_type("asset.bus"), AssetProperty[],
        index == 1 ? [realization] : unobserved_realizations, source)
        for (index, record) in enumerate(records)]
    domain = electrical_ac_domain()
    carriers = [CarrierIdentity(domain, ProjectId("carrier.A"))]
    node = GraphNode(ObjectIdentity(ProjectId("node.shared")), domain, carriers, source)
    ports = [SemanticPort(ObjectIdentity(ProjectId("port.$(record.identity.id.value)")),
        record.identity.id, domain, PortBidirectional, carriers, source) for record in records]
    connections = [PhysicalConnection(ObjectIdentity(ProjectId("connection.asset$index")),
        port.identity.id, node.identity.id, [CarrierMapping(only(carriers), only(carriers))], source)
        for (index, port) in enumerate(ports)]
    schema = StudyRequestSchema(SemanticSchemaIdentity(
        UUID("806a1fd7-c461-4d94-9f7f-a16a6a71992c"), namespace,
        ProjectId("study.readiness_contract"), v"1.0.0"), [StaticPhasor], [AverageValue],
        SchemaField[], SchemaField[], source)
    contract = ResultContract(SemanticSchemaIdentity(
        UUID("b8b4f7f6-0b67-47fc-a0ca-053ad2b3cd8d"), namespace,
        ProjectId("result.voltage_contract"), v"1.0.0"),
        [SchemaField("voltage", SchemaQuantity; constraints = [QuantityConstraint(
            lookup_unit(primitive.units, UnitId("V")).dimension,
            [OrientationPhaseToPhaseRms])])], source)
    implementation = RegisteredFunctionIdentity(
        UUID("4c76537d-5348-4f3c-9304-3a1a594296df"),
        semantic_type("package.readiness_fixture"), ProjectId("inspect_readiness"),
        ContentDigest(repeat("1", 64)))
    study = StudyRequest(ObjectIdentity(ProjectId("study.connected")), schema.identity,
        ContentDigest(repeat("2", 64)), nothing, StaticPhasor, AverageValue,
        StudyMethodDeclaration(semantic_type("method.readiness_fixture"), implementation, CanonicalField[]),
        CanonicalField[], CanonicalField[], ProjectReference[],
        include_outputs ? [StudyOutputRequest(ObjectIdentity(ProjectId("output.observed_voltage")), contract.identity,
            ProjectReference(ReferenceAsset, records[1].identity.id), semantic_type("quantity.voltage"),
            UnitId("kV"), OrientationPhaseToPhaseRms, source)] : StudyOutputRequest[], StudyPrerequisite[],
        StudyValidityPolicy(StudyOutsideDomainError, StudyOptionalDataWarning), source)
    project = CanonicalProject(metadata, primitive.registry, primitive.units, records,
        SemanticGraphs(; nodes = [node], ports,
            physical_connections = include_unobserved_connection ? connections : connections[1:1]),
        AssetLibrary(; assets), HierarchyModel(), ControlSystem(), EventScenarioModel(),
        OrchestrationModel(; study_schemas = [schema], studies = [study], result_contracts = [contract]))
    return (; project, study, unobserved = records[2].identity.id)
end

@testset "Connected assets without requested outputs still require exact realizations" begin
    fixture = connected_asset_readiness_project()
    @test fixture.project.verification == ProjectVerified
    @test length(fixture.project.graphs.physical_connections) == 2
    @test length(fixture.study.outputs) == 1
    report = study_readiness(fixture.project, fixture.study.identity.id)
    @test report.state == StudyBlocked
    @test any(reason -> reason.owner == fixture.unobserved && reason.code == MissingExactRealization,
        report.reasons)
    before = project_resolved_hash(fixture.project)
    @test study_readiness(fixture.project, fixture.study.identity.id) == report
    @test project_resolved_hash(fixture.project) == before
    without_outputs = connected_asset_readiness_project(; include_outputs = false)
    @test isempty(without_outputs.study.outputs)
    @test study_readiness(without_outputs.project, without_outputs.study.identity.id).state == StudyBlocked
    corrected = connected_asset_readiness_project(; availability = ModelExecutable)
    @test study_readiness(corrected.project, corrected.study.identity.id).state == StudyReady
    unavailable = connected_asset_readiness_project(; availability = ModelPlanned)
    unavailable_report = study_readiness(unavailable.project, unavailable.study.identity.id)
    @test unavailable_report.state == StudyBlocked
    @test any(reason -> reason.owner == unavailable.unobserved && reason.code == RealizationNotExecutable,
        unavailable_report.reasons)
    unconnected = connected_asset_readiness_project(; include_unobserved_connection = false)
    @test study_readiness(unconnected.project, unconnected.study.identity.id).state == StudyReady
end
end
