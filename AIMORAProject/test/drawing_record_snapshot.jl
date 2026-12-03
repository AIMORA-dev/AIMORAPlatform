module DrawingRecordSnapshotTests
using Test
using AIMORAProject

include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))

function previous_drawing_records(workspace)
    records = CanonicalDrawingRecord[]
    for collection in (workspace.documents, workspace.views, workspace.sheets, workspace.viewports,
        workspace.layers, workspace.styles, workspace.blocks, workspace.groups,
        workspace.selection_sets, workspace.entities, workspace.projections, workspace.routes,
        workspace.labels, workspace.links, workspace.locks)
        append!(records, collection)
    end
    return records
end

function previous_drawing_record(workspace, id)
    records = AIMORAProject._drawing_records(workspace)
    index = findfirst(record -> record.identity.id == id, records)
    isnothing(index) &&
        AIMORAProject._semantic_fail(:unknown_drawing_id, "drawing workspace record does not exist")
    return records[index]
end

function previous_drawing_workspace(records)
    return DrawingWorkspace(
        documents = DrawingDocument[item for item in records if item isa DrawingDocument],
        views = DrawingView[item for item in records if item isa DrawingView],
        sheets = DrawingSheet[item for item in records if item isa DrawingSheet],
        viewports = DrawingViewport[item for item in records if item isa DrawingViewport],
        layers = DrawingLayer[item for item in records if item isa DrawingLayer],
        styles = DrawingStyle[item for item in records if item isa DrawingStyle],
        blocks = DrawingBlockDefinition[item for item in records if item isa DrawingBlockDefinition],
        groups = DrawingGroup[item for item in records if item isa DrawingGroup],
        selection_sets = DrawingSelectionSet[item for item in records if item isa DrawingSelectionSet],
        entities = DrawingEntity[item for item in records if item isa DrawingEntity],
        projections = DrawingProjection[item for item in records if item isa DrawingProjection],
        routes = DrawingRoute[item for item in records if item isa DrawingRoute],
        labels = DrawingLabel[item for item in records if item isa DrawingLabel],
        links = DrawingLink[item for item in records if item isa DrawingLink],
        locks = DrawingLock[item for item in records if item isa DrawingLock],
    )
end

function drawing_snapshot_fixture(count)
    base = new_drawing_project(project.metadata, project.registry, project.units).drawings
    provenance = ProvenanceSource(ProjectId("source.record_snapshot"),
        "Original synthetic drawing record snapshot fixture",
        LicenceIdentity("CC0-1.0", "CC0 1.0 Universal";
            uri = GlobalId("https://creativecommons.org/publicdomain/zero/1.0/"));
        source_uri = GlobalId("https://example.com/aimora/record-snapshot"),
        source_sha256 = repeat("a", 64), source_version = "1.0.0")
    view_id = first(base.views).identity.id
    layer_id = first(base.layers).identity.id
    point(index) = DrawingCoordinate(ExactDecimal(index, 0), ExactDecimal(1, 0))
    entities = DrawingEntity[
        DrawingEntity(ObjectIdentity(ProjectId("drawing.entity.snapshot$index")), view_id,
            layer_id, ProjectId("entity.line"), [point(index), point(index + 1)], provenance)
        for index in count:-1:1
    ]
    label = DrawingLabel(ObjectIdentity(ProjectId("drawing.label.snapshot")), view_id,
        layer_id, point(0), "Snapshot label", provenance)
    return DrawingWorkspace(documents = collect(base.documents), views = collect(base.views),
        layers = collect(base.layers), entities = entities, labels = [label])
end

@testset "Drawing collection snapshots preserve order, identities and reconstruction" begin
    for workspace in (DrawingWorkspace(), drawing_snapshot_fixture(1), drawing_snapshot_fixture(255))
        reference = previous_drawing_records(workspace)
        actual = AIMORAProject._drawing_records(workspace)
        @test actual == reference
        @test drawing_workspace_ids(workspace) == Set(record.identity.id for record in reference)
        @test AIMORAProject._drawing_workspace(actual) == workspace
        @test AIMORAProject._drawing_workspace(actual) == previous_drawing_workspace(actual)
        @test AIMORAProject._drawing_workspace(reverse(actual)) == workspace
        @test AIMORAProject._drawing_records(workspace) == reference
        for record in reference
            @test drawing_record(workspace, record.identity.id) == record
            @test drawing_record(workspace, record.identity.id) ==
                previous_drawing_record(workspace, record.identity.id)
        end
        for id in (ProjectId("drawing.entity.snapshot0"),
            ProjectId("drawing.entity.snapshot256"), ProjectId("zzzz.missing"))
            failure = try
                drawing_record(workspace, id)
                nothing
            catch error
                error
            end
            @test failure isa SemanticValidationError
            @test failure.code == :unknown_drawing_id
        end
    end
    workspace = drawing_snapshot_fixture(1)
    entity = first(workspace.entities)
    label = first(workspace.labels)
    duplicate = DrawingLabel(entity.identity, label.view, label.layer, label.anchor,
        label.text, label.provenance)
    failure = try
        DrawingWorkspace(entities = [entity], labels = [duplicate])
        nothing
    catch error
        error
    end
    @test failure isa SemanticValidationError
    @test failure.code == :duplicate_drawing_id
end

if abspath(PROGRAM_FILE) == (@__FILE__) && "--benchmark" in ARGS
    workspace = drawing_snapshot_fixture(255)
    for (name, gather) in (("reference", previous_drawing_records),
        ("direct", AIMORAProject._drawing_records))
        for _ in 1:3
            gather(workspace)
        end
        allocations = sort!([@allocated gather(workspace) for _ in 1:20])
        times = sort!([@elapsed gather(workspace) for _ in 1:20])
        println("DRAWING_RECORD_SNAPSHOT writer=", name, " entities=255 samples=20 median_bytes=",
            (allocations[10] + allocations[11]) / 2,
            " median_ms=", 1000 * (times[10] + times[11]) / 2)
    end
    println("DRAWING_RECORD_SNAPSHOT_MEASUREMENTS_COMPLETE")
    records = previous_drawing_records(workspace)
    for (name, reconstruct) in (("reference", previous_drawing_workspace),
        ("current", AIMORAProject._drawing_workspace))
        for _ in 1:3
            reconstruct(records)
        end
        allocations = sort!([@allocated reconstruct(records) for _ in 1:20])
        times = sort!([@elapsed reconstruct(records) for _ in 1:20])
        println("DRAWING_WORKSPACE_RECONSTRUCTION method=", name,
            " entities=255 samples=20 median_bytes=", (allocations[10] + allocations[11]) / 2,
            " median_ms=", 1000 * (times[10] + times[11]) / 2)
    end
    println("DRAWING_WORKSPACE_RECONSTRUCTION_MEASUREMENTS_COMPLETE")
    id = last(workspace.entities).identity.id
    for (name, lookup) in (("reference", previous_drawing_record), ("binary", drawing_record))
        for _ in 1:3
            lookup(workspace, id)
        end
        allocations = sort!([@allocated lookup(workspace, id) for _ in 1:20])
        times = sort!([@elapsed lookup(workspace, id) for _ in 1:20])
        println("DRAWING_RECORD_LOOKUP method=", name,
            " entities=255 samples=20 median_bytes=", (allocations[10] + allocations[11]) / 2,
            " median_ms=", 1000 * (times[10] + times[11]) / 2)
    end
    println("DRAWING_RECORD_LOOKUP_MEASUREMENTS_COMPLETE")
end
end
