# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@info "AIMORAService GUI040 test phase" phase = "framing-authentication-local-integration"
include("runtests_gui040_base.jl")

@info "AIMORAService GUI040 test phase" phase = "worker-supervision-recovery"
include("worker_supervision.jl")

@info "AIMORAService inspector test phase" phase = "schema-transaction-history"
include("inspector_transactions.jl")

@info "AIMORAService semantic edit test phase" phase = "stable-identity-transaction"
include("semantic_editing.jl")
include("drafting_session.jl")
include("drafting_radial_dimensions.jl")
include("drafting_arrangements.jl")
include("drafting_text.jl")
include("drafting_explode.jl")
include("drafting_layers.jl")
include("drawing_sheets.jl")
include("drafting_appearance.jl")
include("drafting_plot_appearance.jl")
include("drafting_clipboard_transport.jl")
include("drafting_clipboard_commands.jl")
include("drafting_blocks.jl")
include("drafting_block_text.jl")
include("drafting_block_addition.jl")
include("drafting_measurements.jl")

@info "AIMORAService GUI040 test phase" phase = "complete"

include("local_listener_endpoints.jl")

include("protocol_schema_consistency.jl")

include("drafting_block_axis_scaling.jl")

include("drafting_block_properties.jl")

include("drafting_rotation.jl")
include("drafting_line_trim.jl")
include("drafting_path_rejection_recovery.jl")
include("drafting_links.jl")
include("drafting_ellipse_scene.jl")
include("drafting_arc_points.jl")
include("drafting_symbols.jl")
include("semantic_projection_movement.jl")
include("drafting_layout.jl")
include("drafting_inspection.jl")
include("transformer_inputs.jl")
include("winding_metadata.jl")
include("industrial_equipment.jl")
include("industrial_placement.jl")
include("balanced_feeder.jl")
include("drafting_curve_editing.jl")
include("drafting_path_vertices.jl")
include("conductor_route_grips.jl")
include("terminal_feeder.jl")
include("direct_conductor.jl")
include("drafting_stale_operations.jl")
include("drafting_analytic_transform_bounds.jl")
include("drafting_ellipse_axes.jl")

include("drafting_entity_appearance_matrix.jl")

include("cable_draft.jl")
include("load_draft.jl")
