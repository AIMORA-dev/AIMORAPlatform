# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module StudyPrerequisiteFreshnessTests
using AIMORAProject, Test
using ..StudyParticipationTests: connected_asset_readiness_project

function prerequisite_project(; current_revision = true, current_request = true,
    include_result = true, automatic = false)
    fixture = connected_asset_readiness_project(; availability = ModelExecutable)
    project, upstream = fixture.project, fixture.study
    source = project.metadata.provenance
    contract = only(project.orchestration.result_contracts).identity
    prerequisite = StudyPrerequisite(ObjectIdentity(ProjectId("prerequisite.upstream")),
        ProjectReference(ReferenceStudy, upstream.identity.id), automatic, contract, source)
    downstream = StudyRequest(ObjectIdentity(ProjectId("study.downstream")), upstream.schema,
        upstream.project_revision, upstream.scenario, upstream.representation, upstream.fidelity,
        upstream.method, collect(upstream.settings), collect(upstream.initialization),
        collect(upstream.events), StudyOutputRequest[], [prerequisite], upstream.validity, source)
    result = ResultDeclaration(ObjectIdentity(ProjectId("result.upstream")), contract,
        ProjectReference(ReferenceStudy, upstream.identity.id),
        current_revision ? upstream.project_revision : ContentDigest(repeat("3", 64)), nothing,
        current_request ? study_request_hash(upstream) : ContentDigest(repeat("4", 64)),
        ContentDigest[], source)
    orchestration = OrchestrationModel(;
        study_schemas = collect(project.orchestration.study_schemas),
        studies = [upstream, downstream], result_contracts = [only(project.orchestration.result_contracts)],
        results = include_result ? [result] : ResultDeclaration[])
    constructor = !include_result || (current_revision && current_request) ? CanonicalProject : unsafe_project
    updated = constructor(project.metadata, project.registry, project.units,
        collect(project.records), project.graphs, project.asset_library, project.hierarchy,
        project.control_system, project.event_scenarios, orchestration)
    return (; project = updated, downstream, upstream)
end

@testset "Stale prerequisite revisions and requests block downstream readiness" begin
    for options in ((; current_revision = false), (; current_request = false))
        fixture = prerequisite_project(; options...)
        @test fixture.project.verification == ProjectUnverified
        @test_throws SemanticValidationError verified_project(fixture.project)
        report = study_readiness(fixture.project, fixture.downstream.identity.id)
        @test report.state == StudyBlocked
        @test any(reason -> reason.code == StalePrerequisiteResult &&
            reason.owner == fixture.upstream.identity.id, report.reasons)
    end
    current = prerequisite_project()
    @test study_readiness(current.project, current.downstream.identity.id).state == StudyReady
    missing = prerequisite_project(; include_result = false)
    missing_report = study_readiness(missing.project, missing.downstream.identity.id)
    @test missing_report.state == StudyBlocked
    @test any(reason -> reason.code == MissingPrerequisiteResult, missing_report.reasons)
    pending = prerequisite_project(; include_result = false, automatic = true)
    pending_report = study_readiness(pending.project, pending.downstream.identity.id)
    @test pending_report.state == StudyReadyWithWarnings
    @test any(reason -> reason.code == AutomaticPrerequisitePending, pending_report.reasons)
end
end
