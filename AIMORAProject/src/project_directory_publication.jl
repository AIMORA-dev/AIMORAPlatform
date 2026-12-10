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
    # The existence check and publication must be one filesystem operation.
    # Base.mv may replace a concurrently created empty directory or fall back to copying.
    @static if Sys.iswindows()
        moved = ccall((:MoveFileExW, "kernel32"), stdcall, Int32,
            (Ptr{UInt16}, Ptr{UInt16}, UInt32), Base.cwstring(stage),
            Base.cwstring(destination), 0)
        moved != 0 && return nothing
        code = Base.Libc.GetLastError()
        # ERROR_FILE_EXISTS and ERROR_ALREADY_EXISTS
        code in (80, 183) || Base.windowserror("Publish project directory", code)
    elseif Sys.islinux() || Sys.isapple()
        @static if Sys.islinux()
            at_fdcwd = Cint(-100)
            rename_noreplace = Cuint(1)
            moved = ccall(:renameat2, Cint, (Cint, Cstring, Cint, Cstring, Cuint),
                at_fdcwd, stage, at_fdcwd, destination, rename_noreplace)
        else
            rename_excl = Cuint(0x00000004)
            moved = ccall(:renamex_np, Cint, (Cstring, Cstring, Cuint),
                stage, destination, rename_excl)
        end
        moved == 0 && return nothing
        code = Base.Libc.errno()
        code == Base.Libc.EEXIST || throw(SystemError("Publish project directory", code))
    else
        _semantic_fail(:project_publication_boundary,
            "Atomic publication of a new project directory is unavailable on this platform.")
    end
    _semantic_fail(:project_output_exists, "Project directory appeared during publication.")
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
