# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _precompile_drafting_transactions()
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "drafting-precompile.sock"),
            session_token = repeat("p", 64), allowed_roots = [root])
        state = ServiceState(configuration)
        path = joinpath(root, "drafting-precompile.aimora.yaml")
        opened = dispatch_request!(state, "create", "project.create",
            Dict{String,Any}("path" => path, "name" => "Drafting precompile sample")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        selected_ids = String[]
        function commit(operation, points, selection)
            serial[] += 1
            response = dispatch_request!(state, "drafting-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "drafting-$(serial[])", "operation" => operation,
                    "semantic_ids" => selection, "points" => points,
                    "attributes" => Dict{String,Any}())).result
            revision[] = response["revision"]
            response
        end
        for (operation, points) in (
            ("draw.circle", [[10.0, 20.0], [15.0, 20.0]]),
            ("draw.ellipse", [[30.0, 40.0], [50.0, 50.0]]),
            ("draw.line", [[0.0, 0.0], [10.0, 0.0]]))
            response = commit(operation, points, String[])
            append!(selected_ids, response["changed_owner_ids"])
            for (edit_operation, edit_points) in (
                ("modify.move", [[0.0, 0.0], [1.0, 0.0]]),
                ("edit.undo", Vector{Float64}[]),
                ("edit.redo", Vector{Float64}[]),
                ("modify.erase", Vector{Float64}[]),
                ("edit.undo", Vector{Float64}[]),
                ("edit.redo", Vector{Float64}[]),
                ("edit.undo", Vector{Float64}[]))
                selection = startswith(edit_operation, "modify.") ? selected_ids : String[]
                commit(edit_operation, edit_points, selection)
            end
        end
        dispatch_request!(state, "save", "project.save",
            Dict{String,Any}("project_id" => project_id, "base_revision" => revision[]))
        fresh = ServiceState(configuration)
        dispatch_request!(fresh, "reopen", "project.open",
            Dict{String,Any}("path" => path, "mode" => "drafting"))
        nothing
    end
end

@compile_workload begin
    _precompile_drafting_transactions()
end
