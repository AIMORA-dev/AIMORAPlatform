# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingAffineEllipseTests
using AIMORAProject
using Test
using Dates, UUIDs

point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))

@testset "Exact affine ellipse display contract" begin
    center = point("10", "20")
    horizontal = point("14", "23")
    vertical = point("8", "22")
    samples = drawing_ellipse_display_points(center, horizontal, vertical; segments_per_ellipse = 8)
    @test length(samples) == 9
    @test samples[1] == [14.0, 23.0]
    @test samples[3] ≈ [8.0, 22.0]
    @test samples[5] ≈ [6.0, 17.0]
    @test samples[7] ≈ [12.0, 18.0]
    @test samples[1] == samples[end]
    @test samples == drawing_ellipse_display_points(center, horizontal, vertical;
        segments_per_ellipse = 8)
    @test_throws SemanticValidationError drawing_ellipse_display_points(
        center, horizontal, point("18", "26"))
    @test_throws SemanticValidationError drawing_ellipse_display_points(center, center, vertical)
    for detail in (0, 7, 4097)
        @test_throws SemanticValidationError drawing_ellipse_display_points(
            center, horizontal, vertical; segments_per_ellipse = detail)
    end
    @test length(drawing_ellipse_display_points(center, horizontal, vertical;
        segments_per_ellipse = 4096)) == 4097
    @test drawing_ellipse_display_points(point("0", "0"), point("4", "0"), point("0", "2")) ==
        drawing_ellipse_display_points(point("-4", "-2"), point("4", "2"))
end

@testset "Exact ellipse axis edits preserve the other axis and reversible ownership" begin
    licence = LicenceIdentity("CC0-1.0", "Public domain dedication")
    source = ProvenanceSource(ProjectId("source.ellipse.axes"), "Original ellipse axis fixture", licence)
    namespace = NamespaceId("org.aimora.ellipse.axes")
    registry = SemanticSchemaRegistry([NamespaceRegistration(namespace,
        UUID("ed6d4399-6735-439f-8d23-4c90c1a06597"), licence, source)])
    empty_project = new_drawing_project(ProjectMetadata(ObjectIdentity(ProjectId("project.ellipse.axes")),
        "Ellipse axis editing", namespace, v"1.0.0", DateTime(2026, 1, 1), source), registry)
    view = only(empty_project.drawings.views).identity.id
    layer = only(empty_project.drawings.layers).identity.id
    for original_points in ([point("6", "18"), point("14", "22")],
        [point("10", "20"), point("14", "23"), point("8", "22")])
        ellipse = DrawingEntity(ObjectIdentity(ProjectId("drawing.ellipse")), view, layer,
            ProjectId("entity.ellipse"), original_points, source)
        project = replay_commands(empty_project, plan_drafting_edit(empty_project,
            ProjectId("action.seed.ellipse"); additions = [ellipse]).commands)
        axes = length(original_points) == 2 ?
            [point("10", "20"), point("14", "20"), point("10", "22")] : original_points
        for (index, destination, endpoint) in (
            (1, point("16.125", "24.25"), point("16.125", "24.25")),
            (2, point("7.5", "25.125"), point("7.5", "25.125")),
            (-1, point("3.875", "15.75"), point("16.125", "24.25")),
            (-2, point("12.5", "14.875"), point("7.5", "25.125")))
            edit = plan_drafting_ellipse_axis(project, ProjectId("action.edit.ellipse"),
                view, [ellipse.identity.id], index, destination)
            edited = replay_commands(project, edit.commands)
            result = drawing_record(edited.drawings, ellipse.identity.id)
            expected = copy(axes)
            expected[abs(index) + 1] = endpoint
            @test collect(result.points) == expected
            @test result.identity == ellipse.identity && result.kind == ellipse.kind
            @test result.layer == ellipse.layer && result.style == ellipse.style
            @test result.provenance == ellipse.provenance
            @test project_physics_hash(edited) == project_physics_hash(project)
            restored = replay_commands(edited, inverse_commands(project, edit.commands))
            @test restored.drawings == project.drawings
            @test replay_commands(restored, edit.commands).drawings == edited.drawings
        end
        for (selection, index, destination, active_view) in (
            (ProjectId[], 1, point("16", "24"), view),
            ([ellipse.identity.id, ellipse.identity.id], 1, point("16", "24"), view),
            ([ellipse.identity.id], 0, point("16", "24"), view),
            ([ellipse.identity.id], 3, point("16", "24"), view),
            ([ellipse.identity.id], 1, axes[1], view),
            ([ellipse.identity.id], 1, axes[3], view),
            ([ellipse.identity.id], 1, axes[2], view),
            ([ellipse.identity.id], 1, point("16", "24"), layer))
            @test_throws SemanticValidationError plan_drafting_ellipse_axis(project,
                ProjectId("action.reject.ellipse"), active_view, selection, index, destination)
            @test drawing_record(project.drawings, ellipse.identity.id) == ellipse
        end
    end
end
end
