module DraftingAnnotatedBlockServiceTests
using AIMORAService, AIMORAProject, Test
@testset "Annotated blocks preserve canonical text through service and storage" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint=joinpath(root,"annotations.sock"), session_token=repeat("f",64), allowed_roots=[root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root,"annotations.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state,"create","project.create",Dict("path"=>path,"name"=>"Annotated Blocks")).result
        revision=Ref(opened["revision"])
        serial=Ref(0)
        function edit(operation,ids=String[],points=Vector{Float64}[];attributes=Dict{String,Any}())
            serial[]+=1
            result=AIMORAService.dispatch_request!(state,"annotation-$(serial[])","semantic.commit",
                Dict{String,Any}("project_id"=>opened["project_id"],"base_revision"=>revision[],
                    "transaction_id"=>"annotation-$(serial[])","operation"=>operation,"semantic_ids"=>ids,"points"=>points,"attributes"=>attributes)).result
            @test result["status"]=="accepted"
            revision[]=result["revision"]
            return result
        end
        text=edit("draw.text",String[],[[1.0,2.0]];attributes=Dict("text"=>"Reusable label"))
        member_id=only(text["changed_owner_ids"])
        blocked=edit("block.create",[only(text["changed_owner_ids"])],[[0.0,0.0]];attributes=Dict("block_name"=>"Annotated"))
        instance=only(blocked["drawing_scene"]["items"])["owner_id"]
        @test only(blocked["drawing_scene"]["items"])["text"]=="Reusable label"
        @test only(blocked["drawing_scene"]["items"])["kind"]=="text"
        edited=edit("modify.text",[member_id],Vector{Float64}[];attributes=Dict("text"=>"Updated label"))
        @test all(item->item["text"]=="Updated label",edited["drawing_scene"]["items"])
        scaled=edit("modify.scale",[member_id],[[0.0,0.0]];attributes=Dict("factor"=>"2"))
        @test only(scaled["drawing_scene"]["items"])["font_point_size"]==20.0
        @test only(scaled["drawing_scene"]["items"])["points"]==[[2.0,4.0]]
        @test edit("edit.undo")["drawing_scene"]==edited["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"]==scaled["drawing_scene"]
        rotated=edit("modify.rotate",[member_id],[[0.0,0.0]];attributes=Dict("angle_degrees"=>"90"))
        @test only(rotated["drawing_scene"]["items"])["font_point_size"]==20.0
        @test only(rotated["drawing_scene"]["items"])["points"]==[[-4.0,2.0]]
        @test edit("edit.undo")["drawing_scene"]==scaled["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"]==rotated["drawing_scene"]
        instance_scaled=edit("modify.scale",[instance],[[0.0,0.0]];attributes=Dict("factor"=>"2"))
        @test only(instance_scaled["drawing_scene"]["items"])["font_point_size"]==40.0
        @test only(instance_scaled["drawing_scene"]["items"])["points"]==[[-8.0,4.0]]
        @test edit("edit.undo")["drawing_scene"]==rotated["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"]==instance_scaled["drawing_scene"]
        copied=edit("clipboard.copy",[instance],[[0.0,0.0]])
        pasted=edit("clipboard.paste",String[],[[10.0,20.0]];attributes=Dict("clipboard_json"=>copied["clipboard_json"]))
        @test length(pasted["drawing_scene"]["items"])==2
        @test all(item->item["text"]=="Updated label",pasted["drawing_scene"]["items"])
        @test any(item->item["points"]==[[2.0,24.0]],pasted["drawing_scene"]["items"])
        @test all(item->item["font_point_size"]==40.0,pasted["drawing_scene"]["items"])
        styled=edit("modify.appearance",[member_id];attributes=Dict("font_point_size"=>"12.5","font_bold"=>true))
        @test length(styled["drawing_scene"]["items"])==2
        for previous in pasted["drawing_scene"]["items"]
            current=only(item for item in styled["drawing_scene"]["items"] if item["owner_id"]==previous["owner_id"])
            @test current["points"]==previous["points"]
            @test current["text"]==previous["text"]
            if previous["owner_id"]==instance
                @test current["font_point_size"]==25.0
                @test current["font_bold"]===true
            else
                @test current==previous
            end
        end
        rejected_revision=revision[]
        @test_throws ServiceError edit("modify.appearance",[member_id,instance];attributes=Dict("font_bold"=>false))
        unchanged=AIMORAService.dispatch_request!(state,"appearance-rejected","project.describe",Dict("project_id"=>opened["project_id"])).result
        @test unchanged["revision"]==rejected_revision
        @test unchanged["drawing_scene"]==styled["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"]==pasted["drawing_scene"]
        @test edit("edit.redo")["drawing_scene"]==styled["drawing_scene"]
        @test edit("edit.undo")["drawing_scene"]==pasted["drawing_scene"]
        exploded=edit("block.explode",[instance])
        @test length(exploded["drawing_scene"]["items"])==2
        @test all(item->item["font_point_size"]==40.0,exploded["drawing_scene"]["items"])
        @test edit("edit.undo")["drawing_scene"]==pasted["drawing_scene"]
        AIMORAService.dispatch_request!(state,"save","project.save",Dict("project_id"=>opened["project_id"],"base_revision"=>revision[]))
        saved=open_project(path).value.project
        @test length(saved.drawings.labels)==2
        @test all(label->any(block->block.identity.id==label.view,saved.drawings.blocks),saved.drawings.labels)
        fresh=AIMORAService.ServiceState(configuration)
        reopened=AIMORAService.dispatch_request!(fresh,"open","project.open",Dict("path"=>path,"mode"=>"drafting")).result
        @test reopened["drawing_scene"]==pasted["drawing_scene"]
    end
end
end
