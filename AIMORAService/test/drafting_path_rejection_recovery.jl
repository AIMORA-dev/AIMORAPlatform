# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingPathRejectionRecoveryTests

using AIMORAService: ServiceState, ServiceConfiguration, dispatch_request!, ServiceError
using JSON3
using AIMORAProject
using Test

@testset "Service path operation and owner profiles preserve exact recovery" begin
    mktempdir() do root
        fixture = include(joinpath(pkgdir(AIMORAProject), "examples", "semantic_graphs.jl")).project
        base = new_drawing_project(fixture.metadata, fixture.registry)
        view = only(base.drawings.views).identity.id
        layer = only(base.drawings.layers).identity.id
        source = fixture.metadata.provenance
        coordinate(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
        start, middle, finish = coordinate("0", "0"), coordinate("5", "5"), coordinate("10", "10")
        line(id, points) = DrawingEntity(ObjectIdentity(ProjectId(id)), view, layer,
            ProjectId("entity.line"), points, source)
        line_record = line("drawing.profile.line", [start, finish])
        polyline = DrawingEntity(ObjectIdentity(ProjectId("drawing.profile.polyline")), view, layer,
            ProjectId("entity.polyline"), [start, middle, finish], source)
        route = DrawingRoute(ObjectIdentity(ProjectId("drawing.profile.route")), view, layer,
            [start, middle, finish], source)
        electrical = DrawingRoute(ObjectIdentity(ProjectId("drawing.profile.electrical")), view, layer,
            [start, middle, finish], source; semantic_connection = ProjectId("connection.demo"))
        label = DrawingLabel(ObjectIdentity(ProjectId("drawing.profile.label")), view, layer,
            start, "Not a path", source)
        boundary = line("drawing.profile.boundary", [coordinate("5", "0"), coordinate("5", "10")])
        far_boundary = line("drawing.profile.far_boundary", [coordinate("15", "0"), coordinate("15", "20")])
        tail = line("drawing.profile.tail", [finish, coordinate("20", "10")])
        gap = line("drawing.profile.gap", [coordinate("10.0000000000000000000000000000000001", "10"), coordinate("20", "10")])
        branch = line("drawing.profile.branch", [finish, coordinate("10", "20")])
        duplicate = line("drawing.profile.duplicate", [finish, start])
        drawings = DrawingWorkspace(documents = collect(base.drawings.documents),
            views = collect(base.drawings.views), layers = collect(base.drawings.layers),
            entities = [line_record, polyline, boundary, far_boundary, tail, gap, branch, duplicate],
            routes = [route, electrical], labels = [label])
        project = CanonicalProject(fixture.metadata, fixture.registry, fixture.units,
            collect(fixture.records), fixture.graphs, fixture.asset_library, fixture.hierarchy,
            fixture.control_system, fixture.event_scenarios, fixture.orchestration, drawings)
        validate_project(project)
        path = joinpath(root, "network", "project.aimora.yaml")
        mkpath(dirname(path))
        save_project(path, project)
        state = ServiceState(ServiceConfiguration(endpoint = joinpath(root, "profiles.sock"),
            session_token = repeat("c", 64), allowed_roots = [root]))
        opened = dispatch_request!(state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        baseline = opened["drawing_scene"]
        baseline_owners = Set(item["owner_id"] for item in baseline["items"])
        function edit_profile(operation, owners = String[], points = Vector{Float64}[])
            serial[] += 1
            result = dispatch_request!(state, "profile-$(serial[])", "semantic.commit", Dict(
                "project_id" => project_id, "base_revision" => revision[],
                "transaction_id" => "profile-$(serial[])", "operation" => operation,
                "semantic_ids" => owners, "points" => points, "attributes" => Dict{String,Any}())).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        profiles = [(role = "line", record = line_record), (role = "polyline", record = polyline),
            (role = "route", record = route), (role = "label", record = label),
            (role = "electrical", record = electrical)]
        operations = [
            (name = "offset", method = "modify.offset_through", code = "unsupported_line_offset",
                boundary = nothing, points = [[4.0, 0.0]]),
            (name = "split", method = "modify.break_at_point", code = "unsupported_line_split",
                boundary = nothing, points = [[5.0, 5.0]]),
            (name = "reverse", method = "modify.reverse_path", code = "unsupported_path_reversal",
                boundary = nothing, points = Vector{Float64}[]),
            (name = "trim", method = "modify.trim", code = "unsupported_line_trim",
                boundary = boundary, points = [[5.0, 5.0], [1.0, 1.0]]),
            (name = "extend", method = "modify.extend", code = "unsupported_line_extend",
                boundary = far_boundary, points = [[15.0, 15.0], [1.0, 1.0]]),
            (name = "join", method = "modify.join_lines", code = "unsupported_drafting_join",
                boundary = tail, points = Vector{Float64}[])]
        executed = Set{String}()
        for operation in operations, profile in profiles
            case = operation.name * "." * profile.role
            push!(executed, case)
            @testset "$case" begin
                owners = [profile.record.identity.id.value]
                isnothing(operation.boundary) || push!(owners, operation.boundary.identity.id.value)
                supported = profile.role == "line" ||
                    (operation.name == "reverse" && profile.role in ("polyline", "route"))
                if supported
                    changed = edit_profile(operation.method, owners, operation.points)
                    @test changed["drawing_scene"] != baseline
                    if operation.name in ("reverse", "trim", "extend")
                        item = only(filter(item -> item["owner_id"] == first(owners),
                            changed["drawing_scene"]["items"]))
                        expected = operation.name == "trim" ? [[0.0, 0.0], [5.0, 5.0]] :
                            operation.name == "extend" ? [[0.0, 0.0], [15.0, 15.0]] :
                            profile.role == "line" ? [[10.0, 10.0], [0.0, 0.0]] :
                            [[10.0, 10.0], [5.0, 5.0], [0.0, 0.0]]
                        @test item["points"] == expected
                    else
                        additions = filter(item -> item["owner_id"] ∉ baseline_owners,
                            changed["drawing_scene"]["items"])
                        if operation.name == "offset"
                            @test length(additions) == 1
                            @test only(additions)["points"] == [[4.0, 0.0], [14.0, 10.0]]
                        elseif operation.name == "split"
                            @test length(additions) == 2
                            pieces = sort([item["points"] for item in additions]; by = points -> first(first(points)))
                            @test pieces == [[[0.0, 0.0], [5.0, 5.0]], [[5.0, 5.0], [10.0, 10.0]]]
                        else
                            @test length(additions) == 1
                            @test only(additions)["points"] == [[0.0, 0.0], [10.0, 10.0], [20.0, 10.0]]
                        end
                    end
                    @test edit_profile("edit.undo")["drawing_scene"] == baseline
                    @test edit_profile("edit.redo")["drawing_scene"] == changed["drawing_scene"]
                    @test edit_profile("edit.undo")["drawing_scene"] == baseline
                else
                    before_revision = revision[]
                    published_bytes = read(path)
                    before_description = dispatch_request!(state, "before-$case", "project.describe",
                        Dict("project_id" => project_id)).result
                    failure = try
                        edit_profile(operation.method, owners, operation.points)
                        nothing
                    catch error
                        error
                    end
                    @test failure isa ServiceError
                    if failure isa ServiceError
                        request_boundary = operation.name == "join" &&
                            profile.role in ("route", "label", "electrical")
                        if request_boundary
                            @test failure.code == "INVALID_REQUEST"
                            @test occursin("Select drafting paths in the active view only.", sprint(showerror, failure))
                        else
                            @test failure.code == "SEMANTIC_EDIT_REJECTED"
                            @test only(failure.details["issues"])["code"] ==
                                (profile.role == "electrical" ? "non_drafting_selection" : operation.code)
                            @test failure.details["revision"] == before_revision
                        end
                    end
                    described = dispatch_request!(state, "describe-$case", "project.describe",
                        Dict("project_id" => project_id)).result
                    @test described["revision"] == before_revision
                    @test described["drawing_scene"] == baseline
                    for field in ("modified", "can_undo", "can_redo")
                        @test described[field] == before_description[field]
                    end
                    @test read(path) == published_bytes
                    recovered = edit_profile("modify.reverse_path", [line_record.identity.id.value])
                    @test recovered["drawing_scene"] != baseline
                    @test edit_profile("edit.undo")["drawing_scene"] == baseline
                    @test edit_profile("edit.redo")["drawing_scene"] == recovered["drawing_scene"]
                    @test edit_profile("edit.undo")["drawing_scene"] == baseline
                end
            end
        end
        @test executed == Set(operation.name * "." * profile.role for operation in operations for profile in profiles)
        @test length(executed) == 30
        boundary_cases = [
            (name = "join.gap", operation = "modify.join_lines", owners = [line_record, gap],
                points = Vector{Float64}[], code = "disconnected_drafting_join"),
            (name = "join.branch", operation = "modify.join_lines", owners = [line_record, tail, branch],
                points = Vector{Float64}[], code = "branching_drafting_join"),
            (name = "join.duplicate_segment", operation = "modify.join_lines", owners = [line_record, duplicate],
                points = Vector{Float64}[], code = "duplicate_drafting_segment"),
            (name = "join.duplicate_owner", operation = "modify.join_lines", owners = [line_record, line_record],
                points = Vector{Float64}[], code = "duplicate_drafting_owner"),
            (name = "trim.invalid_cut", operation = "modify.trim", owners = [line_record, boundary],
                points = [[6.0, 6.0], [1.0, 1.0]], code = "invalid_line_trim_cut"),
            (name = "trim.ambiguous_side", operation = "modify.trim", owners = [line_record, boundary],
                points = [[5.0, 5.0], [5.0, 5.0]], code = "ambiguous_line_trim"),
            (name = "extend.noncollinear", operation = "modify.extend", owners = [line_record, far_boundary],
                points = [[15.0, 14.0], [1.0, 1.0]], code = "noncollinear_line_extend"),
            (name = "extend.not_beyond", operation = "modify.extend", owners = [line_record, boundary],
                points = [[5.0, 5.0], [1.0, 1.0]], code = "nonextending_line_endpoint"),
            (name = "extend.off_boundary", operation = "modify.extend", owners = [line_record, far_boundary],
                points = [[16.0, 16.0], [1.0, 1.0]], code = "invalid_line_extend_boundary")]
        @test length(boundary_cases) == 9
        for case in boundary_cases
            @testset "$(case.name)" begin
                before = dispatch_request!(state, "before-$(case.name)", "project.describe",
                    Dict("project_id" => project_id)).result
                bytes = read(path)
                failure = try
                    edit_profile(case.operation, [record.identity.id.value for record in case.owners], case.points)
                    nothing
                catch error
                    error
                end
                @test failure isa ServiceError
                if failure isa ServiceError
                    if case.name == "join.duplicate_owner"
                        @test failure.code == "INVALID_REQUEST"
                        @test !isempty(sprint(showerror, failure))
                    else
                        @test failure.code == "SEMANTIC_EDIT_REJECTED"
                        @test only(failure.details["issues"])["code"] == case.code
                        @test failure.message == only(failure.details["issues"])["message"]
                        @test failure.details["revision"] == revision[]
                    end
                end
                after = dispatch_request!(state, "after-$(case.name)", "project.describe",
                    Dict("project_id" => project_id)).result
                for field in ("revision", "drawing_scene", "modified", "can_undo", "can_redo")
                    @test after[field] == before[field]
                end
                @test read(path) == bytes
                recovered = edit_profile("modify.reverse_path", [line_record.identity.id.value])
                @test recovered["drawing_scene"] != baseline
                @test edit_profile("edit.undo")["drawing_scene"] == baseline
                @test edit_profile("edit.redo")["drawing_scene"] == recovered["drawing_scene"]
                @test edit_profile("edit.undo")["drawing_scene"] == baseline
            end
        end
        dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        persisted = open_project(path).value.project
        @test persisted.drawings == project.drawings
        @test persisted.graphs == project.graphs
        @test project_physics_hash(persisted) == project_physics_hash(project)
        fresh = ServiceState(ServiceConfiguration(endpoint = joinpath(root, "profiles-fresh.sock"),
            session_token = repeat("d", 64), allowed_roots = [root]))
        reopened = dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == baseline
    end
end

@testset "Drafting path rejection preserves revision and recoverable history" begin
    mktempdir() do root
        state = ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "drafting.sock"),
            session_token = repeat("a", 64), allowed_roots = [root],
        ))
        created = dispatch_request!(state, "create", "project.create", Dict(
            "path" => joinpath(root, "paths.aimora.yaml"), "name" => "Path recovery",
        )).result
        project_id = created["project_id"]
        revision = Ref(created["revision"])
        serial = Ref(0)
        function edit(operation, owners = String[], points = Vector{Float64}[])
            serial[] += 1
            result = dispatch_request!(state, string(serial[]), "semantic.commit", Dict(
                "project_id" => project_id, "base_revision" => revision[],
                "transaction_id" => "path-recovery-$(serial[])",
                "operation" => operation, "semantic_ids" => owners,
                "points" => points, "attributes" => Dict{String,Any}(),
            )).result
            @test result["status"] == "accepted"
            revision[] = result["revision"]
            return result
        end
        drawn = edit("draw.polyline", String[], [[0.0, 0.0], [5.0, 5.0], [10.0, 10.0]])
        path_owner = only(drawn["drawing_scene"]["items"])["owner_id"]
        seeded = edit("draw.line", String[], [[15.0, 0.0], [15.0, 20.0]])
        line_owner = only(filter(item -> item["owner_id"] != path_owner,
                                 seeded["drawing_scene"]["items"]))["owner_id"]
        baseline = seeded["drawing_scene"]
        cases = (
            ("modify.trim", [path_owner, line_owner], [[5.0, 5.0], [1.0, 1.0]], "unsupported_line_trim"),
            ("modify.extend", [path_owner, line_owner], [[15.0, 15.0], [1.0, 1.0]], "unsupported_line_extend"),
            ("modify.offset_through", [path_owner], [[4.0, 0.0]], "unsupported_line_offset"),
            ("modify.break_at_point", [path_owner], [[5.0, 5.0]], "unsupported_line_split"),
            ("modify.join_lines", [path_owner, line_owner], Vector{Float64}[], "unsupported_drafting_join"),
        )
        @test length(cases) == 5
        for (operation, owners, points, expected_code) in cases
            @testset "$operation" begin
                before_revision = revision[]
                failure = try
                    edit(operation, owners, points)
                    nothing
                catch error
                    error
                end
                @test failure isa ServiceError
                if failure isa ServiceError
                    @test failure.code == "SEMANTIC_EDIT_REJECTED"
                    @test only(failure.details["issues"])["code"] == expected_code
                    @test failure.details["revision"] == before_revision
                end
                described = dispatch_request!(state, "describe-$(serial[])", "project.describe",
                                               Dict("project_id" => project_id)).result
                @test described["revision"] == before_revision
                @test described["drawing_scene"] == baseline
                reversed = edit("modify.reverse_path", [path_owner])
                @test reversed["drawing_scene"] != baseline
                restored = edit("edit.undo")
                @test restored["drawing_scene"] == baseline
            end
        end
        dispatch_request!(state, "save", "project.save", Dict(
            "project_id" => project_id, "base_revision" => revision[],
        ))
        expected_path = joinpath(root, "expected-scene.json")
        open(expected_path, "w") do io
            JSON3.write(io, baseline)
        end
        fresh_process = raw"""
            using AIMORAService: ServiceState, ServiceConfiguration, dispatch_request!
            using JSON3
            using Test
            root = ARGS[1]
            state = ServiceState(ServiceConfiguration(
                endpoint = joinpath(root, "reopened.sock"),
                session_token = repeat("b", 64), allowed_roots = [root],
            ))
            opened = dispatch_request!(state, "open", "project.open", Dict(
                "path" => joinpath(root, "paths.aimora.yaml"), "mode" => "drafting",
            )).result
            expected = JSON3.read(read(joinpath(root, "expected-scene.json"), String), Dict{String,Any})
            @test opened["drawing_scene"] == expected
            println("DRAFTING_RECOVERY_FRESH_REOPEN_VERIFIED")
            """
        command = `$(Base.julia_cmd()) --startup-file=no --threads=1 --project=$(dirname(@__DIR__)) -e $fresh_process $root`
        output = read(command, String)
        @test occursin("DRAFTING_RECOVERY_FRESH_REOPEN_VERIFIED", output)
    end
end

end
