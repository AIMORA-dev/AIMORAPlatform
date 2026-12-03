# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module EmptySemanticViewTests
using AIMORAProject, Dates, UUIDs, Test

@testset "Empty semantic views preserve physics and engineering changes remain detectable" begin
    primitive = include(joinpath(@__DIR__, "..", "examples", "canonical_primitives.jl"))
    source = primitive.schema.provenance
    namespace = primitive.schema.identity.namespace
    licence = source.licence
    view_schema = SemanticSchema(SemanticSchemaIdentity(
        UUID("8c021068-70aa-46c7-99bf-0e177509b597"), namespace, ProjectId("empty_view"), v"1.0.0"),
        [SchemaField("label", SchemaString; required = true)], source)
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("dc31f770-56bc-4d12-9a1b-f67b0063e00e"), licence, source)],
        [primitive.schema, view_schema])
    project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.empty.views")),
        "Empty semantic view hash fixture", namespace, v"1.0.0", DateTime(2026, 1, 1), source),
        registry, primitive.units)
    view_record = CanonicalRecord(ObjectIdentity(ProjectId("view.empty")), view_schema.identity,
        [CanonicalField("label", "Initial view")], source)
    bus = CanonicalRecord(ObjectIdentity(ProjectId("bus.physical")), primitive.schema.identity,
        [CanonicalField("id", "bus.physical"), CanonicalField("nominal_voltage", primitive.voltage)], source)
    drawing = only(project.drawings.views)
    linked_view = DrawingView(drawing.identity, drawing.document, drawing.name, drawing.space,
        drawing.provenance; semantic_view = view_record.identity.id)
    empty_view = replay_commands(project, [
        ProjectCommand(ProjectId("action.add.view.record"), AddRecordPatch(view_record)),
        ProjectCommand(ProjectId("action.add.bus.record"), AddRecordPatch(bus)),
        ProjectCommand(ProjectId("action.link.empty.view"), ReplaceDrawingRecordPatch(linked_view))])
    @test isempty(empty_view.graphs.view_projections)
    projection = ViewProjection(ObjectIdentity(ProjectId("projection.physical")),
        view_record.identity.id, bus.identity.id, source)
    commands = [ProjectCommand(ProjectId("action.add.physical.projection"), AddGraphElementPatch(projection))]
    populated = replay_commands(empty_view, commands)
    @test project_physics_hash(populated) == project_physics_hash(empty_view)
    @test project_view_hash(populated) != project_view_hash(empty_view)
    @test populated.records == empty_view.records
    @test populated.graphs.nodes == empty_view.graphs.nodes
    @test populated.graphs.ports == empty_view.graphs.ports
    @test populated.graphs.physical_connections == empty_view.graphs.physical_connections
    restored = replay_commands(populated, inverse_commands(empty_view, commands))
    @test project_physics_hash(restored) == project_physics_hash(empty_view)
    @test project_view_hash(restored) == project_view_hash(empty_view)
    for candidate in (empty_view, populated)
        relabeled = replay_commands(candidate, [ProjectCommand(ProjectId("action.relabel.view"),
            SetRecordFieldPatch(view_record.identity.id, CanonicalField("label", "Renamed view")))])
        @test project_physics_hash(relabeled) == project_physics_hash(candidate)
        @test project_view_hash(relabeled) != project_view_hash(candidate)
        changed = replay_commands(candidate, [ProjectCommand(ProjectId("action.change.bus.voltage"),
            SetRecordFieldPatch(bus.identity.id, CanonicalField("nominal_voltage", PhysicalValue(
                ScalarQuantity(parse_exact_decimal("133000"), UnitId("V"), OrientationPhaseToPhaseRms), source))))])
        @test project_physics_hash(changed) != project_physics_hash(candidate)
        @test project_view_hash(changed) == project_view_hash(candidate)
    end
end
end
