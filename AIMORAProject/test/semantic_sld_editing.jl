using Dates

@testset "semantic SLD edits preserve topology and projection boundaries" begin
    drawing = drawing_project_fixture()
    assets = asset_fixture()
    placed_asset = CanonicalAsset(
        project_record(drawing.project, ProjectId("bus.MV")).identity,
        assets.asset.asset_type,
        AssetProperty[],
        StudyRealization[],
        drawing.provenance,
    )
    placed_port = SemanticPort(
        ObjectIdentity(ProjectId("port.bus_MV.terminal")),
        placed_asset.identity.id,
        electrical_ac_domain(),
        PortBidirectional,
        drawing.carriers,
        drawing.provenance;
        nominal_level = drawing.nominal,
    )
    semantic_projection = ViewProjection(
        ObjectIdentity(ProjectId("projection.bus_MV.asset")),
        ProjectId("bus.MV"),
        placed_asset.identity.id,
        drawing.provenance,
    )
    drawing_projection = DrawingProjection(
        ObjectIdentity(ProjectId("drawing.projection.bus_MV.asset")),
        drawing.model_view.identity.id,
        semantic_projection.identity.id,
        drawing.layer.identity.id,
        drawing.coordinate("55", "25"),
        parse_exact_decimal("0"),
        parse_exact_decimal("1"),
        drawing.provenance,
    )
    placement = plan_equipment_placement(
        drawing.project,
        ProjectId("action.place_equipment"),
        placed_asset,
        [placed_port],
        semantic_projection,
        drawing_projection,
    )
    @test placement.physical_topology_changed
    placed = replay_commands(drawing.project, collect(placement.commands))
    @test canonical_asset(placed, placed_asset.identity.id) == placed_asset
    @test any(port -> port.identity.id == placed_port.identity.id, placed.graphs.ports)
    @test any(
        projection -> projection.semantic_owner == placed_asset.identity.id,
        placed.graphs.view_projections,
    )

    @testset "Explicit contacts share a node without merging a crossing" begin
        additional = [SemanticPort(ObjectIdentity(ProjectId("port.tie.p$i")), owner,
            electrical_ac_domain(), PortBidirectional, drawing.carriers, drawing.provenance;
            nominal_level = drawing.nominal) for (i,owner) in enumerate(
                (placed_asset.identity.id, drawing.port.owner, drawing.port.owner))]
        ready = replay_commands(placed, [ProjectCommand(ProjectId("command.terminal.p$i"),
            AddGraphElementPatch(port)) for (i,port) in enumerate(additional)])
        taps = [placed_port.identity.id,additional[1].identity.id]
        function connect_tap(project,i,contacts)
            AIMORAProject._plan_direct_conductor(project,ProjectId("action.tap.p$i"),drawing.model_view,
                drawing.layer.identity.id,[taps[i],additional[i+1].identity.id],
                [drawing.coordinate("5","5"),drawing.coordinate("15","25")];
                common_contacts=contacts)
        end
        @test semantic_error_code(() -> connect_tap(ready,1,[taps[1],taps[1]])) ==
            :invalid_bus_contacts
        @test semantic_error_code(() -> connect_tap(ready,1,[taps[1],drawing.port.identity.id])) ==
            :invalid_bus_contacts
        branch = replay_commands(ready,collect(connect_tap(ready,1,taps).commands))
        paired = replay_commands(branch,collect(connect_tap(branch,2,reverse(taps)).commands))
        attached = [c for c in paired.graphs.physical_connections if c.port in taps]
        @test length(attached) == 2
        @test length(paired.graphs.nodes) == length(ready.graphs.nodes) + 1
        @test first(attached).node == last(attached).node
        @test all(n -> n.identity.id != first(attached).node,ready.graphs.nodes)
        @test paired.drawings.projections == ready.drawings.projections
        @test semantic_error_code(() -> connect_tap(paired,2,taps)) == :connected_direct_conductor_port
    end

    base = initial_revision(
        drawing.project,
        ContentDigest(repeat("1", 64)),
        project_resolved_hash(drawing.project),
        RevisionProvenance(
            ProjectId("action.semantic_sld_base"),
            DateTime(2026, 9, 4, 16, 0, 0),
            drawing.provenance,
        ),
    )
    transaction = begin_project_transaction(base)
    @test apply_semantic_sld_edit!(transaction, placement) === transaction
    @test transaction.working == placed

    function scale_projection(factor)
        AIMORAProject.plan_projection_scale(placed, ProjectId("action.scale_projection"),
            drawing_projection, drawing.coordinate("45", "15"), parse_exact_decimal(factor),
            (_, _) -> nothing)
    end
    resized = scale_projection("1.5")
    @test !resized.physical_topology_changed
    larger = replay_commands(placed, collect(resized.commands))
    scaled = only(item for item in larger.drawings.projections if item.identity == drawing_projection.identity)
    @test scaled.position == drawing.coordinate("60", "30")
    @test scaled.scale == parse_exact_decimal("1.5")
    @test project_physics_hash(larger) == project_physics_hash(placed)

    removal = plan_projection_removal(
        placed,
        ProjectId("action.remove_projection"),
        drawing_projection.identity.id,
    )
    @test !removal.physical_topology_changed
    without_projection = replay_commands(placed, collect(removal.commands))
    @test project_physics_hash(without_projection) == project_physics_hash(placed)
    @test any(asset -> asset.identity.id == placed_asset.identity.id, without_projection.asset_library.assets)
    @test any(port -> port.identity.id == placed_port.identity.id, without_projection.graphs.ports)

    second_projection = ViewProjection(
        ObjectIdentity(ProjectId("projection.bus_MV.asset.second")),
        ProjectId("bus.MV"),
        placed_asset.identity.id,
        drawing.provenance,
    )
    second_drawing_projection = DrawingProjection(
        ObjectIdentity(ProjectId("drawing.projection.bus_MV.asset.second")),
        drawing.model_view.identity.id,
        second_projection.identity.id,
        drawing.layer.identity.id,
        drawing.coordinate("60", "30"),
        parse_exact_decimal("0"),
        parse_exact_decimal("1"),
        drawing.provenance,
    )
    multi_view = replay_commands(placed, [
        ProjectCommand(
            ProjectId("command.add_second_semantic_projection"),
            AddGraphElementPatch(second_projection),
        ),
        ProjectCommand(
            ProjectId("command.add_second_drawing_projection"),
            AddDrawingRecordPatch(second_drawing_projection),
        ),
    ])

    caption = DrawingLabel(ObjectIdentity(ProjectId("drawing.label.bus_MV.tag")),
        drawing.model_view.identity.id, drawing.layer.identity.id, drawing.coordinate("62", "32"),
        "MV", drawing.provenance; bound_owner = placed_asset.identity.id, bound_field = "designator")
    attach_tag(project) = replay_commands(project, [ProjectCommand(ProjectId("command.add_bus_tag"),
        AddDrawingRecordPatch(caption))])
    @test only(AIMORAProject._attached_captions(attach_tag(placed), drawing_projection, scaled)).anchor ==
        drawing.coordinate("70.5", "40.5")
    @test_throws SemanticValidationError AIMORAProject._attached_captions(
        attach_tag(multi_view), drawing_projection, scaled)

    junction = GraphNode(
        ObjectIdentity(ProjectId("node.bus_tie")),
        electrical_ac_domain(),
        drawing.carriers,
        drawing.provenance;
        nominal_level = drawing.nominal,
    )
    connections = [
        PhysicalConnection(
            ObjectIdentity(ProjectId("connection.bus_HV.tie")),
            drawing.port.identity.id,
            junction.identity.id,
            [CarrierMapping(carrier, carrier) for carrier in drawing.carriers],
            drawing.provenance,
        ),
        PhysicalConnection(
            ObjectIdentity(ProjectId("connection.bus_MV.tie")),
            placed_port.identity.id,
            junction.identity.id,
            [CarrierMapping(carrier, carrier) for carrier in drawing.carriers],
            drawing.provenance,
        ),
    ]
    routes = [
        DrawingRoute(
            ObjectIdentity(ProjectId("drawing.route.bus_HV.tie")),
            drawing.model_view.identity.id,
            drawing.layer.identity.id,
            [drawing.coordinate("25", "25"), drawing.coordinate("40", "30")],
            drawing.provenance;
            semantic_connection = connections[1].identity.id,
        ),
        DrawingRoute(
            ObjectIdentity(ProjectId("drawing.route.bus_MV.tie")),
            drawing.model_view.identity.id,
            drawing.layer.identity.id,
            [drawing.coordinate("60", "30"), drawing.coordinate("40", "30")],
            drawing.provenance;
            semantic_connection = connections[2].identity.id,
        ),
    ]
    conductor = plan_typed_conductor(
        multi_view,
        ProjectId("action.connect_typed_ports"),
        junction,
        connections,
        routes,
    )
    connected = replay_commands(multi_view, collect(conductor.commands))
    @test issubset(
        Set([drawing.port.identity.id, placed_port.identity.id]),
        Set(getfield.(connected.graphs.physical_connections, :port)),
    )

    moved_route = DrawingRoute(
        routes[2].identity,
        routes[2].view,
        routes[2].layer,
        [
            drawing.coordinate("60", "30"),
            drawing.coordinate("50", "35"),
            drawing.coordinate("40", "30"),
        ],
        drawing.provenance;
        semantic_connection = routes[2].semantic_connection,
    )
    route_edit = plan_conductor_route_edit(
        connected,
        ProjectId("action.edit_conductor_route"),
        moved_route,
    )
    rerouted = replay_commands(connected, collect(route_edit.commands))
    @test project_physics_hash(rerouted) == project_physics_hash(connected)

    @testset "connection bend grips preserve terminals and exact history" begin
        owner = moved_route.identity.id
        for (operation, index, destination) in (
            (:move, 2, drawing.coordinate("52.125", "38.0625")),
            (:insert, 1, drawing.coordinate("55", "30")),
            (:remove, 2, drawing.coordinate("0", "0")),
        )
            plan = plan_conductor_route_grip(rerouted, ProjectId("action.route.$operation"),
                moved_route.view, owner, operation, index, destination)
            edited = replay_commands(rerouted, collect(plan.commands))
            record = drawing_record(edited.drawings, owner)
            @test record.identity == moved_route.identity
            @test record.semantic_connection == moved_route.semantic_connection
            @test first(record.points) == first(moved_route.points)
            @test last(record.points) == last(moved_route.points)
            @test project_physics_hash(edited) == project_physics_hash(rerouted)
            @test edited.graphs == rerouted.graphs
            expected = collect(moved_route.points)
            if operation == :move
                expected[index] = destination
            elseif operation == :insert
                insert!(expected, index + 1, destination)
            else
                deleteat!(expected, index)
            end
            @test collect(record.points) == expected
            undo = plan_drafting_command_replay(edited, ProjectId("action.route.undo.$operation"),
                inverse_commands(rerouted, collect(plan.commands)))
            restored = replay_commands(edited, collect(undo.commands))
            @test restored.drawings == rerouted.drawings
            redo = plan_drafting_command_replay(restored, ProjectId("action.route.redo.$operation"),
                collect(plan.commands))
            @test replay_commands(restored, collect(redo.commands)).drawings == edited.drawings
        end
        for index in (0, 1, length(moved_route.points), length(moved_route.points) + 1)
            @test_throws SemanticValidationError plan_conductor_route_grip(rerouted,
                ProjectId("action.route.endpoint"), moved_route.view, owner, :move, index,
                drawing.coordinate("52", "38"))
        end
        @test_throws SemanticValidationError plan_conductor_route_grip(rerouted,
            ProjectId("action.route.collapsed"), moved_route.view, owner, :move, 2,
            first(moved_route.points))
        @test_throws SemanticValidationError plan_conductor_route_grip(rerouted,
            ProjectId("action.route.cross_view"), ProjectId("drawing.view.other"), owner,
            :insert, 1, drawing.coordinate("55", "30"))
    end

    label = DrawingLabel(
        ObjectIdentity(ProjectId("drawing.label.bus_MV.reference")),
        drawing.model_view.identity.id,
        drawing.layer.identity.id,
        drawing.coordinate("62", "32"),
        "MV BUS",
        drawing.provenance;
        bound_owner = placed_asset.identity.id,
        bound_field = "name",
    )
    label_plan = plan_cross_reference_label(
        rerouted,
        ProjectId("action.bind_cross_reference"),
        label,
    )
    labelled = replay_commands(rerouted, collect(label_plan.commands))
    @test drawing_record(labelled.drawings, label.identity.id) == label
    typography_plan = plan_drafting_appearance(
        labelled,
        ProjectId("action.style_cross_reference"),
        drawing.model_view.identity.id,
        [label.identity.id];
        font_bold = true,
    )
    styled_labelled = replay_commands(labelled, collect(typography_plan.commands))
    styled_label = drawing_record(styled_labelled.drawings, label.identity.id)
    @test styled_label.bound_owner == label.bound_owner
    @test styled_label.bound_field == label.bound_field
    @test only(property.value for property in drawing_record(styled_labelled.drawings,
        styled_label.style).properties if property.name == ProjectId("property.font_bold")) === true
    @test project_physics_hash(styled_labelled) == project_physics_hash(labelled)
    @test replay_commands(styled_labelled, inverse_commands(labelled,
        collect(typography_plan.commands))).drawings == labelled.drawings
    detachment = plan_cross_reference_detachment(
        labelled,
        ProjectId("action.detach_cross_reference"),
        label.identity.id,
    )
    detached = replay_commands(labelled, collect(detachment.commands))
    detached_label = drawing_record(detached.drawings, label.identity.id)
    @test detached_label isa DrawingLabel
    @test isnothing(detached_label.bound_owner)
    @test isnothing(detached_label.bound_field)
    @test detached_label.text == label.text
    @test detached_label.anchor == label.anchor
    @test project_physics_hash(detached) == project_physics_hash(labelled)
    restored = replay_commands(detached, inverse_commands(labelled, collect(detachment.commands)))
    @test drawing_record(restored.drawings, label.identity.id) == label

    deletion = plan_physical_asset_deletion(
        labelled,
        ProjectId("action.delete_physical_asset"),
        placed_asset.identity.id,
    )
    @test deletion.physical_topology_changed
    @test placed_asset.identity.id in deletion.changed_owners
    deleted = replay_commands(labelled, collect(deletion.commands))
    @test all(asset -> asset.identity.id != placed_asset.identity.id, deleted.asset_library.assets)
    @test all(port -> port.owner != placed_asset.identity.id, deleted.graphs.ports)
    @test all(
        projection -> projection.semantic_owner != placed_asset.identity.id,
        deleted.graphs.view_projections,
    )

    wrong_route = DrawingRoute(
        routes[1].identity,
        routes[1].view,
        routes[1].layer,
        collect(routes[1].points),
        drawing.provenance;
        semantic_connection = drawing.connection.identity.id,
    )
    @test semantic_error_code(() -> plan_typed_conductor(
        multi_view,
        ProjectId("action.reject_geometry_inference"),
        junction,
        connections,
        [wrong_route, routes[2]],
    )) == :conductor_route_mismatch
end

record_project_conformance!(:semantic_sld_editing)

@testset "Automatic terminal elbows retract without deleting authored bends" begin
    fixture = drawing_project_fixture()
    route = fixture.route
    point(x, y) = fixture.coordinate(string(x), string(y))
    move = AIMORAProject._route_with_moved_terminal
    original = first(route.points)
    moved = move(route, point(15, 5))
    @test collect(moved.points) == [point(15, 5), point(40, 5), point(40, 25)]
    @test moved.automatic_elbow
    @test move(moved, original) == route
    @test move(move(moved, point(20, 45)), original) == route

    # An authored right angle is visually indistinguishable from an automatic one.
    manual = DrawingRoute(route.identity, route.view, route.layer, collect(moved.points),
        route.provenance; semantic_connection = route.semantic_connection, style = route.style)
    for (first_point, bend, endpoint, away, approach) in (
        (point(350,115), point(350,130), point(370,130), point(400,115), point(350,115)),
        (point(115,350), point(130,350), point(130,370), point(115,400), point(115,350)),
    )
        detour = DrawingRoute(route.identity, route.view, route.layer,
            [first_point, bend, endpoint], route.provenance;
            semantic_connection = route.semantic_connection)
        shifted = move(detour, away)
        @test collect(shifted.points) == [away, approach, bend, endpoint]
        @test move(shifted, first_point) == detour
    end
    path = [point(350,115), point(350,130), point(370,130), point(370,145),
        point(350,145), point(350,155)]
    loop = DrawingRoute(route.identity, route.view, route.layer, path, route.provenance;
        semantic_connection = route.semantic_connection)
    for y in (130, 140, 145)
        @test semantic_error_code(() -> move(loop, point(400, y))) == :conductor_route_self_contact
        @test collect(loop.points) == path
    end
    @test collect(move(loop, point(400, 115)).points) == [point(400,115); path]
    @test manual != moved
    @test move(move(manual, point(10, 15)), first(manual.points)) == manual
    @test_throws SemanticValidationError DrawingRoute(route.identity, route.view, route.layer,
        collect(route.points), route.provenance;
        semantic_connection = route.semantic_connection, automatic_elbow = true)
    @test_throws SemanticValidationError move(moved, last(route.points))

    updated = replay_commands(fixture.project, [ProjectCommand(ProjectId("route.adjust"),
        ReplaceDrawingRecordPatch(moved))])
    authored_shape = replay_commands(fixture.project, [ProjectCommand(ProjectId("route.manual"),
        ReplaceDrawingRecordPatch(manual))])
    @test project_view_hash(updated) != project_view_hash(authored_shape)
    @test project_physics_hash(updated) == project_physics_hash(authored_shape)
    stored = serialize_drawing_workspace(ProjectId("project.route"), updated.drawings)
    parsed = parse_drawing_workspace(collect(stored.value.bytes); source_name = "route.json")
    fresh = unverified_with_drawings(updated, parsed.value.workspace)
    restored = drawing_record(fresh.drawings, route.identity.id)
    @test restored == moved
    @test move(restored, original) == route
    plan = AIMORAProject.plan_conductor_route_grip(fresh, ProjectId("route.grip"), route.view,
        route.identity.id, :move, 2, point(42, 5))
    edited = replay_commands(fresh, collect(plan.commands))
    authored = drawing_record(edited.drawings, route.identity.id)
    @test !authored.automatic_elbow
    @test move(move(authored, point(15, 18)), first(authored.points)) == authored
    @test project_physics_hash(edited) == project_physics_hash(fixture.project)
end
