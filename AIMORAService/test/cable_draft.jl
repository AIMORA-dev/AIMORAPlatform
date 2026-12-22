# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAService, Test, JSON3
@testset "Cable preview without a project" begin
    mktempdir() do root
        state=AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("v",64),allowed_roots=[root]))
        request(params)=AIMORAService.dispatch_request!(state,string(gensym(:req)),"calculator.cable_draft",params).result
        schema=request(Dict())["fields"]
        @test length(schema)==13 && allunique(x["key"] for x in schema)
        function rows(values)
            [Dict("key"=>x["key"],"unit"=>x["unit"],"value"=>v) for (x,v) in zip(schema,values)]
        end
        inputs=rows(["C-01","bus.grid","bus.load","4000","0.20","0.12","unknown","1","200","Closed","10","11","50"])
        preview(r)=request(Dict("inputs"=>r))
        result=preview(inputs)
        @test preview(reverse(inputs))==result
        @test result["source"]=="manual.cable" && result["method"]=="series/1"
        @test !haskey(result,"project_id") && !haskey(result,"reviewed")
        @test length(result["signature"])==64
        @test !isempty(JSON3.write(result))
        values=Dict(x["name"]=>complex(x["real"],x["imag"]) for x in result["outputs"])
        @test values["impedance"]≈.8+.48im
        @test values["per_unit"]≈(.8+.48im)*10/121
        @test values["inductance"]≈.48/(100pi)
        @test all(x->!isempty(x["formula"]) && !isempty(x["dependencies"]),result["outputs"])
        second=preview(rows(["W21","bus.w21","bus.lp2","85","0.125","0.08","75","1","350","Closed","0.63","0.4","50"]))
        @test second["signature"]!=result["signature"]
        @test first(second["outputs"])["real"]≈0.010625
        @test first(second["outputs"])["imag"]≈0.0068
        @test_throws ServiceError preview(inputs[1:12])
        @test_throws ServiceError preview([inputs[1:12];inputs[1]])
        @test_throws ServiceError request(Dict("inputs"=>inputs,"project_id"=>"alien"))
        for (i,key,v) in ((1,"value",""),(2,"value","bus.load"),(4,"unit","km"),(4,"value","0"),
                (5,"value","-1"),(5,"value","1e-500"),(6,"value","NaN"),(7,"value","-300"),
                (8,"value","1.5"),(8,"value","0"),(9,"value","0"),(10,"value","true"),(11,"value","Inf"),
                (12,"value","0"),(13,"value","0"))
            bad=deepcopy(inputs)
            bad[i][key]=v
            @test_throws ServiceError preview(bad)
        end
        @test isempty(readdir(root))
    end
end
