# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Versioned local process and protocol boundary between AIMORA Julia semantics and native clients."""
module AIMORAService

import Base: isvalid

using JSON3
using PrecompileTools: @compile_workload
import AIMORA
import AIMORACatalogs
import AIMORALayout
import AIMORAProject
import AIMORAReporting
import AIMORASymbols
using Dates
using SHA
using Sockets
using UUIDs

include("types.jl")
include("framing.jl")
include("security.jl")
include("new_project_paths.jl")
include("workers.jl")
include("inspection.jl")
include("semantic_editing.jl")
include("server.jl")
include("drafting_session.jl")
include("drafting_exchange.jl")
include("drafting_studies.jl")
include("drafting_equipment.jl")
include("drafting_transformers.jl")
include("drafting_nameplates.jl")
include("balanced_feeder.jl")
include("equipment_calculations.jl")
include("conductor_results.jl")
include("terminal_feeder.jl")
include("conductor_feeder.jl")
include("drafting_clipboard_transport.jl")
include("drafting_block_metadata.jl")
include("drafting_block_transforms.jl")
include("drafting_measurements.jl")
include("project_creation.jl")
include("cli.jl")
include("generator.jl")
include("drafting_precompile.jl")

export BINARY_FRAME,
       CAPABILITIES,
       CONTROL_FRAME,
       FRAME_HEADER_BYTES,
       FRAME_MAGIC,
       PROTOCOL_VERSION,
       SERVICE_VERSION,
       WORKER_PROTOCOL_VERSION,
       Frame,
       FrameKind,
       InspectionProvider,
       SemanticEditProvider,
       PathPolicy,
       ServiceConfiguration,
       ServiceError,
       ServiceLimits,
       ServiceReply,
       confine_existing_file,
       constant_time_equal,
       decode_binary_payload,
       decode_control_message,
       encode_binary_payload,
       encode_control_message,
       encode_frame,
       generate_cpp_bindings,
       register_inspection_provider!,
       register_semantic_edit_provider!,
       read_frame,
       run_cli,
       serve,
       unregister_inspection_provider!,
       unregister_semantic_edit_provider!,
       write_frame

end
