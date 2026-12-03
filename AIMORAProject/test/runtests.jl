using Test
using UUIDs
using AIMORAProject

include("conformance_registry.jl")
include("example_fixture_reuse.jl")
include("drafting_arc_points.jl")

function semantic_error_code(operation)
    try
        operation()
    catch error
        @test error isa SemanticValidationError
        return error.code
    end
    error("expected SemanticValidationError")
end

function canonical_test_licence()
    return LicenceIdentity(
        "CC0-1.0",
        "CC0 1.0 Universal";
        uri = GlobalId("https://creativecommons.org/publicdomain/zero/1.0/"),
    )
end

function canonical_test_provenance()
    return ProvenanceSource(
        ProjectId("source.synthetic_test"),
        "AIMORA synthetic canonical-project test source",
        canonical_test_licence();
        source_uri = GlobalId("https://example.com/aimora/test-source"),
        source_sha256 = repeat("a", 64),
        source_version = "1.0.0",
    )
end

@testset "canonical project package boundary" begin
    @test nameof(AIMORAProject) === :AIMORAProject
end

include("identities.jl")
include("quantities.jl")
include("schema_registry.jl")
include("transactions.jl")
include("graphs.jl")
include("drawing_model.jl")
include("drawing_serialization.jl")
include("assets.jl")
include("semantic_view_format.jl")
include("semantic_sld_editing.jl")
include("drafting_edits.jl")
include("drafting_layers.jl")
include("drafting_appearance.jl")
include("drafting_dimension_styles.jl")
include("drafting_links.jl")
include("drafting_line_split.jl")
include("drafting_line_trim.jl")
include("physical_graph_format.jl")
include("drafting_path_vertices.jl")
include("drafting_line_offset.jl")
include("drafting_path_reversal.jl")
include("drafting_path_profiles.jl")
include("drafting_clipboard.jl")
include("drafting_clipboard_payload.jl")
include("drafting_blocks.jl")
include("drafting_block_management.jl")
include("drafting_block_transforms.jl")
include("drafting_block_text.jl")
include("drafting_clipboard_blocks.jl")
include("drafting_measurements.jl")
include("drafting_coordinates.jl")
include("project_file_writes.jl")
include("hierarchy.jl")
include("catalog_instantiation.jl")
include("controls.jl")
include("events_scenarios.jl")
include("orchestration.jl")
include("extensions.jl")
include("semantic_hashes_readiness.jl")
include("semantic_digest_bytes.jl")
include("canonical_list_iteration.jl")
include("builders_formats_tables.jl")
include("release_boundary.jl")
include("conformance.jl")

include("drafting_axis_scale.jl")

include("drafting_rotation.jl")
include("drafting_analytic_transform_bounds.jl")
include("drafting_affine_ellipses.jl")
include("study_participation.jl")
include("study_prerequisite_freshness.jl")

include("split_project_save_preservation.jl")
include("scenario_signature_streaming.jl")
include("semantic_primitive_streaming.jl")
include("semantic_digest_streaming.jl")
include("drawing_record_snapshot.jl")
