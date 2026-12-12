# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export save_project_directory

function _publish_directory_document(stage::String, relative::String,
        node::AIMORAFormats.FormatNode, policy::AIMORAFormats.FormatInputPolicy)
    serialized = AIMORAFormats.serialize_restricted_yaml(node; policy)
    AIMORAFormats.format_succeeded(serialized) || _semantic_fail(
        :project_directory_serialization_failed, "A project section could not be serialized.")
    _write_project_bytes(joinpath(stage, relative), collect(serialized.value.bytes); overwrite = false)
    return _format_mapping("\$include" => _format_string(relative))
end

function _publish_new_project_directory(stage::String, destination::String)
    outcome = AIMORAFormats._rename_directory_noreplace(stage, destination)
    outcome === :published && return nothing
    outcome === :exists && _semantic_fail(
        :project_output_exists, "Project directory appeared during publication.")
    _semantic_fail(:project_publication_boundary,
        "Atomic publication of a new project directory is unavailable on this platform.")
end

"""Publish a new split-section project directory; never overwrite existing work."""
function save_project_directory(directory::AbstractString, project::CanonicalProject;
        policy::AIMORAFormats.FormatInputPolicy = AIMORAFormats.FormatInputPolicy())
    validate_project(project)
    root = project_format_node(project)
    requested = abspath(String(directory))
    (ispath(requested) || islink(requested)) && _semantic_fail(
        :project_output_exists, "Project directory already exists; explicit reviewed update is required.")
    parent = dirname(requested)
    mkpath(parent)
    parent = realpath(parent)
    destination = joinpath(parent, basename(requested))
    mktempdir(parent; prefix = ".aimora-project-publish-") do stage
        dirname(abspath(stage)) == parent && dirname(destination) == parent && !islink(stage) ||
            _semantic_fail(:project_publication_boundary, "Publication paths escaped the requested parent.")
        entries = _mapping_entries(root)
        if haskey(entries, "semantic_views")
            semantic = _mapping_entries(entries["semantic_views"])
            sections = (("nodes", "model/nodes.yaml"), ("ports", "model/ports.yaml"),
                ("physical_connections", "model/connections.yaml"), ("assets", "model/assets.yaml"),
                ("projections", "views/projections.yaml"))
            for (key, relative) in sections
                haskey(semantic, key) || continue
                semantic[key] = _publish_directory_document(stage, relative, semantic[key], policy)
            end
            entries["semantic_views"] = _format_mapping(
                (key => semantic[key] for key in sort!(collect(keys(semantic))))...)
        end
        if haskey(entries, "drawings")
            entries["drawings"] = _publish_directory_document(stage, "views/drawings.yaml",
                entries["drawings"], policy)
        end
        published_root = _format_mapping(
            (key => entries[key] for key in sort!(collect(keys(entries))))...)
        serialized = AIMORAFormats.serialize_restricted_yaml(published_root; policy)
        AIMORAFormats.format_succeeded(serialized) || _semantic_fail(
            :project_directory_serialization_failed, "Project root could not be serialized.")
        _write_project_bytes(joinpath(stage, "project.aimora.yaml"),
            collect(serialized.value.bytes); overwrite = false)
        reopened = open_project(stage)
        isnothing(reopened.value) && _semantic_fail(:project_directory_validation_failed,
            "Staged project failed canonical include/semantic validation: $(reopened.diagnostics)")
        restored = reopened.value.project
        restored.graphs == project.graphs &&
            project_physics_hash(restored) == project_physics_hash(project) &&
            project_view_hash(restored) == project_view_hash(project) ||
            _semantic_fail(:project_directory_identity_mismatch,
                "Staged publication changed canonical model, graph or view identity.")
        _publish_new_project_directory(stage, destination)
        return serialized
    end
end
