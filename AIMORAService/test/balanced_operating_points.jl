# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Connected test. Supply AIMORA_STUDY_SOLVER_PATH in a configured engineering workspace.
module BalancedOperatingPointTests
using AIMORAService, AIMORAProject, Test, JSON3
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples",
    "core","balanced_feeder","build.jl"))

@testset "Balanced feeder scenarios through the Service" begin
    mktempdir() do root
        path = joinpath(root,"feeder.aimora.yaml")
        @test !AIMORAService._feeder_integer(false,0)
        @test !AIMORAService._feeder_integer(true,1)
        @test AIMORAService._feeder_integer(BigInt(1),1)
        saved = save_project(path,balanced_feeder())
        isnothing(saved.value) && error(string(saved.diagnostics))
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("b",64),allowed_roots=[root]))
        send(method,args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),method,args).result
        start() = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        stage = start()
        pid = stage["project_id"]
        solve(revision,scenario) = send("study.run",Dict("project_id"=>pid,
            "base_revision"=>revision,"scenario"=>scenario))
        function edit(op,ids=String[];attrs=Dict())
            stage = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:op)),"operation"=>op,"semantic_ids"=>ids,
                "points"=>Any[],"attributes"=>attrs))
            @test stage["status"] == "accepted"
            @test "study_results" in stage["invalidations"]
        end
        capture = get(ENV,"AIMORA_FEEDER_TRACE_DIRECTORY","")
        traces = isempty(capture) ? nothing : mktempdir(capture;prefix="feeder-",cleanup=false)
        findrow(rows,id) = only(r for r in rows if r["id"] == id)
        function plots()
            send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "sheet_range"=>Dict("first"=>1,"last"=>2)))
        end
        function run(label,scenario,volts,percent,loss)
            revision = stage["revision"]
            result = solve(revision,scenario)
            isnothing(traces) || write(joinpath(traces,label * ".json"),JSON3.write(result))
            @test result["revision"] == revision && result["scenario"] == scenario
            @test result["status"] == "converged"
            @test length(result["terminals"]) == 13
            @test result["terminal_owners"]["W21.to"] == "W21"
            @test result["terminal_owners"]["L35.supply"] == "L35"
            @test findrow(result["terminals"],"W21.to")["bus"] == "bus.lp2"
            @test findrow(result["terminals"],"GRID01.terminal")["p_kw"] < 0
            @test isapprox(findrow(result["buses"],"bus.load35")["voltage_kv"],volts/1000;atol=0.0001)
            @test isapprox(findrow(result["branches"],"W21")["loading_percent"],percent;atol=0.05)
            @test isapprox(sum(b["p_loss_kw"] for b in result["branches"]),loss;atol=0.01)
            pages = plots()
            @test pages["revision"] == revision
            @test length(pages["pages"]) == 2
            for scene in (result["drawing_scene"],(page["scene"] for page in pages["pages"])...)
                text = JSON3.write(scene)
                @test occursin("Rev " * revision[8:19],text)
                @test occursin(scenario * "  ",text)
                @test occursin(string(round(percent;digits=2))*"%",text)
            end
            for page in pages["pages"]
                receiving = page["view"] == "paper.panel"
                model = only(page["scene"]["paper"]["viewports"])["model"]
                connection = receiving ? "bus.lp2" : "bus.lv"
                @test count(row->row["owner_id"]==connection,model["symbol_instances"]) == (receiving ? 3 : 1)
                port = findrow(result["terminals"],receiving ? "W21.to" : "W21.from")
                voltage = findrow(result["buses"],port["bus"])["voltage_kv"]
                text = only(item["text"] for item in model["items"] if startswith(get(item,"text",""),"W21\n85 m"))
                fmt(x) = string(round(x;digits=2))
                @test occursin((receiving ? "To  " : "From  ") * fmt(1000voltage) * " V  " * fmt(port["current_a"]) * " A",text)
                @test occursin(fmt(port["p_kw"]) * " kW  " * fmt(port["q_kvar"]) * " kvar",text)
            end
            return result
        end
        initial = stage["revision"]
        @test stage["can_edit_demand"] && "study.edit_demand" in stage["edit_operations"]
        @test !AIMORAService._drafting_study_description(balanced_feeder())["can_edit_demand"]
        @test all(row["valid"] for row in values(stage["balanced_feeder"]))
        @test_throws ServiceError solve(initial,"Other")
        base = run("base","Base",392.59685,55.70873,1.606825)
        @testset "Unsupported requests preserve the displayed operating point" begin
            before = plots()
            request = Dict("project_id"=>pid,"base_revision"=>initial,"scenario"=>"Peak")
            options = Dict("study"=>"unbalanced_power_flow","representation"=>"phase_domain",
                "fidelity"=>"conductor_tree")
            for extra in (options,Dict("study"=>false),Dict("unknown"=>nothing),
                          (Dict(k=>v) for (k,v) in options)...)
                rejection = try
                    send("study.run",merge(request,extra))
                    nothing
                catch err
                    err isa ServiceError || rethrow()
                    err
                end
                @test rejection isa ServiceError && rejection.code == "STUDY_REJECTED" &&
                    occursin("balanced radial",rejection.message)
            end
            @test plots() == before
        end
        @testset "Check the operating point before presentation" begin
            flow = AIMORAService.AIMORA.PowerFlowStudy
            case = AIMORAService._balanced_case(open_project(path).value.project,"Base",initial)
            point = Base.invokelatest(flow.run_power_flow,case)
            @test AIMORAService._feeder_result(case,point)["terminals"] == base["terminals"]
            other = AIMORAService._balanced_case(open_project(path).value.project,"Peak",initial)
            @test_throws ServiceError AIMORAService._feeder_result(other,point)
            t = first(point.terminals)
            point.terminals[1] = flow.TerminalResult(t.id,t.bus,t.current_a+1,t.p_kw,t.q_kvar)
            @test_throws ServiceError AIMORAService._feeder_result(case,point)
        end
        peak = run("peak","Peak",388.50879,83.70728,3.703461)
        @test_throws ServiceError edit("study.edit_demand",["L35"];attrs=Dict("scenario"=>"Base","p_kw"=>"45"))
        @test send("project.describe",Dict("project_id"=>pid))["revision"] == initial
        edit("study.edit_demand",["L35"];attrs=Dict("scenario"=>"Base","p_kw"=>"45","q_kvar"=>"18"))
        @test !occursin("Rev ",JSON3.write(plots()))
        @test !occursin("Rev ",JSON3.write(stage["drawing_scene"]))
        @test_throws ServiceError solve(initial,"Base")
        changed = run("edited","Base",391.79711,60.18036,1.923561)
        @test changed["signature"] != base["signature"]
        @test solve(stage["revision"],"Peak")["terminals"] == peak["terminals"]
        edit("edit.undo")
        @test solve(stage["revision"],"Base")["terminals"] == base["terminals"]
        edit("edit.redo")
        @test solve(stage["revision"],"Base")["terminals"] == changed["terminals"]
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = start()
        pid = stage["project_id"]
        @test !occursin("Rev ",JSON3.write(plots()))
        for (scenario,p,q) in (("Base","45","18"),("Peak","60","25"))
            row = findrow(stage["balanced_feeder"][scenario]["loads"],"L35")
            @test (row["p_text"],row["q_text"]) == (p,q)
        end
        @test run("reopened","Base",391.79711,60.18036,1.923561)["terminals"] == changed["terminals"]
        @test solve(stage["revision"],"Peak")["terminals"] == peak["terminals"]
        pages = send("project.describe",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
            "sheet_range"=>Dict("first"=>1,"last"=>2)))
        @test pages["revision"] == stage["revision"]
        @test length(pages["pages"]) == 2
        for page in pages["pages"]
            model = only(page["scene"]["paper"]["viewports"])["model"]
            @test count(i->i["owner_id"]=="W21",model["symbol_instances"]) == 1
        end

        function panel!()
            stage = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>stage["revision"],
                "transaction_id"=>string(gensym(:view)),"operation"=>"view.switch",
                "semantic_ids"=>String[],"points"=>Any[],"attributes"=>Dict("view_id"=>"model.panel")))
            @test stage["status"] == "accepted"
            @test isempty(stage["invalidations"])
        end
        panel!()
        breaker(scene) = only(i for i in scene["symbol_instances"] if i["owner_id"] == "Q35")
        original = breaker(stage["drawing_scene"])
        @test Set(p["id"] for p in original["electrical_ports"]) == Set(["Q35.incoming","Q35.outgoing"])
        @test occursin("83.71%",JSON3.write(stage["drawing_scene"]))
        breaker_identity() = Dict("project_id"=>pid,"asset_id"=>"Q35")
        inspect() = send("inspector.describe",merge(breaker_identity(),Dict("view_id"=>"model.panel",
            "projection_id"=>original["projection_id"])))
        function contact!(model)
            before = stage["revision"]
            update = send("inspector.commit",merge(breaker_identity(),Dict("base_revision"=>inspect()["revision"],
                "edits"=>[Dict("path"=>"model.id","value"=>model)])))
            @test update["status"] == "accepted"
            stage = send("project.describe",Dict("project_id"=>pid))
            @test before != update["drawing_revision"] == stage["revision"]
            @test update["balanced_feeder"] == stage["balanced_feeder"]
            @test !occursin("Rev ",JSON3.write(update["drawing_scene"]))
        end
        function check_contact(opened)
            values = inspect()["values"]
            @test values["model.id"]["value"] == (opened ? "breaker.rated_open" : "breaker.rated_closed")
            @test values["nameplate.voltage"]["value"] == "0.4"
            @test values["nameplate.current"]["value"] == "160"
            sheets = plots()["pages"]
            @test length(sheets) == 2
            panel = only(page for page in sheets if page["view"] == "paper.panel")
            for scene in (stage["drawing_scene"],only(panel["scene"]["paper"]["viewports"])["model"])
                q = breaker(scene)
                @test (q["geometry_id"] != original["geometry_id"]) == opened
                @test q["projection_id"] == original["projection_id"]
                @test q["electrical_ports"] == original["electrical_ports"]
                caption = only(i["text"] for i in scene["items"] if startswith(get(i,"text",""),"Q35 · "))
                @test caption == (opened ? "Q35 · OPEN" : "Q35 · CLOSED")
            end
            for scene in (stage["drawing_scene"],(page["scene"] for page in sheets)...)
                text = JSON3.write(scene)
                @test !occursin("Rev ",text) && !occursin("83.71%",text) && !occursin("60.18%",text)
                @test occursin("85 m",text)
            end
            for scenario in ("Base","Peak")
                point = stage["balanced_feeder"][scenario]
                @test point["valid"] == !opened
                opened || continue
                for bus in ("bus.w35","bus.load35")
                    @test occursin(bus * " · unsupplied_bus",point["reason"])
                    @test occursin("Unsupplied loads: L35",point["reason"])
                end
                rejection = try
                    solve(stage["revision"],scenario)
                    nothing
                catch err
                    err isa ServiceError || rethrow()
                    err
                end
                @test rejection isa ServiceError && rejection.code == "STUDY_REJECTED" &&
                    rejection.message == point["reason"]
            end
            @test !occursin("Rev ",JSON3.write(plots()))
        end
        contact!("breaker.rated_open")
        check_contact(true)
        edit("edit.undo")
        check_contact(false)
        @test solve(stage["revision"],"Peak")["terminals"] == peak["terminals"]
        edit("edit.redo")
        check_contact(true)
        @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
        send("project.close",Dict("project_id"=>pid))
        stage = start()
        pid = stage["project_id"]
        panel!()
        check_contact(true)
        contact!("breaker.rated_closed")
        check_contact(false)
        @test solve(stage["revision"],"Base")["terminals"] == changed["terminals"]
        @test solve(stage["revision"],"Peak")["terminals"] == peak["terminals"]
    end
end
end
