# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingStaleOperationTests
using AIMORAService, AIMORAProject, Test

const operations = (
    "draw.line", "draw.polyline", "draw.rectangle", "draw.circle", "draw.ellipse", "draw.arc",
    "draw.text", "draw.dimension", "draw.radius_dimension", "draw.diameter_dimension",
    "draw.angle_dimension", "draw.hatch", "draw.leader", "draw.table",
    "modify.move", "modify.copy", "modify.erase", "modify.scale", "modify.rotate",
    "modify.rotate_quarter", "modify.mirror_horizontal", "modify.mirror_vertical",
    "modify.text", "modify.break_at_point", "modify.trim", "modify.extend",
    "modify.offset_through", "modify.reverse_path", "modify.explode_paths", "modify.join_lines",
    "modify.align_anchor_x", "modify.align_anchor_y", "modify.distribute_anchor_x",
    "modify.distribute_anchor_y", "modify.appearance", "modify.link", "modify.unlink",
    "modify.layer", "layer.create", "layer.update", "layer.delete",
    "block.create", "block.insert", "block.explode", "block.rename", "block.delete",
    "block.rebase", "block.add", "block.remove", "group.create", "group.rename", "group.ungroup",
    "selection_set.create", "selection_set.rename", "selection_set.delete",
    "clipboard.copy", "clipboard.cut", "clipboard.paste", "measure.distance", "measure.area",
    "cross_reference.update", "cross_reference.detach",
    "edit.undo", "edit.redo",
)

@testset "Stale drafting operations preserve revision, history and published data" begin
    @test length(operations) == length(unique(operations))
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "stale.sock"),
            session_token = repeat("a", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "stale.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Drafting revision boundary")).result
        project_id = opened["project_id"]
        old_revision = opened["revision"]
        serial = Ref(0)
        function edit(operation, revision; points = Vector{Float64}[], ids = String[])
            serial[] += 1
            return AIMORAService.dispatch_request!(state, "drafting-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision,
                    "transaction_id" => "drafting-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points,
                    "attributes" => Dict{String,Any}())).result
        end
        line = edit("draw.line", old_revision; points = [[0.0, 0.0], [80.0, 0.0]])
        @test line["status"] == "accepted"
        revision = line["revision"]
        owner = only(line["changed_owner_ids"])
        scene = line["drawing_scene"]
        saved = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision)).result
        @test saved["saved"]
        bytes = read(path)
        physical_hash = project_physics_hash(open_project(path).value.project)
        for operation in operations
            @testset "$operation" begin
                rejected = try
                    edit(operation, old_revision; ids = [owner])
                    nothing
                catch error
                    error isa AIMORAService.ServiceError || rethrow()
                    error
                end
                @test rejected isa AIMORAService.ServiceError
                if rejected isa AIMORAService.ServiceError
                    @test rejected.code == "REVISION_CONFLICT"
                    @test rejected.details["revision"] == revision
                end
                described = AIMORAService.dispatch_request!(state, "describe-$(serial[])",
                    "project.describe", Dict("project_id" => project_id)).result
                @test described["revision"] == revision
                @test described["drawing_scene"] == scene
                @test read(path) == bytes
            end
        end
        undone = edit("edit.undo", revision)
        @test isempty(undone["drawing_scene"]["items"])
        redone = edit("edit.redo", undone["revision"])
        @test redone["drawing_scene"] == scene
        @test project_physics_hash(open_project(path).value.project) == physical_hash
        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == scene
    end
end
println("DRAFTING_STALE_BOUNDARY_VERIFIED operations=", length(operations))
end
