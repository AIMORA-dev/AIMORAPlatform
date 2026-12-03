# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORALayout
using AIMORAProject

function schematic_main(arguments)
    length(arguments) >= 2 || error(
        "Usage: julia bin/aimora.jl schematic MODEL.jl OUTPUT.aimora.yaml [--open]")
    model_path, destination = abspath.(arguments[1:2])
    output_path = endswith(lowercase(destination), ".aimora.yaml") ? destination :
        joinpath(destination, "project.aimora.yaml")
    options = arguments[3:end]
    all(option == "--open" for option in options) || error("Unknown schematic option")
    count(==("--open"), options) <= 1 || error("Repeated --open option")
    isfile(model_path) || error("Model file does not exist: $model_path")
    ispath(output_path) && error("Refusing to overwrite an existing project: $output_path")
    # Executes trusted Julia code; never infers engineering meaning from source text.
    model_module = Module(:StudioModelInput)
    Base.include(model_module, model_path)
    isdefined(model_module, :studio_model) || error(
        "Model file must define studio_model() returning (project=CanonicalProject, request=LayoutRequest)")
    model = Base.invokelatest(() -> getfield(model_module, :studio_model)())
    model isa NamedTuple && haskey(model, :project) && haskey(model, :request) ||
        error("studio_model() must return named project and request fields")
    model.project isa CanonicalProject || error("project must be a canonical AIMORAProject object")
    model.request isa LayoutRequest || error("request must be an AIMORALayout LayoutRequest")
    elapsed = @elapsed result = generate_schematic(model.project, model.request)
    saved = endswith(lowercase(destination), ".aimora.yaml") ?
        save_project(output_path, result.project) : save_project_directory(destination, result.project)
    isnothing(saved.value) && error("Project serialization failed: $(saved.diagnostics)")
    println("Saved editable schematic: ", output_path)
    println("Layout time: ", elapsed, " seconds; placements: ", length(result.plan.placements),
        "; routes: ", length(result.plan.routes))
    if "--open" in options
        workspace = normpath(joinpath(@__DIR__, "..", "..", ".."))
        launcher = joinpath(workspace, "bin", "aimora.jl")
        run(`$(Base.julia_cmd()) $launcher studio $output_path`)
    end
    return result
end

schematic_main(ARGS)
