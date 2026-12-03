# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingCurveEditingServiceTests
using AIMORAService
using AIMORAProject
using Test

@testset "curve move and erase preserve identity history persistence and physics" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "curve-editing.sock"),
            session_token = repeat("c", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "curve-editing.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Curve Editing")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        initial_physics = project_physics_hash(open_project(path).value.project)
        function edit(operation, ids, points; attributes = Dict{String,Any}())
            serial[] += 1
            started_at = time_ns()
            response = AIMORAService.dispatch_request!(state, "curve-edit-$(serial[])",
                "semantic.commit", Dict{String,Any}("project_id" => project_id,
                    "base_revision" => revision[], "transaction_id" => "curve-edit-$(serial[])",
                    "operation" => operation, "semantic_ids" => ids, "points" => points,
                    "attributes" => attributes)).result
            @info "Curve transaction timing" operation seconds = (time_ns() - started_at) / 1.0e9
            @test response["status"] == "accepted"
            @test response["revision"] != revision[]
            revision[] = response["revision"]
            response
        end
        function save_and_reopen(scene)
            saved = AIMORAService.dispatch_request!(state, "save-$(serial[])", "project.save",
                Dict("project_id" => project_id, "base_revision" => revision[])).result
            @test saved["saved"]
            canonical = open_project(path).value.project
            @test project_physics_hash(canonical) == initial_physics
            fresh = AIMORAService.ServiceState(configuration)
            reopened = AIMORAService.dispatch_request!(fresh, "reopen", "project.open",
                Dict("path" => path, "mode" => "drafting")).result
            @test reopened["drawing_scene"] == scene
            canonical
        end
        circle = edit("draw.circle", String[], [[10.0, 20.0], [15.0, 20.0]])
        circle_id = only(circle["changed_owner_ids"])
        ellipse = edit("draw.ellipse", String[], [[30.0, 40.0], [50.0, 50.0]])
        ellipse_id = only(ellipse["changed_owner_ids"])
        original_scene = ellipse["drawing_scene"]
        original = save_and_reopen(original_scene)
        for (selected_id, untouched_id) in ((circle_id, ellipse_id), (ellipse_id, circle_id))
            moved = edit("modify.move", [selected_id], [[0.0, 0.0], [1.0, 0.0]])
            moved_project = save_and_reopen(moved["drawing_scene"])
            original_curve = drawing_record(original.drawings, ProjectId(selected_id))
            moved_curve = drawing_record(moved_project.drawings, ProjectId(selected_id))
            @test moved_curve.identity == original_curve.identity
            @test moved_curve.points != original_curve.points
            @test moved_curve.layer == original_curve.layer
            @test moved_curve.container == original_curve.container
            @test drawing_record(moved_project.drawings, ProjectId(untouched_id)) ==
                drawing_record(original.drawings, ProjectId(untouched_id))
            undone = edit("edit.undo", String[], Vector{Float64}[])
            @test undone["drawing_scene"] == original_scene
            @test save_and_reopen(undone["drawing_scene"]).drawings == original.drawings
            redone = edit("edit.redo", String[], Vector{Float64}[])
            @test redone["drawing_scene"] == moved["drawing_scene"]
            @test save_and_reopen(redone["drawing_scene"]).drawings == moved_project.drawings
            restored = edit("edit.undo", String[], Vector{Float64}[])
            @test restored["drawing_scene"] == original_scene
            erased = edit("modify.erase", [selected_id], Vector{Float64}[])
            erased_project = save_and_reopen(erased["drawing_scene"])
            @test all(entity -> entity.identity.id != ProjectId(selected_id), erased_project.drawings.entities)
            @test drawing_record(erased_project.drawings, ProjectId(untouched_id)) ==
                drawing_record(original.drawings, ProjectId(untouched_id))
            undone_erase = edit("edit.undo", String[], Vector{Float64}[])
            @test undone_erase["drawing_scene"] == original_scene
            @test save_and_reopen(undone_erase["drawing_scene"]).drawings == original.drawings
            redone_erase = edit("edit.redo", String[], Vector{Float64}[])
            @test redone_erase["drawing_scene"] == erased["drawing_scene"]
            @test save_and_reopen(redone_erase["drawing_scene"]).drawings == erased_project.drawings
            final_restore = edit("edit.undo", String[], Vector{Float64}[])
            @test final_restore["drawing_scene"] == original_scene
            @test save_and_reopen(final_restore["drawing_scene"]).drawings == original.drawings
        end
        resized = edit("modify.scale", [ellipse_id], [[40.0, 45.0]];
            attributes = Dict("factor_x" => "1.5", "factor_y" => "2.5"))
        resized_project = save_and_reopen(resized["drawing_scene"])
        resized_ellipse = drawing_record(resized_project.drawings, ProjectId(ellipse_id))
        point(x, y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
        @test collect(resized_ellipse.points) == [point("25", "32.5"), point("55", "57.5")]
        @test drawing_record(resized_project.drawings, ProjectId(circle_id)) ==
            drawing_record(original.drawings, ProjectId(circle_id))
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == resized["drawing_scene"]
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene

        arc = edit("draw.arc", String[], [[-10.0, 0.0], [-9.0, 1.0], [-8.0, 0.0]])
        arc_id = only(arc["changed_owner_ids"])
        before_rejection = revision[]
        serial[] += 1
        rejection = try
            AIMORAService.dispatch_request!(state, "curve-edit-$(serial[])",
            "semantic.commit", Dict{String,Any}("project_id" => project_id,
                "base_revision" => revision[], "transaction_id" => "curve-edit-$(serial[])",
                "operation" => "modify.scale", "semantic_ids" => [ellipse_id, arc_id],
                "points" => [[0.0, 0.0]],
                "attributes" => Dict("factor_x" => "2", "factor_y" => "1")))
            nothing
        catch error
            error isa ServiceError || rethrow()
            error
        end
        @test rejection isa ServiceError
        @test rejection.code == "SEMANTIC_EDIT_REJECTED"
        rejected = rejection.details
        @test rejected["status"] == "rejected"
        @test rejected["revision"] == before_rejection
        @test only(rejected["issues"])["code"] == "nonuniform_drafting_arc_scale"
        unchanged_project = save_and_reopen(arc["drawing_scene"])
        @test drawing_record(unchanged_project.drawings, ProjectId(ellipse_id)) ==
            drawing_record(original.drawings, ProjectId(ellipse_id))
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == original_scene
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == arc["drawing_scene"]
        scaled_arc = edit("modify.scale", [arc_id], [[0.0, 0.0]];
            attributes = Dict("factor" => "2"))
        scaled_project = save_and_reopen(scaled_arc["drawing_scene"])
        @test collect(drawing_record(scaled_project.drawings, ProjectId(arc_id)).points) ==
            [point("-20", "0"), point("-18", "2"), point("-16", "0")]
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == arc["drawing_scene"]
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == scaled_arc["drawing_scene"]
        line = edit("draw.line", String[], [[0.0, 0.0], [10.0, 0.0]])
        line_id = only(line["changed_owner_ids"])
        before_endpoint = save_and_reopen(line["drawing_scene"])
        reshaped = edit("modify.move", [line_id], [[10.0, 0.0], [15.0, 5.0]];
            attributes = Dict("endpoint_index" => "2"))
        reshaped_project = save_and_reopen(reshaped["drawing_scene"])
        reshaped_line = drawing_record(reshaped_project.drawings, ProjectId(line_id))
        original_line = drawing_record(before_endpoint.drawings, ProjectId(line_id))
        @test collect(reshaped_line.points) == [point("0", "0"), point("15", "5")]
        @test reshaped_line.identity == original_line.identity
        @test reshaped_line.layer == original_line.layer
        @test reshaped_line.style == original_line.style
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == line["drawing_scene"]
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == reshaped["drawing_scene"]
        endpoint_revision = revision[]
        for (ids, index, destination, issue) in (
            ([line_id], "0", [20.0, 10.0], "invalid_line_endpoint_index"),
            ([line_id], "3", [20.0, 10.0], "invalid_line_endpoint_index"),
            ([line_id], "2", [15.0, 5.0], "no_effect_command"),
            ([line_id], "2", [0.0, 0.0], "degenerate_drafting_line"),
            ([arc_id], "1", [20.0, 10.0], "unsupported_line_endpoint_edit"),
            ([line_id, ellipse_id], "1", [20.0, 10.0], "invalid_drafting_selection"))
            serial[] += 1
            failure = try
                AIMORAService.dispatch_request!(state, "curve-edit-$(serial[])",
                    "semantic.commit", Dict{String,Any}("project_id" => project_id,
                        "base_revision" => revision[], "transaction_id" => "curve-edit-$(serial[])",
                        "operation" => "modify.move", "semantic_ids" => ids,
                        "points" => [[15.0, 5.0], destination],
                        "attributes" => Dict("endpoint_index" => index)))
                nothing
            catch error
                error isa ServiceError || rethrow()
                error
            end
            @test failure isa ServiceError
            @test failure.code == "SEMANTIC_EDIT_REJECTED"
            @test failure.details["revision"] == endpoint_revision
            @test only(failure.details["issues"])["code"] == issue
            @test save_and_reopen(reshaped["drawing_scene"]).drawings == reshaped_project.drawings
        end
        @test edit("edit.undo", String[], Vector{Float64}[])["drawing_scene"] == line["drawing_scene"]
        @test edit("edit.redo", String[], Vector{Float64}[])["drawing_scene"] == reshaped["drawing_scene"]
    end
end
end
