module DraftingEditPauseTrace
using Test
using AIMORAService
using AIMORAService: ServiceState, dispatch_request!

function trace_drafting_edit_pauses(; samples::Int = 50)
    1 <= samples <= 100 || error("pause tracing requires one to 100 samples per family")
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "edit-pause.sock"),
            session_token = repeat("p", 64), allowed_roots = [root])
        state = ServiceState(configuration)
        opened = dispatch_request!(state, "create", "project.create",
            Dict{String,Any}("path" => joinpath(root, "edit-pause.aimora.yaml"),
                "name" => "Drafting edit pause fixture")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, points, owners; attributes = Dict{String,Any}())
            serial[] += 1
            response = dispatch_request!(state, "request-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id,
                    "base_revision" => revision[], "transaction_id" => "edit-$(serial[])",
                    "operation" => operation, "semantic_ids" => owners,
                    "points" => points, "attributes" => attributes)).result
            revision[] = response["revision"]
            return response
        end
        owners = Pair{String,String}[]
        for operation in ("draw.line", "draw.polyline", "draw.circle", "draw.ellipse", "draw.text")
            points = operation == "draw.text" ? [[0.0, 100.0]] : [[0.0, 0.0], [50.0, 20.0]]
            attributes = operation == "draw.text" ?
                Dict{String,Any}("text" => "Engineering paragraph\nSecond line") : Dict{String,Any}()
            response = edit(operation, points, String[]; attributes)
            @test response["status"] == "accepted"
            @test length(response["changed_owner_ids"]) == 1
            push!(owners, operation => only(response["changed_owner_ids"]))
        end
        filled = edit("draw.line", [[Float64(index), 200.0] for index in 0:250], String[])
        baseline = filled["drawing_scene"]
        @test length(baseline["items"]) == 255
        for (family, owner) in owners
            warmed = edit("modify.move", [[0.0, 0.0], [1.0, 0.0]], [owner])
            @test warmed["status"] == "accepted"
            @test edit("edit.undo", Vector{Float64}[], String[])["drawing_scene"] == baseline
            GC.enable_logging(true)
            try
                for sample in 1:samples
                    println("EDIT_INTERVAL_BEGIN family=", family, " sample=", sample)
                    flush(stdout)
                    flush(stderr)
                    started = time_ns()
                    response = edit("modify.move", [[0.0, 0.0], [1.0, 0.0]], [owner])
                    elapsed_ms = (time_ns() - started) / 1e6
                    flush(stderr)
                    println("EDIT_INTERVAL_END family=", family, " sample=", sample,
                        " elapsed_ms=", elapsed_ms)
                    flush(stdout)
                    @test response["status"] == "accepted"
                end
            finally
                GC.enable_logging(false)
            end
            for _ in 1:samples
                @test edit("edit.undo", Vector{Float64}[], String[])["status"] == "accepted"
            end
            described = dispatch_request!(state, "describe-$family", "project.describe",
                Dict{String,Any}("project_id" => project_id)).result
            @test described["drawing_scene"] == baseline
        end
        println("EDIT_PAUSE_TRACE_COMPLETE families=5 items=255 samples_per_family=", samples,
            " gc_policy=unchanged boundary=owner-local logging_perturbed=true")
    end
end

if abspath(PROGRAM_FILE) == (@__FILE__)
    @testset "Drafting edit pause intervals preserve exact history" begin
        trace_drafting_edit_pauses()
    end
end
end
