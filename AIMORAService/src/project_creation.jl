# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
_project_owner_licence() = AIMORAProject.LicenceIdentity("LicenseRef-User", "Rights defined by the project owner")

_new_drawing_project_id(identity::UUID) = AIMORAProject.ProjectId("project.p" * replace(string(identity), "-" => ""))

# Git can check out the single-line example with either LF or CRLF at EOF.
# Authenticate the entire file before writing and preserve the installed bytes.
function _stage_industrial_feeder(staged::String, bytes::Vector{UInt8})
    bytes2hex(sha256(bytes)) in (
        "f7fd202666cb67782057fe0103cff86d64ed9057b029dad2023f8080c2c6447d",
        "6c75c15bcf62a8bf777d747425e10042586eb925de90afaa10bfa0b2ad9d28a5",
    ) || throw(ServiceError("INVALID_PROJECT", "Check the installed industrial feeder version."))
    write(staged, bytes)
end

function _create_drawing_project!(state::ServiceState, parameters::AbstractDict)
    all(key -> key in ("path", "name", "mode"), keys(parameters)) || throw(ServiceError(
        "INVALID_REQUEST", "New Drawing accepts a destination path, project name, and drawing mode."))
    mode = get(parameters, "mode", "drafting")
    mode in ("drafting", "circuit", "industrial_feeder") || throw(ServiceError("INVALID_REQUEST", "Choose drafting, circuit or industrial feeder mode."))
    requested_path = _required_string(parameters, "path";
        maximum_bytes = state.configuration.limits.max_path_bytes)
    name = _required_string(parameters, "name"; maximum_bytes = 1024)
    path = confine_new_project_file(state.path_policy, requested_path)
    endswith(lowercase(path), ".aimora.yaml") || throw(ServiceError(
        "INVALID_REQUEST", "New drawings use the .aimora.yaml file extension."))
    length(state.projects) < state.configuration.limits.max_pending_requests || throw(ServiceError(
        "RESOURCE_TOO_LARGE", "Too many project references are open."))
    identity = uuid4()
    licence = _project_owner_licence()
    source = AIMORAProject.ProvenanceSource(AIMORAProject.ProjectId("source.new.drawing"),
        "User-created drawing; rights are defined by the project owner.", licence)
    namespace = AIMORAProject.NamespaceId("user.project" * replace(string(identity), "-" => ""))
    registry = AIMORAProject.SemanticSchemaRegistry([
        AIMORAProject.NamespaceRegistration(namespace, identity, licence, source)])
    metadata = AIMORAProject.ProjectMetadata(
        AIMORAProject.ObjectIdentity(_new_drawing_project_id(identity)),
        name, namespace, v"1.0.0", now(UTC), source)
    project = mode == "circuit" ? _new_circuit_drawing(metadata, registry) :
        AIMORAProject.new_drawing_project(metadata, registry)
    mktempdir(dirname(path); prefix = ".aimora-create-") do staging_root
        staged = joinpath(staging_root, "drawing.aimora.yaml")
        if mode == "industrial_feeder"
            # Only the distributed example may be copied, never a caller-supplied source.
            template = joinpath(pkgdir(AIMORACatalogs),"..","AIMORACases","examples","core",
                "balanced_feeder","feeder.aimora.yaml")
            isfile(template) || throw(ServiceError("RESOURCE_NOT_FOUND",
                "Install AIMORAResources with the balanced industrial feeder example."))
            bounded_file_size(template,state.configuration.limits.max_project_bytes)
            _stage_industrial_feeder(staged, read(template))
        else
            AIMORAProject.save_project(staged, project)
        end
        bounded_file_size(staged, state.configuration.limits.max_project_bytes)
        confine_new_project_file(state.path_policy, path)
        try
            # Hard-link publication is atomic and cannot replace an existing destination.
            Base.Filesystem.hardlink(staged, path)
        catch
            (ispath(path) || islink(path)) && throw(ServiceError(
                "PROJECT_ALREADY_EXISTS", "The destination was created by another writer."))
            throw(ServiceError("PROJECT_CREATE_FAILED", "The filesystem could not publish the new project safely."))
        end
    end
    return _open_project!(state, Dict("path" => path, "mode" => "drafting"))
end
