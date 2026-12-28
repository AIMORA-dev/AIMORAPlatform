# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module TerminalFeederTests
using AIMORAProject, AIMORASymbols, AIMORAService, Dates, UUIDs, Test
const P = AIMORAProject
const S = AIMORAService
const symbol_for = (boundary="power.grid_supply", regulator="transformer.two_winding",
    link="switching.circuit_breaker", zip="load.static")

function example(;locked=false, order="A,earth", load_id="consumer")
    id(s) = ObjectIdentity(ProjectId(s))
    dec(x) = parse_exact_decimal(string(x))
    point(x,y) = DrawingCoordinate(dec(x),dec(y))
    licence = LicenceIdentity("PolyForm-Noncommercial-1.0.0","Synthetic single phase test")
    src = ProvenanceSource(ProjectId("source.terminal"),"Synthetic feeder",
        licence;source_version="1.0.0")
    root = UUID("b35b8ac6-f7d8-434a-a640-e9cba5829729")
    ns = NamespaceId("aimora")
    registry = register_namespace(SemanticSchemaRegistry(),NamespaceRegistration(ns,root,licence,src))
    schemas = Set{String}()
    records = CanonicalRecord[]
    function record(owner,kind,name,roles=())
        schema = SemanticSchemaIdentity(uuid5(root,kind),ns,ProjectId(kind),v"1.0.0")
        fields = [CanonicalField("id",owner.id.value),CanonicalField("name",name)]
        for role in roles
            push!(fields,CanonicalField("terminal_$role",owner.id.value * ".$role"))
        end
        if !(kind in schemas)
            registry = register_schema(registry,SemanticSchema(schema,
                [SchemaField(f.name,SchemaString;required=true) for f in fields],src))
            push!(schemas,kind)
        end
        push!(records,CanonicalRecord(owner,schema,fields,src))
    end
    domain = electrical_ac_domain()
    wires(keys) = [CarrierIdentity(domain,ProjectId("carrier.$k")) for k in unique(keys)]
    assets,ports,links = CanonicalAsset[],SemanticPort[],PhysicalConnection[]
    semantics,placements,routes = ViewProjection[],DrawingProjection[],DrawingRoute[]
    labels = DrawingLabel[]
    symbols = AIMORASymbols.load_library(pkgdir(AIMORASymbols)).symbols
    doc,layer = ProjectId("drawing.feeder"),ProjectId("layer.power")
    view,model,paper = ProjectId("view.feeder"),ProjectId("model.feeder"),ProjectId("paper.feeder")
    record(ObjectIdentity(view),"view.schematic","Fixed taps")
    label(key,x,y,text) = push!(labels,DrawingLabel(id("text.$key"),model,layer,point(x,y),text,src))
    location = Dict("start"=>(480,230),"mid"=>(480,480),"end"=>(480,730))
    connected = Dict{String,Set{Symbol}}()
    function place(name,kind,ends,parameters,x,y,rotation)
        tag = join(("e"*s for s in split(name,'.')),'.')
        asset = id(tag)
        type = conductor_asset_type(kind)
        roles = P.terminal_roles(kind)
        record(asset,type.name.value,name,roles)
        values = AssetProperty[AssetProperty(FieldPath("equipment.id"),kind === :zip ? load_id : name,src)]
        for (path,item) in parameters
            value = if item isa Tuple
                PhysicalValue(ScalarQuantity(dec(item[1]),UnitId(item[2]),OrientationScalar),src)
            elseif item isa Complex
                PhysicalValue(ComplexQuantity(dec(real(item)),dec(imag(item)),UnitId("S"),OrientationScalar),src)
            else
                item
            end
            push!(values,AssetProperty(FieldPath(path),value,src))
        end
        projection = id("projection.$tag")
        push!(semantics,ViewProjection(projection,view,asset.id,src))
        bindings = DrawingTerminalBinding[]
        symbol = symbol_for[kind]
        for (role,(bus,phases)) in zip(roles,ends)
            push!(values,AssetProperty(FieldPath("$role.order"),kind === :zip ? order : join(phases,","),src))
            union!(get!(connected,bus,Set{Symbol}()),phases)
            port = id("$tag.$role")
            carriers = wires(phases)
            push!(ports,SemanticPort(port,asset.id,domain,PortBidirectional,carriers,src))
            connection = id("connection.$tag.$role")
            push!(links,PhysicalConnection(connection,port.id,ProjectId("bus.b$bus"),
                [CarrierMapping(w,w) for w in carriers],src))
            push!(bindings,DrawingTerminalBinding(port.id,symbol,role))
            offset = AIMORASymbols.symbol_terminal_anchor(symbols[symbol],role;rotation_degrees=rotation).position
            a,b = x+Int(offset.x.value),y+Int(offset.y.value)
            tx,ty = location[bus]
            path = [point(a,b)]
            if a!=tx && b!=ty
                push!(path,point(a,ty))
            end
            push!(path,point(tx,ty))
            push!(routes,DrawingRoute(id("wire.$tag.$role"),model,layer,path,src;semantic_connection=connection.id))
        end
        push!(assets,CanonicalAsset(asset,type,AssetProperty[],[conductor_realization(asset.id,kind,values,src)],src))
        push!(placements,DrawingProjection(id("drawing.$tag"),model,projection.id,layer,
            point(x,y),dec(rotation),dec(1),src;terminal_bindings=bindings))
        push!(labels,DrawingLabel(id("read.$tag"),model,layer,point(x+25,y),"Awaiting study",src;
            bound_owner=asset.id,bound_field="conductor_result"))
    end
    place("source",:boundary,[("start",[:A])],["frequency"=>(50,"Hz"),"band.low"=>(0.5,"1"),
        "band.minimum"=>(0.95,"1"),"band.maximum"=>(1.05,"1"),"source.A.real"=>(230,"V"),
        "source.A.imag"=>(0,"V")],480,120,0)
    function winding(name,first,second,ratio)
        return Pair{String,Any}["$name.origin"=>"Supplied resistive winding",
            "$name.r1.c1"=>complex(first),"$name.r1.c2"=>complex(-second),
            "$name.r2.c1"=>complex(-second),"$name.r2.c2"=>complex(ratio)]
    end
    taps = Pair{String,Any}["primary.ratio"=>(1,"1"),"secondary.ratio"=>(1,"1"),
        "first.ratio"=>(1,"1"),"second.ratio"=>(1.1,"1")]
    append!(taps,winding("first",1,1,1))
    append!(taps,winding("second",1.21,1.1,1))
    place("tap",:regulator,[("start",[:A]),("mid",[:A])],taps,480,350,90)
    switch = winding("terminal",10,10,10)
    push!(switch,"state"=>"closed")
    place("switch",:link,[("mid",[:A]),("end",[:A])],switch,480,600,90)
    place("consumer",:zip,[("end",[:A,:earth])],["nominal"=>(230,"V"),
        "base.active"=>(200,"W"),"base.reactive"=>(20,"var"),"peak.active"=>(300,"W"),
        "peak.reactive"=>(50,"var"),"zip.z"=>(0,"1"),"zip.i"=>(0,"1"),"zip.p"=>(1,"1")],480,840,180)
    nodes=GraphNode[]
    for bus in sort(collect(keys(connected)))
        owner = id("bus.b$bus")
        push!(nodes,GraphNode(owner,domain,wires(connected[bus]),src))
        projection = id("projection.b$bus")
        push!(semantics,ViewProjection(projection,view,owner.id,src))
        x,y = location[bus]
        push!(placements,DrawingProjection(id("drawing.b$bus"),model,projection.id,layer,point(x,y),dec(0),dec(1),src))
        label("b$bus",x+15,y-20,bus)
    end
    views = [DrawingView(ObjectIdentity(model),doc,"Network",DrawingModelSpace,src;semantic_view=view),
        DrawingView(ObjectIdentity(paper),doc,"Feeder sheet",DrawingPaperSpace,src)]
    sheet = DrawingSheet(id("sheet.feeder"),doc,paper,"Feeder",dec(1800),dec(890),src;
        frame=DrawingSheetFrame(dec(12),8,6),
        title=DrawingTitleBlock([DrawingSheetRevision("A","Fixed tap feeder","AIMORA","")]))
    viewport = DrawingViewport(id("window.feeder"),sheet.identity.id,model,point(0,0),
        dec(1768),dec(858),dec(0.31),dec(0),[layer],src)
    document = DrawingDocument(ObjectIdentity(doc),"Fixed tap example",[model,paper],[sheet.identity.id],src)
    drawing = DrawingWorkspace(;documents=[document],views,sheets=[sheet],viewports=[viewport],
        locks=locked ? [DrawingLock(id("lock.consumer"),ProjectId("drawing.econsumer"),[DrawingContentLock],src)] : DrawingLock[],
        layers=[DrawingLayer(ObjectIdentity(layer),doc,"Power",src)],projections=placements,routes,labels)
    graphs = SemanticGraphs(;nodes,ports,physical_connections=links,view_projections=semantics)
    metadata = ProjectMetadata(id("terminal.feeder"),"Fixed tap example",ns,v"1.0.0",DateTime(2026,12,26),src)
    return CanonicalProject(metadata,registry,P.terminal_feeder_units(),records,graphs,AssetLibrary(;assets),
        HierarchyModel(),ControlSystem(),EventScenarioModel(),OrchestrationModel(),drawing)
end


function inspector_demand(send,pid,owner,edits)
    target = Dict("project_id"=>pid,"asset_id"=>owner)
    doc = send("project.describe",Dict("project_id"=>pid))
    instance = only(i for i in doc["drawing_scene"]["symbol_instances"] if i["owner_id"]==owner)
    info = send("inspector.describe",merge(target,Dict("view_id"=>doc["drawing_view_id"],
        "projection_id"=>instance["projection_id"])))
    @test haskey(info["values"],"terminal.base.active")
    return send("inspector.commit",merge(target,Dict("base_revision"=>info["revision"],"edits"=>edits)))
end

function check(root)
    path=joinpath(root,"feeder.aimora.yaml")
    original=example()
    written=save_project(path,original)
    isnothing(written.value) && error(string(written.diagnostics))
    state=S.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
        session_token=repeat("f",64),allowed_roots=[root]))
    send(method,args)=S.dispatch_request!(state,string(gensym(:terminal)),method,args).result
    reopen()=send("project.open",Dict("path"=>path,"mode"=>"drafting"))
    opened=reopen()
    pid=opened["project_id"]
    describe()=send("project.describe",Dict("project_id"=>pid))
    revision()=describe()["revision"]
    run()=send("study.run",Dict("project_id"=>pid,"base_revision"=>revision(),
        "scenario"=>"Base","study"=>"unbalanced_power_flow","representation"=>"phase_domain",
        "fidelity"=>"terminal_network"))
    function edit(owner,path,value)
        target=Dict("asset_id"=>owner,"project_id"=>pid)
        doc=describe()
        instance=only(i for i in doc["drawing_scene"]["symbol_instances"] if i["owner_id"]==owner)
        info=send("inspector.describe",merge(target,Dict("view_id"=>doc["drawing_view_id"],
            "projection_id"=>instance["projection_id"])))
        @test haskey(info["values"],path)
        previous=revision()
        reply=send("inspector.commit",merge(target,Dict("base_revision"=>info["revision"],
            "edits"=>[Dict("path"=>path,"value"=>value)])))
        @test previous!=revision()==reply["drawing_revision"]
        @test all(i->!haskey(i,"unstudied_text"),describe()["drawing_scene"]["items"])
    end
    function history(operation)
        send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>revision(),
            "transaction_id"=>string(gensym(:history)),"operation"=>operation,
            "semantic_ids"=>String[],"points"=>[],"attributes"=>Dict{String,Any}()))
    end
    reasons()=describe()["conductor_feeder"]["Base"]
    @test reasons()["valid"]
    initial=revision()
    setting=Dict("path"=>"terminal.base.active","value"=>"220")
    function rejection(f,code,message)
        caught = try
            f()
            nothing
        catch err
            err isa S.ServiceError || rethrow()
            (err.code,err.message)
        end
        @test caught == (code,message)
        @test revision()==initial
    end
    unsupported = "Choose a supported setting for this device and scenario."
    for (inputs,code,message) in (
            ([setting,setting],"INVALID_REQUEST","Inspector edits contain duplicate paths."),
            ([setting,Dict("path"=>"asset.display_name","value"=>"ZZ")],
                "INSPECTOR_EDIT_UNAVAILABLE","Edit one declared engineering value at a time."),
            ([merge(setting,Dict("path"=>"terminal.peak.unknown"))],"STUDY_REJECTED",unsupported),
            ([merge(setting,Dict("display_unit"=>"kW"))],"STUDY_REJECTED","Use the displayed units."),
            ([setting,merge(setting,Dict("path"=>"terminal.peak.reactive"))],"STUDY_REJECTED",unsupported))
        rejection(() -> inspector_demand(send,pid,"econsumer",inputs),code,message)
    end
    # Public inspection normalizes away unrelated keys. Check the raw planner contract directly.
    loaded = open_project(path).value
    session = S.DraftingSession(loaded,ProjectId(describe()["drawing_view_id"]),
        first(loaded.project.drawings.layers).identity.id,state.configuration.limits,initial;inline_updates=true)
    bad = merge(setting,Dict("unexpected"=>"yes"))
    rejection(() -> S._terminal_inspector_plan(session,ProjectId("change"),ProjectId("econsumer"),[bad]),
        "STUDY_REJECTED","Use the displayed units.")
    mixed = Dict("transaction_id"=>"mixed","operation"=>"inspector.change_rating",
        "semantic_ids"=>["econsumer"],"points"=>Any[],
        "attributes"=>Dict("terminal_inputs"=>[setting],"designator"=>"ZZ"))
    rejection(() -> S._drafting_plan(session,mixed),"STUDY_REJECTED","Submit terminal settings separately.")
    edit("econsumer","terminal.base.active","220")
    @test only(reasons()["loads"])["p_w"]==220
    @test only(describe()["conductor_feeder"]["Peak"]["loads"])["p_w"]==300
    history("edit.undo")
    @test only(reasons()["loads"])["p_w"]==200
    history("edit.redo")
    @test only(reasons()["loads"])["p_w"]==220
    edit("etap","terminal.secondary.ratio","1.1")
    edit("eswitch","terminal.closed","open")
    @test !reasons()["valid"]
    @test occursin("end (consumer)",reasons()["reason"])
    @test_throws "Unsupplied" run()
    history("edit.undo")
    @test reasons()["valid"]
    history("edit.redo")
    @test !reasons()["valid"]
    edit("eswitch","terminal.closed","closed")
    @test send("project.save",Dict("project_id"=>pid,"base_revision"=>revision()))["saved"]
    pid=reopen()["project_id"]
    @test reasons()["valid"]
    saved=open_project(path).value.project
    @test saved.graphs.physical_connections==original.graphs.physical_connections
    for (id,field) in (("econsumer","base.active"),("etap","secondary.ratio"),("eswitch","state"))
        model(doc) = only(P.canonical_asset(doc,ProjectId(id)).realizations)
        before, after = model(original), model(saved)
        @test after.provenance == before.provenance
        untouched(r) = [p for p in r.parameters if string(p.path) != field]
        @test untouched(after) == untouched(before)
        prop = only(p for p in after.parameters if string(p.path) == field)
        @test prop.provenance.licence.id == "LicenseRef-User"
        @test startswith(prop.provenance.citation,"User-entered ")
        if id != "eswitch"
            @test prop.value.provenance == prop.provenance
        end
    end
    point=first(S._validated_conductors(saved,"Base",revision()))
    @test only(point.loads).p_w==220
    @test only(d for d in point.elements if d.id=="tap").y_s[1,1]==1.21
end

@testset "Terminal demand edits retain the imported model and identify the user input" begin
    mktempdir() do root
        reference = joinpath(@__DIR__, "..", "..", "..", "AIMORAResources",
            "references", "distribution")
        path = joinpath(root, "feeder.aimora.yaml")
        cp(joinpath(reference, "IEEE13_Assets.aimora.yaml"), path)
        notice = "IEEE13_Assets.NOTICE.txt"
        cp(joinpath(reference, notice), joinpath(root, notice))
        state = S.ServiceState(ServiceConfiguration(endpoint=joinpath(root,"test.sock"),
            session_token=repeat("f",64), allowed_roots=[root]))
        send(method,args) = S.dispatch_request!(state,string(gensym(:terminal)),method,args).result
        reopen() = send("project.open",Dict("path"=>path,"mode"=>"drafting"))
        pid = reopen()["project_id"]
        owner = ProjectId("eload.e634a")
        revision() = send("project.describe",Dict("project_id"=>pid))["revision"]
        commit() = inspector_demand(send,pid,owner.value,
            [Dict("path"=>"terminal.base.active","value"=>"150000")])
        history(tx,op) = send("semantic.commit",Dict("project_id"=>pid,"base_revision"=>revision(),
            "transaction_id"=>tx,"operation"=>op,"semantic_ids"=>String[],
            "points"=>Any[],"attributes"=>Dict{String,Any}()))
        model(doc) = only(P.canonical_asset(doc,owner).realizations)
        function snapshot()
            @test send("project.save",Dict("project_id"=>pid,"base_revision"=>revision()))["saved"]
            open_project(path).value.project
        end
        original = open_project(path).value.project
        before = model(original)
        @test before.provenance.id == ProjectId("source.terminal")
        @test P.conductor_demand(original,owner,"Base") == parse_exact_decimal.(("160000","110000"))
        previous = revision()
        reply = commit()
        @test reply["status"] == "accepted"
        @test reply["drawing_revision"] == revision()
        changed = revision()
        @test previous != changed
        edited = snapshot()
        after = model(edited)
        @test P.conductor_demand(edited,owner,"Base") == parse_exact_decimal.(("150000","110000"))
        @test P.conductor_demand(edited,owner,"Peak") == parse_exact_decimal.(("160000","110000"))
        @test after.provenance == before.provenance
        @test edited.metadata.provenance == original.metadata.provenance
        other(r) = [p for p in r.parameters if string(p.path) != "base.active"]
        @test other(after) == other(before)
        active = only(p for p in after.parameters if string(p.path) == "base.active")
        @test occursin(r"^action\.drafting\.h[0-9a-f]{64}\.input$",active.provenance.id.value)
        source = ProvenanceSource(active.provenance.id,
            "User-entered conductor demand",LicenceIdentity("LicenseRef-User","Rights defined by the project owner"))
        @test active.provenance == active.value.provenance == source
        repeated = commit()
        @test repeated["status"] == "accepted"
        @test repeated["revision"] == reply["revision"]
        @test repeated["drawing_revision"] == changed
        @test revision() == changed
        @test model(snapshot()) == after
        history("undo-demand","edit.undo")
        @test model(snapshot()) == before
        history("redo-demand","edit.redo")
        @test model(snapshot()) == after
        send("project.close",Dict("project_id"=>pid))
        pid = reopen()["project_id"]
        @test model(snapshot()) == after
        @test read(joinpath(root,notice)) == read(joinpath(reference,notice))
    end
end

@testset "Fixed terminal matrices and phase supply" begin
    @test_throws "Duplicate terminal" S._validated_conductors(example(load_id="source"),"Base","test")
    @test_throws "conductor mapping" S._validated_conductors(example(order="B,earth"),"Base","test")
    locked=example(locked=true)
    @test P.terminal_content_locked(locked,ProjectId("econsumer"))
    @test_throws "Unlock" P.plan_conductor_demand(locked,ProjectId("change"),ProjectId("econsumer"),
        "Base",parse_exact_decimal("90"),parse_exact_decimal("10"),first(locked.asset_library.assets).provenance)
    mktempdir(check)
end
end
