# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module CalculatorRequestTests
using AIMORAService, AIMORAProject, Test, JSON3
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples","core","balanced_feeder","build.jl"))
calculator_example(locked) = balanced_feeder(;calculations=true,length_locked=locked)

@testset "Cable calculator Service preview and revision-bound commit" begin
    mktempdir() do root
        state=AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("v",64),allowed_roots=[root]))
        send(method,args)=AIMORAService.dispatch_request!(state,string(gensym(:request)),method,args).result
        function code(f)
            try
                f()
                "accepted"
            catch err
                err isa ServiceError || rethrow()
                get(err.details,"code",err.code)
            end
        end
        for locked in (true,false)
            path=joinpath(root,"cable-$locked.aimora.yaml")
            @test !isnothing(save_project(path,calculator_example(locked)).value)
            output=get(ENV,"AIMORA_CALCULATION_FIXTURES","")
            isempty(output) || cp(path,joinpath(output,basename(path)))
            open_file()=send("project.open",Dict("path"=>path,"mode"=>"drafting"))
            stage=open_file()
            pid=stage["project_id"]
            rev()=send("project.describe",Dict("project_id"=>pid))["revision"]
            update(s)=Dict("field"=>"electrical.length","unit"=>"m","value"=>s)
            preview(entries=[];base=stage["revision"])=send("calculator.preview",Dict(
                "project_id"=>pid,"base_revision"=>base,"asset"=>"W21","scenario"=>"Base","updates"=>entries))
            edit(op,attrs=Dict())=send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>stage["revision"],"transaction_id"=>string(gensym(:commit)),
                "operation"=>op,"attributes"=>attrs,"semantic_ids"=>startswith(op,"edit.") ? [] : ["W21"],"points"=>[]))
            initial=preview()
            @test initial["locked"]===locked
            length_field=only(x for x in initial["inputs"] if x["path"]=="W21.electrical.length")
            @test length_field["unit"]=="m" && length_field["value"]=="85"
            @test length_field["access"]==(locked ? "Protected" : "Editable")
            @test all(x->occursin(r"^[0-9a-f]{64}$",x["digest"]),initial["inputs"])
            if locked
                @test_throws AIMORAProject.SemanticValidationError AIMORAProject._plan_engineering_field_edit(
                    calculator_example(true),ProjectId("external"),ProjectId("W21"),FieldPath("electrical.length"),"96")
            end
            @test initial["length_m"]=="85"
            @test initial["current"]==initial["candidate"]
            @test !isempty(JSON3.write(initial))
            @test code(()->preview([update("95"),update("95")]))=="duplicate"
            @test code(()->preview([merge(update("95"),Dict("unit"=>"km"))]))=="INVALID_REQUEST"
            @test code(()->preview([update("95")];base="old"))=="REVISION_CONFLICT"
            @test rev()==stage["revision"]
            fields=Dict("length_m"=>"95","scenario"=>"Base","baseline"=>initial["baseline"],"reviewed"=>initial["reviewed"])
            apply(attrs)=edit("calculator.apply_length",attrs)
            if locked
                @test code(()->preview([update("95")]))=="locked"
                @test code(()->apply(fields))=="locked"
                @test rev()==stage["revision"]
                continue
            end
            result=preview([update("95")])
            @test result["candidate"]!=initial["current"]
            @test rev()==stage["revision"]
            @test code(()->apply(fields))=="stale"
            fields["reviewed"]=result["reviewed"]
            @test code(()->apply(merge(fields,Dict("locked"=>false))))=="STUDY_REJECTED"
            stage=apply(fields)
            @test preview()["length_m"]=="95"
            @test code(()->apply(fields))=="stale"
            stage=edit("edit.undo")
            @test preview()["length_m"]=="85"
            stage=edit("edit.redo")
            @test preview()["length_m"]=="95"
            @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
            saved=open_project(path).value.project
            owner=ProjectId("W21")
            record=only(canonical_asset(saved,owner).realizations)
            @test length(record.derived_parameters)==3
            inputs=Dict(string(x.path)=>x for x in record.parameters if startswith(string(x.path),"input."))
            @test haskey(inputs,"input.branch.electrical.length")
            @test inputs["input.branch.policy.length_locked"].provenance==canonical_asset(saved,owner).provenance
            @test all(d->Set(string.(collect(d.upstream_hashes)))==Set(x.value for x in values(inputs)),record.derived_parameters)
            @test AIMORAService._balanced_case(saved,"Peak","reopened").base_mva==0.63
            changed=AIMORAProject._plan_engineering_field_edit(saved,ProjectId("modify"),owner,FieldPath("electrical.length"),"96")
            stale=first(AIMORAProject._apply_command(saved,only(changed.commands)))
            @test code(()->AIMORAService._balanced_case(stale,"Base","new"))=="STUDY_REJECTED"
            send("project.close",Dict("project_id"=>pid))
            stage=open_file()
            pid=stage["project_id"]
            @test preview()["length_m"]=="95"
            @test code(()->apply(fields))=="stale"
        end
    end
end
end

module SeriesRecordTests
using AIMORAService, AIMORAProject, Test
import AIMORA
include(joinpath(@__DIR__,"..","..","..","AIMORAResources","AIMORACases","examples","core","balanced_feeder","build.jl"))
@testset "Transformer and fixed-temperature-unknown series calculations" begin
    mktempdir() do root
        state=AIMORAService.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("m",64),allowed_roots=[root]))
        send(method,args)=AIMORAService.dispatch_request!(state,string(gensym(:request)),method,args).result
        for line in (false,true)
            id = line ? "C-01" : "T01"
            owner=ProjectId(id)
            project=balanced_feeder(; fixed_line=line)
            path=joinpath(root,"$id.aimora.yaml")
            @test !isnothing(save_project(path,project).value)
            output=get(ENV,"AIMORA_CALCULATION_FIXTURES","")
            isempty(output) || cp(path,joinpath(output,basename(path)))
            launch()=send("project.open",Dict("path"=>path,"mode"=>"drafting"))
            stage=launch()
            pid=stage["project_id"]
            preview(entries=[])=send("calculator.preview",Dict(
                "project_id"=>pid,"base_revision"=>stage["revision"],
                "asset"=>id,"scenario"=>"Base","updates"=>entries))
            edit(op,attrs=Dict())=send("semantic.commit",Dict("project_id"=>pid,
                "base_revision"=>stage["revision"],"transaction_id"=>string(gensym(:commit)),
                "operation"=>op,"attributes"=>attrs,"semantic_ids"=>startswith(op,"edit.") ? [] : [id],"points"=>[]))
            initial=preview()
            op=line ? "calculator.apply_length" : "calculator.record_series"
            item=first(initial["current"])
            field(k)=only(x for x in initial["inputs"] if x["path"]==id*"."*k)
            @test allunique(x["path"] for x in initial["inputs"])
            @test all(x->!isempty(x["source"]),initial["inputs"])
            if line
                @test item["real"]≈.8 && item["imag"]≈.48
                @test initial["length_m"]=="4000"
                case=AIMORAService._balanced_case(project,"Peak","test")
                @test only(case.branches).temperature_c===nothing
                @test initial["temperature_c"]===nothing
                @test field("flow.resistance_basis")["value"]=="fixed_unknown_temperature"
                @test !any(x->x["path"]=="C-01.flow.temperature",initial["inputs"])
                cable=canonical_asset(project,owner)
                function with_state(state)
                    properties=[x for x in cable.common if string(x.path)!="flow.closed"]
                    isnothing(state) || push!(properties,AssetProperty(FieldPath("flow.closed"),state,cable.provenance))
                    AIMORAProject._replace_asset(project,AIMORAProject._asset_with(cable;common=properties))
                end
                for state in (nothing,1,"closed")
                    @test_throws ServiceError AIMORAService._balanced_case(with_state(state),"Base","invalid")
                end
                disconnected=AIMORAService._balanced_case(with_state(false),"Base","open")
                @test !only(disconnected.branches).closed
                @test any(d->d.code==:unsupplied_bus,AIMORA.PowerFlowStudy.validate_case(disconnected))
                @test only(case.loads).p_kw==3750
                @test case.base_mva==10
            else
                @test initial["record_only"] && !initial["saved"]
                @test initial["nominal_primary_a"] ≈ 33.07 atol=.01
                @test initial["nominal_secondary_a"] ≈ 909.33 atol=.01
                @test field("nameplate.test.load_loss")["value"]=="6300"
                @test field("nameplate.test.load_loss")["unit"]=="W"
                @test all(x->x["access"]=="Protected",initial["inputs"])
                @test item["real"]≈.01 && item["imag"]≈.045
                @test_throws ServiceError preview([Dict("field"=>"electrical.length","unit"=>"m","value"=>"1")])
            end
            attrs=Dict("scenario"=>"Base","baseline"=>initial["baseline"],"reviewed"=>initial["reviewed"])
            line && (attrs["length_m"]="4000")
            @test_throws ServiceError edit(op,merge(attrs,Dict("reviewed"=>repeat("0",64))))
            @test preview()==initial
            stage=edit(op,attrs)
            @test stage["status"]=="accepted"
            @test preview()["current"]==initial["current"]
            @test_throws ServiceError edit(op,attrs)
            stage=edit("edit.undo")
            @test stage["status"]=="accepted"
            line || @test !preview()["saved"]
            stage=edit("edit.redo")
            @test stage["status"]=="accepted"
            @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
            send("project.close",Dict("project_id"=>pid))
            stage=launch()
            pid=stage["project_id"]
            @test preview()["current"]==initial["current"]
            line || @test preview()["saved"]
            isempty(output) || cp(path,joinpath(output,"saved-"*basename(path)))
            saved=open_project(path).value.project
            @test canonical_asset(saved,owner).common==canonical_asset(project,owner).common
            r=only(canonical_asset(saved,owner).realizations)
            @test length(r.derived_parameters)==(line ? 3 : 2)
            @test all(x->!isempty(x.upstream_hashes),r.derived_parameters)
            @test AIMORAService._balanced_case(saved,"Peak","revision").frequency_hz==50
            if line
                stage = edit("study.switch_link",Dict("closed"=>false))
                @test send("project.save",Dict("project_id"=>pid,"base_revision"=>stage["revision"]))["saved"]
                reopened = canonical_asset(open_project(path).value.project,owner)
                contact = only(x for x in reopened.common if string(x.path)=="flow.closed")
                @test contact.value === false
                @test contact.provenance.licence.id == "LicenseRef-User"
                @test reopened.provenance == canonical_asset(saved,owner).provenance
            end
        end
    end
end
end
