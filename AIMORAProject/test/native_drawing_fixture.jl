using AIMORAProject
using AIMORAFormats: format_succeeded, parse_restricted_yaml

if length(ARGS) == 2 && ARGS[1] == "--verify-exact-line"
    parsed = parse_restricted_yaml(read(ARGS[2]); source_name = basename(ARGS[2]))
    format_succeeded(parsed) || error("saved drawing YAML did not parse")
    decoded = project_from_format(parsed.value.root)
    format_succeeded(decoded) || error("saved drawing did not decode canonically")
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    expected = [
        coordinate("10.1000000000000000000000000000000001", "50"),
        coordinate("10.3000000000000000000000000000000001", "70"),
    ]
    any(entity -> entity.kind == ProjectId("entity.line") && collect(entity.points) == expected,
        decoded.value.drawings.entities) || error("native typed coordinates lost exact decimal precision")
    println("Saved native command coordinates match exact canonical decimals")
    exit(0)
end

if length(ARGS) == 3 && ARGS[1] == "--verify-reversed-route"
    project = open_project(ARGS[2]).value.project
    route = only(project.drawings.routes)
    coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    route.identity.id == ProjectId("drawing.route.unbound") || error("route identity changed")
    isnothing(route.semantic_connection) || error("drafting route gained electrical binding")
    collect(route.points) == [coordinate("10", "10"), coordinate("5", "5"), coordinate("0", "0")] || error("route geometry changed")
    boundary = only(project.drawings.entities)
    boundary.identity.id == ProjectId("drawing.route.boundary") || error("boundary identity changed")
    collect(boundary.points) == [coordinate("15", "0"), coordinate("15", "20")] || error("boundary geometry changed")
    project_physics_hash(project).sha256 == ARGS[3] || error("drafting changed physics")
    println("UNBOUND_ROUTE_REOPEN_VERIFIED")
    exit(0)
end
unbound_route = length(ARGS) == 2 && ARGS[1] == "--unbound-route"
length(ARGS) == 1 || unbound_route || error("expected an isolated destination project path")
destination = last(ARGS)
base = include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))
project = base.project
provenance = project.metadata.provenance
document_id = ProjectId("drawing.document")
view_id = ProjectId("drawing.model")
layer_id = ProjectId("drawing.layer")
workspace = DrawingWorkspace(
    documents = [DrawingDocument(ObjectIdentity(document_id), "Native Drawing", [view_id], ProjectId[], provenance)],
    views = [DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, provenance)],
    layers = [DrawingLayer(ObjectIdentity(layer_id), document_id, "Drafting", provenance)],
    routes = unbound_route ? [DrawingRoute(ObjectIdentity(ProjectId("drawing.route.unbound")), view_id, layer_id,
        [DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y)) for (x, y) in (("0", "0"), ("5", "5"), ("10", "10"))], provenance)] : DrawingRoute[],
    entities = unbound_route ? [DrawingEntity(ObjectIdentity(ProjectId("drawing.route.boundary")), view_id, layer_id, ProjectId("entity.line"),
        [DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y)) for (x, y) in (("15", "0"), ("15", "20"))], provenance)] : DrawingEntity[],
)
drawing_project = CanonicalProject(
    project.metadata, project.registry, project.units, collect(project.records),
    project.graphs, project.asset_library, project.hierarchy, project.control_system,
    project.event_scenarios, project.orchestration, workspace,
)
result = save_project(destination, drawing_project)
isfile(destination) || error("canonical drawing fixture was not saved: $(result)")
unbound_route && println("UNBOUND_ROUTE_PHYSICS=", project_physics_hash(drawing_project).sha256)
