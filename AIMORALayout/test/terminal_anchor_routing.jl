# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module TerminalAnchorRoutingTests
using Test
using AIMORAProject
using AIMORALayout

@testset "Exact canonical terminal anchor routing" begin
    revision = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    project = revision.project
    physical_before = project_physics_hash(project)
    port = only(project.graphs.ports)
    connection = only(project.graphs.physical_connections)
    point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    origin = point("10", "20")
    destination = point("100", "110")
    placements = [
        LayoutPlacement(port.owner, ProjectId("semantic.source"), ProjectId("drawing.source"), origin, 10, 10, 0, 1, true),
        LayoutPlacement(connection.node, ProjectId("semantic.target"), ProjectId("drawing.target"), destination, 10, 10, 1, 1, true),
    ]
    owners = Dict(item.semantic_owner => nothing for item in placements)
    edges = AIMORALayout._layout_edges(project, owners)
    for offset in (point("0.25", "0.5"), point("-20.125", "10.5"), point("40", "0"))
        request = LayoutRequest(ProjectId("view.anchor"), ProjectId("layer.anchor"), port.provenance;
            terminal_anchors = [port.identity.id => offset])
        plans, _ = AIMORALayout._route_records(project, request, placements, edges, Set(keys(owners)))
        @test length(plans) == 1
        points = only(plans).points
        @test first(points) == translate_drawing_coordinate(origin, offset)
        @test last(points) == destination
        @test all(a.x == b.x || a.y == b.y for (a, b) in zip(points[1:end-1], points[2:end]))
        @test only(plans).semantic_connection == connection.identity.id
        legacy = LayoutRequest(request.mode, request.view, request.layer, request.focus,
            request.manual_records, request.node_metrics, request.labels, request.repeated_bays,
            request.rank_hints, request.origin_x, request.origin_y, request.options, request.provenance)
        @test isempty(legacy.terminal_anchors)
        @test legacy.view == request.view
        converted = LayoutRequest(request.mode, request.view, request.layer, request.focus,
            request.manual_records, request.node_metrics, request.labels, request.repeated_bays,
            request.rank_hints, Int32(0), Int32(0), request.options, request.provenance)
        @test converted.origin_x === 0
        @test converted.origin_y === 0
    end
    offset = point("0.25", "0.5")
    @test_throws ArgumentError LayoutRequest(ProjectId("view.anchor"), ProjectId("layer.anchor"),
        port.provenance; terminal_anchors = [port.identity.id => offset, port.identity.id => offset])
    unknown = LayoutRequest(ProjectId("view.anchor"), ProjectId("layer.anchor"), port.provenance;
        terminal_anchors = [ProjectId("port.unknown") => offset])
    @test_throws ArgumentError AIMORALayout._route_records(project, unknown, placements, edges, Set(keys(owners)))
    for core in ([point("0", "0"), point("0", "10"), point("0", "20")],
                 [point("0", "0"), point("10", "0"), point("20", "0")])
        repaired = AIMORALayout._exact_route_endpoints(core, point("0.25", "0.5"), point("20.75", "20.5"))
        @test first(repaired) == point("0.25", "0.5")
        @test last(repaired) == point("20.75", "20.5")
        @test all(a.x == b.x || a.y == b.y for (a, b) in zip(repaired[1:end-1], repaired[2:end]))
    end
    @test project_physics_hash(project) == physical_before
end
println("EXACT_TERMINAL_ANCHOR_ROUTING_OWNER_VERIFIED")
end
