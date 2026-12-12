# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DirectConductorServiceTests

using AIMORAProject, AIMORAService, Test

@testset "Direct conductor retains terminal identities across save and history" begin
    example = Module(gensym(:DirectConductorModel))
    source = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources", "docs", "examples",
        "registered_bus_schematic.jl")
    Base.include(example, source)
    base = Base.invokelatest(getfield(example, :studio_model)).project
    port = only(base.graphs.ports)
    other_port = SemanticPort(ObjectIdentity(ProjectId("port.bus.alternate")),
        port.owner, port.domain, port.direction, collect(port.carriers), port.provenance;
        nominal_level = port.nominal_level)
    view = only(base.drawings.views)
    layer = only(base.drawings.layers)
    projection = ViewProjection(ObjectIdentity(ProjectId("projection.bus.test")), view.semantic_view,
        port.owner, view.provenance)
    placement = DrawingProjection(ObjectIdentity(ProjectId("drawing.projection.bus.test")),
        view.identity.id, projection.identity.id, layer.identity.id, DrawingCoordinate(0 // 1, 0 // 1),
        parse_exact_decimal("0"), parse_exact_decimal("1"), view.provenance;
        terminal_bindings = [
            DrawingTerminalBinding(port.identity.id, "power.busbar", "left"),
            DrawingTerminalBinding(other_port.identity.id, "power.busbar", "right"),
        ])
    drawing = DrawingWorkspace(documents = collect(base.drawings.documents), views = [view],
        layers = [layer], projections = [placement])
    graph = SemanticGraphs(ports = [port, other_port], view_projections = [projection])
    project = verified_project(CanonicalProject(base.metadata, base.registry, base.units, collect(base.records),
        graph, base.asset_library, base.hierarchy, base.control_system, base.event_scenarios,
        base.orchestration, drawing))
    mktempdir() do directory
        compact = joinpath(directory, "wire.aimora.yaml")
        split = joinpath(directory, "split")
        @test save_project(compact, project).value !== nothing
        @test save_project_directory(split, project).value !== nothing
        service = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(directory, "wire.sock"),
            session_token = repeat("d", 64), allowed_roots = [directory]))
        dispatch(method, params) =
            AIMORAService.dispatch_request!(service, string(gensym(:wire)), method, params).result
        request_open(path) = dispatch("project.open", Dict("path" => path, "mode" => "drafting"))
        baseline = request_open(compact)
        targets = only(baseline["drawing_scene"]["symbol_instances"])["electrical_ports"]
        @test all(row -> row["open"] && !isempty(row["label"]), targets)
        ids = [row["id"] for row in targets]
        endpoints = [row["point"] for row in targets]
        @test Set(ids) == Set([port.identity.id.value, other_port.identity.id.value])
        @test endpoints[1] != endpoints[2]
        points = [endpoints[1], [0.0, 40.0], endpoints[2]]
        function edit(state, operation, revision; owners = String[], vertices = [], attributes = Dict{String,Any}())
            dispatch("semantic.commit", Dict("project_id" => state["project_id"],
                "base_revision" => revision, "transaction_id" => string(gensym(:conductor)),
                "operation" => operation, "semantic_ids" => owners, "points" => vertices,
                "attributes" => attributes))
        end
        split_open = request_open(joinpath(split, "project.aimora.yaml"))
        split_files = [joinpath(path, file) for (path, _, names) in walkdir(split)
            for file in names if endswith(file, ".yaml")]
        split_bytes = read.(split_files)
        @test_throws "needs coherent multi-section publication" edit(split_open, "conductor.connect",
            split_open["revision"]; owners = ids, vertices = points)
        @test read.(split_files) == split_bytes
        initial_bytes = read(compact)
        @test_throws "must identify one visible registered terminal" edit(baseline, "conductor.connect",
            baseline["revision"]; owners = reverse(ids), vertices = points)
        @test dispatch("project.describe", Dict("project_id" => baseline["project_id"])) == baseline
        wired = edit(baseline, "conductor.connect", baseline["revision"]; owners = ids, vertices = points)
        @test wired["status"] == "accepted"
        @test "study_results" in wired["invalidations"]
        paths = filter(row -> haskey(row, "electrical_node"), wired["drawing_scene"]["items"])
        @test length(paths) == 2
        node = only(unique(row["electrical_node"] for row in paths))
        for route in paths
            target = Dict("project_id" => baseline["project_id"], "asset_id" => node,
                "projection_id" => route["owner_id"], "view_id" => baseline["drawing_view_id"])
            inspection = dispatch("inspector.describe", target)
            pins = inspection["values"]["connection.pins"]["value"]
            @test all(id -> occursin(id, pins), ids)
            @test_throws AIMORAService.ServiceError dispatch("inspector.describe",
                merge(target, Dict("asset_id" => "node.unrelated")))
        end
        owner = [placement.identity.id.value]
        @test_throws "quarter-turn" edit(baseline, "modify.rotate", wired["revision"];
            owners = owner, vertices = [[0., 0.]], attributes = Dict("angle_degrees" => "45"))
        rotated = edit(baseline, "modify.rotate_quarter", wired["revision"];
            owners = owner, vertices = [[0., 0.]])
        rotated_scene = rotated["drawing_scene"]
        turned = only(s for s in rotated_scene["symbol_instances"] if s["owner_id"] == port.owner.value)
        pins = Dict(row["id"] => row["point"] for row in turned["electrical_ports"])
        @test all(pins[id] == [-point[2], point[1]] for (id, point) in zip(ids, endpoints))
        routes = filter(row -> haskey(row, "electrical_node"), rotated_scene["items"])
        @test Set(first(row["points"]) for row in routes) == Set(values(pins))
        @test all(row -> last(row["points"]) == [0., 40.] && row["electrical_node"] == node, routes)
        unturned = edit(baseline, "edit.undo", rotated["revision"])
        @test unturned["drawing_scene"] == wired["drawing_scene"]
        restored = edit(baseline, "edit.undo", unturned["revision"])
        @test restored["drawing_scene"] == baseline["drawing_scene"]
        @test !restored["modified"]
        repeated = edit(baseline, "edit.redo", restored["revision"])
        @test repeated["drawing_scene"] == wired["drawing_scene"]
        @test read(compact) == initial_bytes
        @test dispatch("project.save", Dict("project_id" => baseline["project_id"],
            "base_revision" => repeated["revision"]))["saved"]
        reopened = open_project(compact).value.project
        @test reopened.graphs.ports == project.graphs.ports
        @test Set(c.port.value for c in reopened.graphs.physical_connections) == Set(ids)
        @test length(reopened.graphs.nodes) == 1
        @test Set(r.semantic_connection for r in reopened.drawings.routes) ==
            Set(c.identity.id for c in reopened.graphs.physical_connections)
        @test all(last(r.points) == DrawingCoordinate(0 // 1, 40 // 1) for r in reopened.drawings.routes)
        dispatch("project.close", Dict("project_id" => baseline["project_id"]))
        @test request_open(compact)["drawing_scene"] == wired["drawing_scene"]
    end
end

end
