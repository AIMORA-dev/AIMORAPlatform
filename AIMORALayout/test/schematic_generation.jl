@testset "model-first inventory requires no manually constructed projections" begin
    project, provenance, view, layer, owners = layout_fixture()
    commands = ProjectCommand[]
    for record in Iterators.flatten((project.drawings.locks, project.drawings.projections))
        push!(commands, ProjectCommand(ProjectId("action.remove." * record.identity.id.value),
            RemoveDrawingRecordPatch(record.identity.id)))
    end
    for projection in project.graphs.view_projections
        push!(commands, ProjectCommand(ProjectId("action.remove." * projection.identity.id.value),
            RemoveGraphElementPatch(GraphViewProjectionElement, projection.identity.id)))
    end
    model = replay_commands(project, commands)
    @test isempty(model.graphs.view_projections)
    @test isempty(model.drawings.projections)
    @test schematic_component_inventory(model) == sort(owners; by = owner -> owner.value)
    @test project_physics_hash(model) == project_physics_hash(project)
    semantic_view = only(model.drawings.views).semantic_view
    view_edit = replay_commands(model, [ProjectCommand(ProjectId("action.edit.view.metadata"),
        SetRecordFieldPatch(semantic_view, CanonicalField("role", "alternate-view")))])
    @test project_physics_hash(view_edit) == project_physics_hash(model)
    @test project_view_hash(view_edit) != project_view_hash(model)
    physical_edit = replay_commands(model, [ProjectCommand(ProjectId("action.edit.source.metadata"),
        SetRecordFieldPatch(ProjectId("source"), CanonicalField("role", "modified-source")))])
    @test project_physics_hash(physical_edit) != project_physics_hash(model)
    @test project_view_hash(physical_edit) == project_view_hash(model)
    request = LayoutRequest(view, layer, provenance)
    generated = generate_schematic(model, request)
    @test Set(placement.semantic_owner for placement in generated.plan.placements) == Set(owners)
    @test length(generated.plan.routes) == length(model.graphs.physical_connections)
    @test generated.project.graphs.nodes == model.graphs.nodes
    @test generated.project.graphs.ports == model.graphs.ports
    @test generated.project.graphs.physical_connections == model.graphs.physical_connections
    @test project_physics_hash(generated.project) == project_physics_hash(model)
    @test project_view_hash(generate_schematic(model, request).project) ==
        project_view_hash(generated.project)
    @test length(generated.project.graphs.view_projections) == length(owners)
    mktempdir() do root
        directory = joinpath(root, "GeneratedModel")
        saved = save_project_directory(directory, generated.project)
        @test !isnothing(saved.value)
        reopened = open_project(joinpath(directory, "project.aimora.yaml"))
        @test !isnothing(reopened.value)
        @test reopened.value.project.graphs == generated.project.graphs
        @test project_view_hash(reopened.value.project) == project_view_hash(generated.project)
        input_directory = joinpath(root, "CanonicalInput")
        @test !isnothing(save_project_directory(input_directory, model).value)
        trusted_model = joinpath(root, "canonical_model.jl")
        write(trusted_model, """
        using AIMORAProject, AIMORALayout
        function studio_model()
            opened = open_project($(repr(joinpath(input_directory, "project.aimora.yaml"))))
            isnothing(opened.value) && error("Canonical input failed to open")
            project = opened.value.project
            isempty(project.graphs.view_projections) || error("Input must not contain projections")
            isempty(project.drawings.projections) || error("Input must not contain placed geometry")
            view = only(project.drawings.views)
            layer = only(project.drawings.layers)
            return (project = project,
                request = LayoutRequest(view.identity.id, layer.identity.id, view.provenance))
        end
        """)
        launcher = normpath(joinpath(@__DIR__, "..", "..", "..", "bin", "aimora.jl"))
        cli_directory = joinpath(root, "CliGenerated")
        output = IOBuffer()
        run(pipeline(`$(Base.julia_cmd()) --startup-file=no $launcher schematic $trusted_model $cli_directory`;
            stdout = output, stderr = output))
        terminal = String(take!(output))
        @test occursin("Saved editable schematic:", terminal)
        @test occursin("placements: 3; routes: 2", terminal)
        @test !occursin("world age", lowercase(terminal))
        verifier = joinpath(root, "verify_generated.jl")
        write(verifier, """
        using AIMORAProject, Test
        opened = open_project(ARGS[1])
        isnothing(opened.value) && error("Generated project failed to reopen")
        project = opened.value.project
        @test project_physics_hash(project).sha256 == $(repr(project_physics_hash(model).sha256))
        @test project_view_hash(project).sha256 == $(repr(project_view_hash(generated.project).sha256))
        @test sort([node.identity.id.value for node in project.graphs.nodes]) == ["bus", "feeder"]
        @test sort([port.identity.id.value for port in project.graphs.ports]) ==
            ["source.feeder.port", "source.port"]
        @test sort([(connection.identity.id.value, connection.port.value, connection.node.value)
            for connection in project.graphs.physical_connections]) ==
            [("connection.bus-feeder", "source.feeder.port", "feeder"),
             ("connection.source-bus", "source.port", "bus")]
        @test sort([projection.semantic_owner.value for projection in project.graphs.view_projections]) ==
            ["bus", "feeder", "source"]
        @test length(project.drawings.projections) == 3
        @test length(project.drawings.routes) == 2
        println("PROJECTION_FREE_FRESH_PROCESS_VERIFIED")
        """)
        relocated = joinpath(root, "RelocatedProject")
        cp(cli_directory, relocated)
        layout_environment = normpath(joinpath(@__DIR__, ".."))
        for directory in (cli_directory, relocated)
            verified = IOBuffer()
            run(pipeline(`$(Base.julia_cmd()) --startup-file=no --project=$layout_environment $verifier
                $(joinpath(directory, "project.aimora.yaml"))`; stdout = verified, stderr = verified))
            @test occursin("PROJECTION_FREE_FRESH_PROCESS_VERIFIED", String(take!(verified)))
        end
    end
    partial = generate_schematic(project, request)
    pinned = only(filter(projection -> projection.identity.id == ProjectId("drawing.projection.source"),
        collect(partial.project.drawings.projections)))
    @test pinned.position == coordinate(-100, 0)
end

@testset "validated schematic generation and headless launcher persistence" begin
    project, provenance, view, layer, owners = layout_fixture()
    request = LayoutRequest(view, layer, provenance)
    generated = generate_schematic(project, request)
    @test generated.physics_hash_before == generated.physics_hash_after
    @test generated.project.graphs == project.graphs
    @test Set(placement.semantic_owner for placement in generated.plan.placements) == Set(owners)
    repeated = generate_schematic(project, request)
    @test project_view_hash(repeated.project) == project_view_hash(generated.project)
    mktempdir() do root
        input = joinpath(root, "source.aimora.yaml")
        output = joinpath(root, "generated.aimora.yaml")
        @test !isnothing(save_project(input, project).value)
        model = joinpath(root, "network.jl")
        write(model, """
        using AIMORAProject, AIMORALayout
        function studio_model()
            project = open_project($(repr(input))).value.project
            view = only(project.drawings.views)
            layer = only(project.drawings.layers)
            request = LayoutRequest(view.identity.id, layer.identity.id, view.provenance)
            return (project = project, request = request)
        end
        """)
        launcher = normpath(joinpath(@__DIR__, "..", "..", "..", "bin", "aimora.jl"))
        run(`$(Base.julia_cmd()) --startup-file=no $launcher schematic $model $output`)
        reopened = open_project(output)
        @test !isnothing(reopened.value)
        @test project_physics_hash(reopened.value.project) == project_physics_hash(project)
        @test project_view_hash(reopened.value.project) == project_view_hash(generated.project)
        @test reopened.value.project.graphs == project.graphs
        directory = joinpath(root, "ProjectFolder")
        run(`$(Base.julia_cmd()) --startup-file=no $launcher schematic $model $directory`)
        directory_project = open_project(joinpath(directory, "project.aimora.yaml"))
        @test !isnothing(directory_project.value)
        @test project_physics_hash(directory_project.value.project) == project_physics_hash(project)
        refusal = IOBuffer()
        @test_throws ProcessFailedException run(pipeline(
            `$(Base.julia_cmd()) --startup-file=no $launcher schematic $model $output`;
            stdout = refusal, stderr = refusal))
        @test occursin("Refusing to overwrite an existing project", String(take!(refusal)))
    end
end
