# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module SchematicRouteCoverageTests
using Test
using AIMORAProject
using AIMORALayout

@testset "Generated schematic canonical route coverage" begin
    revision = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl"))
    project = revision.project
    connection = only(project.graphs.physical_connections)
    port = only(project.graphs.ports)
    position = DrawingCoordinate(parse_exact_decimal("0"), parse_exact_decimal("0"))
    owners = [port.owner, connection.node]
    placements = [LayoutPlacement(owner, ProjectId("semantic.owner$index"), ProjectId("drawing.owner$index"),
        position, 10, 10, 0, 1, false) for (index, owner) in enumerate(owners)]
    route = LayoutRoutePlan(connection.identity.id, ProjectId("route.coverage"), [position, position])
    plan(routes; members = placements) = LayoutPlan(LayoutInitial, ProjectId("view.coverage"),
        members, routes, LayoutLabelPlan[], LayoutBoundary[], LayoutPage[])
    @test isnothing(validate_schematic_route_coverage(project, plan([route])))
    failure = try
        validate_schematic_route_coverage(project, plan(LayoutRoutePlan[]))
        nothing
    catch error
        error
    end
    @test failure isa ArgumentError
    @test occursin(connection.identity.id.value, sprint(showerror, failure))
    @test occursin(connection.port.value, sprint(showerror, failure))
    @test occursin(connection.node.value, sprint(showerror, failure))
    @test_throws ArgumentError validate_schematic_route_coverage(project, plan([route, route]))
    unknown = LayoutRoutePlan(ProjectId("connection.unknown"), ProjectId("route.unknown"), [position, position])
    @test_throws ArgumentError validate_schematic_route_coverage(project, plan([unknown]))
    @test isnothing(validate_schematic_route_coverage(project,
        plan(LayoutRoutePlan[]; members = placements[1:1])))
    @test project.graphs.physical_connections[1].identity.id == connection.identity.id
end
println("SCHEMATIC_CANONICAL_ROUTE_COVERAGE_VERIFIED")
end
