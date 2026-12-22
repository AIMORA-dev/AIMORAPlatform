# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAService, Test, JSON3
@testset "Balanced load without a project" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"draft.sock"),
            session_token=repeat("l",64),allowed_roots=[root]))
        request(args) = AIMORAService.dispatch_request!(state,string(gensym(:req)),
            "calculator.load_draft",args).result
        schema = request(Dict())["fields"]
        @test [x["key"] for x in schema] == ["id","p","q","v"]
        @test [x["unit"] for x in schema] == ["","kW","kvar","kV"]
        rows(p,q,v; id="L35") = [Dict("key"=>x["key"],"unit"=>x["unit"],"value"=>y)
            for (x,y) in zip(schema,(id,p,q,v))]
        preview(entries) = request(Dict("inputs"=>entries))
        given = rows("60","25","0.4")
        a = preview(given)
        @test preview(reverse(given)) == a
        @test a["power_factor_defined"]
        @test a["source"] == "manual.load"
        @test a["reactive_direction"] == "inductive"
        @test !haskey(a,"project_id") && !haskey(a,"reviewed")
        @test !isempty(JSON3.write(a))
        @test length(a["signature"]) == 64
        @test all(x->!isempty(x["formula"]) && !isempty(x["dependencies"]),a["outputs"])
        @test [x["unit"] for x in a["outputs"]] == ["kVA","A","ratio"]
        @test [x["real"] for x in a["outputs"]] ≈ [65,65/(sqrt(3)*0.4),60/65]
        b = preview(rows("60","-25","0.4"))
        @test b["reactive_direction"] == "capacitive"
        @test b["signature"] != a["signature"]
        @test b["outputs"] == a["outputs"]
        @test preview(rows("60","25","0.4";id="L21"))["signature"] != a["signature"]
        z = preview(rows("0","0","0.4"))
        @test !z["power_factor_defined"]
        @test z["reactive_direction"] == "none"
        @test [x["real"] for x in z["outputs"]] == [0,0]
        @test last(preview(rows("0","10","0.4"))["outputs"])["real"] == 0
        @test last(preview(rows("60","0","0.4"))["outputs"])["real"] == 1
        for invalid in (given[1:3],given[[1,2,2,4]],rows("60","25","0"),rows("-1","25","0.4"),
                        rows("1","NaN","0.4"),rows("1","2","-1"),rows("1","2","3";id=""))
            @test_throws ServiceError preview(invalid)
        end
        bad = deepcopy(given)
        bad[4]["unit"] = "V"
        @test_throws ServiceError preview(bad)
        @test_throws ServiceError request(Dict("inputs"=>given,"project_id"=>"L35"))
        @test preview(given) == a
    end
end
