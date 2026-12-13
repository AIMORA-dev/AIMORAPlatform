# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DrawingSheetServiceTests
using AIMORAProject
using AIMORAService
using Test

function sheet_actions(state, project_id, opened)
    revision = Ref(opened["revision"])
    serial = Ref(0)
    describe() = AIMORAService.dispatch_request!(state, "describe", "project.describe",
        Dict("project_id" => project_id)).result
    function edit(operation, ids = String[], points = Vector{Float64}[];
        attributes = Dict{String,Any}(), base = revision[])
        serial[] += 1
        transaction = "sheets-$(serial[])"
        result = AIMORAService.dispatch_request!(state, transaction, "semantic.commit",
            Dict{String,Any}("project_id" => project_id, "base_revision" => base,
                "transaction_id" => transaction, "operation" => operation,
                "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
        revision[] = result["revision"]
        return result
    end
    switch(id) = edit("view.switch"; attributes = Dict("view_id" => id))
    create(name, width, height) = edit("sheet.create"; attributes =
        Dict("name" => name, "width" => width, "height" => height))
    sheets(reply) = [row for row in reply["drawing_views"] if row["space"] == "paper"]
    save() = AIMORAService.dispatch_request!(state, "save", "project.save",
        Dict("project_id" => project_id, "base_revision" => revision[])).result
    return edit, switch, create, sheets, save, describe, revision
end

@testset "Affine ellipse to principal radii" begin
    for (u,v) in (((3.0, 0.0), (0.0, 7.0)), ((4.0, -3.0), (3.0, 4.0)),
        ((1.0, 3.0), (2.0, -4.0)), ((-2.0, -1.0), (-3.0, -4.0)))
        (x, y), ratio = AIMORAService._dxf_ellipse_axes(u,v)
        @test 0 < ratio <= 1
        for t in range(0.0, 2pi; length = 17)
            px, py = u .* cos(t) .+ v .* sin(t)
            @test (px*x + py*y)^2 + ((py*x - px*y) / ratio)^2 ≈ (x*x + y*y)^2
        end
    end
end

@testset "model DXF is a read-only revision-bound drawing export" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "export.sock"),
            session_token = repeat("d", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "drawing.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Line export")).result
        project_id = opened["project_id"]
        model = opened["drawing_view_id"]
        edit, _, _, _, save, describe, revision = sheet_actions(state, project_id, opened)
        function exchange(; view = model, base = revision[], layer_states = nothing)
            parameters = Dict{String,Any}("project_id" => project_id, "base_revision" => base, "dxf_view" => view)
            isnothing(layer_states) || (parameters["dxf_layer_states"] = layer_states)
            AIMORAService.dispatch_request!(state, "export", "project.describe",
                parameters).result
        end
        @test !haskey(exchange(), "dxf")
        original = read(path)
        first = edit("draw.line", String[], [[0.0, 1.0], [3.0, -2.0]])
        owner = only(first["changed_owner_ids"])
        prior = describe()
        response = exchange()
        @test response["line_count"] == 1
        @test isempty(response["unsupported"])
        @test occursin("1000\r\n" * owner * "\r\n", response["dxf"])
        @test occursin("20\r\n-1.0\r\n", response["dxf"])
        @test exchange() == response
        @test_throws ServiceError exchange(base = opened["revision"])
        @test_throws ServiceError exchange(view = "other.view")
        @test describe() == prior
        @test read(path) == original
        @test response["polyline_count"] == 0
        points = [[0.0, 4.0], [8.0, 4.0], [8.0, 6.0]]
        open_path = edit("draw.polyline", String[], points)
        loop = edit("draw.polyline", String[], vcat(points, points[1:1]))
        paths = exchange()
        @test paths["line_count"] == 1
        @test paths["polyline_count"] == 2
        @test count("0\r\nLWPOLYLINE\r\n", paths["dxf"]) == 2
        for item in (open_path, loop)
            @test occursin(only(item["changed_owner_ids"]), paths["dxf"])
        end
        @test occursin("90\r\n3\r\n70\r\n1\r\n10\r\n0.0\r\n20\r\n-4.0\r\n", paths["dxf"])
        @test exchange() == paths
        circle = edit("draw.circle", String[], [[0.0, 0.0], [4.0, 0.0]])
        arc = edit("draw.arc", String[], [[-4.0, 0.0], [0.0, -4.0], [4.0, 0.0]])
        other_arc = edit("draw.arc", String[], [[-4.0, 0.0], [0.0, 4.0], [4.0, 0.0]])
        ellipse = edit("draw.ellipse", String[], [[6.0, 18.0], [14.0, 22.0]])
        curves = exchange()
        @test curves["curve_count"] == 4
        @test curves["polyline_count"] == 2
        for item in (circle, arc, other_arc, ellipse)
            @test occursin(only(item["changed_owner_ids"]), curves["dxf"])
        end
        @test count("0\r\nARC\r\n", curves["dxf"]) == 2
        @test occursin("0\r\nELLIPSE\r\n", curves["dxf"])
        @test occursin("0\r\nCIRCLE\r\n", curves["dxf"])
        label = edit("draw.text", String[], [[3.0, 4.0]]; attributes = Dict("text" => "Feeder A"))
        mixed = exchange()
        @test isempty(mixed["unsupported"])
        @test mixed["text_count"] == 1
        @test occursin(only(label["changed_owner_ids"]), mixed["dxf"])
        @test occursin("AcDbText\r\n10\r\n3.0\r\n20\r\n-4.0\r\n", mixed["dxf"])
        @test occursin("1\r\nFeeder A\r\n", mixed["dxf"])
        @test mixed["line_count"] == 1
        @test mixed["polyline_count"] == 2
        @test mixed["curve_count"] == 4
        edit("modify.appearance", label["changed_owner_ids"]; attributes = Dict("font_bold" => true))
        @test exchange()["unsupported"] == label["changed_owner_ids"]
        @test !haskey(exchange(), "dxf")
        edit("edit.undo")
        @test exchange()["text_count"] == 1
        edit("edit.redo")
        @test !haskey(exchange(), "dxf")
        edit("edit.undo")
        for text in ("%%d", raw"\(x_1\)", "two\nlines")
            invalid = edit("draw.text", String[], [[1.0, 2.0]]; attributes = Dict("text" => text))
            @test exchange()["unsupported"] == invalid["changed_owner_ids"]
            @test !haskey(exchange(), "dxf")
            edit("edit.undo")
        end
        edit("edit.undo")
        @test exchange()["line_count"] == 1
        @test describe()["can_redo"]
        save()
        saved = read(path)
        @test occursin(owner, exchange()["dxf"])
        @test read(path) == saved
        @test_throws ServiceError exchange(layer_states = 1)
        edit("modify.appearance", [owner]; attributes = Dict("stroke_pattern" => "dash_dot",
            "plot_lineweight" => "0.35"))
        styled = exchange(layer_states = true)
        @test occursin("6\r\nAIMORA_DASH_DOT\r\n370\r\n35\r\n", styled["dxf"])
        @test styled["hidden_layer_count"] == styled["nonprinting_layer_count"] == 0
        for attributes in (Dict("stroke_color" => "#123456"), Dict("stroke_width" => "2"),
                Dict("plot_lineweight" => "0.34"), Dict("plot_lineweight" => "0.35000000000000001"))
            edit("modify.appearance", [owner]; attributes)
            rejected = exchange(layer_states = true)
            @test rejected["unsupported"] == [owner]
            @test !haskey(rejected, "dxf")
            edit("edit.undo")
            restored = exchange(layer_states = true)
            # Undo restores appearance while issuing a new revision for every entity.
            previous_digest = chop(styled["revision"]; head = 7, tail = 0)
            current_digest = chop(revision[]; head = 7, tail = 0)
            @test restored["revision"] == revision[] != styled["revision"]
            @test count("1000\r\n$current_digest\r\n", restored["dxf"]) == 7
            @test restored["dxf"] == replace(styled["dxf"],
                "1000\r\n$previous_digest\r\n" => "1000\r\n$current_digest\r\n")
        end
        layer = only(edit("layer.create"; attributes = Dict("name" => "Guides"))["changed_owner_ids"])
        guide = edit("draw.line", String[], [[0, 0], [25, 0]]; attributes = Dict("layer_id" => layer))
        note = edit("draw.text", String[], [[0, 4]]; attributes = Dict("layer_id" => layer, "text" => "Guide"))
        edit("layer.update"; attributes = Dict("layer_id" => layer, "name" => "Guides",
            "visible" => false, "printable" => false))
        @test exchange()["unsupported"] == sort(vcat(guide["changed_owner_ids"], note["changed_owner_ids"]))
        @test !haskey(exchange(), "dxf")
        before_export = describe()
        layers = exchange(layer_states = true)
        @test layers["hidden_layer_count"] == layers["nonprinting_layer_count"] == 1
        @test occursin("62\r\n-7\r\n6\r\nCONTINUOUS\r\n290\r\n0\r\n", layers["dxf"])
        @test occursin("8\r\nGuides\r\n6\r\nAIMORA_DASH\r\n", layers["dxf"])
        @test occursin("1\r\nGuide\r\n", layers["dxf"])
        @test exchange(layer_states = true) == layers
        @test describe() == before_export
        @test read(path) == saved
    end
end

@testset "paper sheets preserve order and share one drawing history" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "sheets.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "drawing.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Sheet editing")).result
        project_id = opened["project_id"]
        model_id = opened["drawing_view_id"]
        edit, switch, create, sheets, save, describe, revision = sheet_actions(state, project_id, opened)
        initial = open_project(path).value.project

        @test opened["can_edit_sheets"]
        sizes = opened["drawing_sheet_sizes"]
        @test [(size["name"], size["width"], size["height"]) for size in sizes] ==
            [("A0", "841", "1189"), ("A1", "594", "841"), ("A2", "420", "594"),
             ("A3", "297", "420"), ("A4", "210", "297")]
        @test isempty(sheets(opened))
        plan = only(sheets(create("Plan", "420", "297")))
        detail = last(sheets(create("Detail", "210", "297")))
        @test [row["name"] for row in sheets(describe())] == ["Plan", "Detail"]
        @test plan["id"] != detail["id"]
        @test plan["sheet_id"] != detail["sheet_id"]
        created_revision = revision[]
        @test switch(detail["id"])["revision"] == created_revision
        # Undo from the sheet being removed must leave an operable model-space session.
        undone = edit("edit.undo")
        @test undone["drawing_view_id"] == model_id
        @test sheets(undone) == [plan]
        @test sheets(edit("edit.redo")) == [plan, detail]

        for (row, y) in ((plan, 5.0), (detail, 15.0))
            selected = switch(row["id"])
            @test selected["drawing_view_id"] == row["id"]
            @test isempty(selected["drawing_scene"]["items"])
            added = edit("draw.line", String[], [[5.0, y], [35.0, y]])
            @test only(added["drawing_scene"]["items"])["points"] == [[5.0, y], [35.0, y]]
        end
        original_order = [plan["sheet_id"], detail["sheet_id"]]
        reversed_order = reverse(original_order)
        @test sheets(edit("sheet.reorder", reversed_order)) == [detail, plan]
        @test save()["saved"]
        saved = read(path)
        before_rejections = describe()
        book(first, last; base = revision[]) = AIMORAService.dispatch_request!(
            state, "plot", "project.describe", Dict("project_id" => project_id,
                "base_revision" => base, "sheet_range" => Dict("first" => first, "last" => last))).result
        output = book(1, 2)
        @test output["revision"] == before_rejections["revision"]
        pages = output["pages"]
        @test getindex.(pages, "view") == [detail["id"], plan["id"]]
        @test [page["scene"]["paper"]["width"] for page in pages] == [210, 420]
        @test [only(page["scene"]["items"])["points"][1] for page in pages] == [[5, 15], [5, 5]]
        @test only(book(2, 2)["pages"]) == last(pages)
        @test_throws ServiceError book(2, 1)
        @test_throws ServiceError book(1, 3)
        @test_throws ServiceError book(true, 1)
        @test_throws ServiceError book(1, 2; base = created_revision)
        @test describe() == before_rejections
        @test_throws ServiceError create("plan", "420", "297")
        @test_throws ServiceError create("Invalid", "0", "297")
        @test_throws ServiceError edit("sheet.reorder", [detail["sheet_id"], "sheet.foreign"])
        @test_throws ServiceError switch("view.foreign")
        @test_throws ServiceError edit("sheet.reorder", original_order; base = created_revision)
        @test describe() == before_rejections
        @test read(path) == saved
        @test sheets(edit("edit.undo")) == [plan, detail]
        @test sheets(edit("edit.redo")) == [detail, plan]
        @test save()["saved"]
        @test read(path) == saved

        fresh = AIMORAService.ServiceState(configuration)
        reopened = AIMORAService.dispatch_request!(fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_view_id"] == model_id
        @test sheets(reopened) == [detail, plan]
        @test !reopened["modified"]
        final = open_project(path).value.project
        @test project_physics_hash(final) == project_physics_hash(initial)
        @test Set(entity.container.value for entity in final.drawings.entities) == Set([plan["id"], detail["id"]])

        switch(model_id)
        line = edit("draw.line", String[], [[-40.0, 0.0], [45.0, 0.0]])
        model_items = line["drawing_scene"]["items"]
        layer = only(line["drawing_layers"])["id"]
        extra_layer = only(edit("layer.create"; attributes = Dict("name" => "Guides"))["changed_owner_ids"])
        full_model = edit("draw.line", String[], [[0.0, -30.0], [0.0, 30.0]];
            attributes = Dict("layer_id" => extra_layer))["drawing_scene"]["items"]
        @test length(full_model) == length(model_items) + 1
        before_plot = describe()
        function plot(window = nothing; view = model_id)
            parameters = Dict{String,Any}("project_id" => project_id,
                "base_revision" => revision[], "plot_view" => view)
            isnothing(window) || (parameters["window"] = window)
            return AIMORAService.dispatch_request!(state, "model", "project.describe", parameters).result
        end
        @test plot()["scene"]["items"] == full_model
        window = Dict{String,Any}("width" => 420, "height" => 297, "margin" => 10,
            "left" => -50, "top" => -40, "right" => 50, "bottom" => 40, "center" => true)
        projection = only(plot(window)["scene"]["paper"]["viewports"])
        @test projection["model"]["items"] == full_model
        @test projection["origin"] == [210, 148.5]
        @test projection["scale"] == 277 / 80
        @test_throws ServiceError plot(merge(window, Dict("scale" => 4)))
        @test_throws ServiceError plot(merge(window, Dict("right" => false)))
        @test_throws ServiceError plot(window; view = detail["id"])
        @test describe() == before_plot
        paper = switch(plan["id"])["drawing_scene"]
        @test paper["paper"]["width"] == 420
        @test isempty(paper["paper"]["viewports"])
        viewport(; margin = "10", scale = "0.5", source = model_id) =
            edit("viewport.create", [layer]; attributes = Dict("model" => source,
                "margin" => margin, "scale" => scale, "rotation" => "90",
                "offset_x" => "5", "offset_y" => "-3.5"))
        prior = describe()
        @test_throws ServiceError viewport(scale = "0")
        @test_throws ServiceError viewport(margin = "150")
        @test_throws ServiceError viewport(source = detail["id"])
        @test describe() == prior
        added = viewport()["drawing_scene"]
        @test added["items"] == paper["items"]
        frame = only(added["paper"]["viewports"])
        @test frame["origin"] == [215, 145]
        @test frame["clip"] == [10, 10, 400, 277]
        @test frame["rotation"] == 90 && frame["scale"] == 0.5
        @test frame["model"]["items"] == model_items
        @test_throws ServiceError viewport()
        @test edit("edit.undo")["drawing_scene"] == paper
        @test edit("edit.redo")["drawing_scene"] == added
        @test save()["saved"]
        restored = open_project(path).value.project
        @test project_physics_hash(restored) == project_physics_hash(initial)
        @test only(restored.drawings.viewports).identity.id.value == frame["id"]
        @test AIMORAService._drafting_scene(restored, ProjectId(plan["id"]), configuration.limits) == added
        border(; margin = "10", columns = "8", rows = "4", enabled = true) =
            edit("sheet.frame"; attributes = Dict("margin" => margin, "columns" => columns,
                "rows" => rows, "enabled" => enabled))
        @test_throws ServiceError border(columns = "0")
        @test_throws ServiceError border(rows = "27")
        @test_throws ServiceError border(margin = "140")
        @test describe()["drawing_scene"] == added
        bordered = border()["drawing_scene"]
        grid = bordered["paper"]["frame"]
        @test length(grid["rules"]) == 24
        @test length(grid["cells"]) == 24
        @test bordered["paper"]["viewports"] == added["paper"]["viewports"]
        @test bordered["items"] == added["items"]
        @test edit("edit.undo")["drawing_scene"] == added
        @test edit("edit.redo")["drawing_scene"] == bordered
        @test border(enabled = false)["drawing_scene"] == added
        @test edit("edit.undo")["drawing_scene"] == bordered
        @test save()["saved"]
        framed = open_project(path).value.project
        @test project_physics_hash(framed) == project_physics_hash(initial)
        @test AIMORAService._drafting_scene(framed, ProjectId(plan["id"]), configuration.limits) == bordered
        title(rows; top = false) = edit("sheet.title"; attributes = Dict("revisions" => rows, "top" => top))["drawing_scene"]
        drafted = ["A", "Initial design", "Designer", ""]
        approved = ["B", "Reviewed line", "Designer", "Reviewer"]
        @test_throws ServiceError title([drafted, drafted])
        @test_throws ServiceError title([["", "Invalid", "Designer", ""]])
        @test describe()["drawing_scene"] == bordered
        titled = title([drafted, approved])
        block = titled["paper"]["title"]
        labels(scene) = [cell["text"] for cell in scene["paper"]["title"]["cells"]]
        @test block["sheet_id"] == plan["sheet_id"]
        @test block["project_id"] == initial.metadata.identity.id.value
        @test block["revisions"] == [drafted, approved]
        @test labels(titled)[1:3] == ["Sheet editing", "Plan", "Sheet 2 / 2"]
        @test labels(titled)[end-4:end] == ["Pending", approved...]
        @test titled["paper"]["frame"] == grid
        @test edit("edit.undo")["drawing_scene"] == bordered
        @test edit("edit.redo")["drawing_scene"] == titled
        @test "Sheet 1 / 2" in labels(edit("sheet.reorder", original_order)["drawing_scene"])
        @test edit("edit.undo")["drawing_scene"] == titled
        upper = title([drafted, approved]; top = true)
        @test upper["paper"]["title"]["top"]
        @test first(upper["paper"]["title"]["cells"])["rect"][2] == 10
        @test labels(upper) == labels(titled)
        @test edit("edit.undo")["drawing_scene"] == titled
        @test title([]) == bordered
        @test edit("edit.undo")["drawing_scene"] == titled
        @test save()["saved"]
        issued = open_project(path).value.project
        @test project_physics_hash(issued) == project_physics_hash(initial)
        @test AIMORAService._drafting_scene(issued, ProjectId(plan["id"]), configuration.limits) == titled
        @test !haskey(switch(detail["id"])["drawing_scene"]["paper"], "frame")
        @test switch(model_id)["drawing_scene"]["items"] == full_model
        @test_throws ServiceError border()
    end
end

@testset "Equipment references follow viewport projection and sheet order" begin
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "sheets.sock"),
            session_token = repeat("f", 64), allowed_roots = [root])
        state = AIMORAService.ServiceState(configuration)
        path = joinpath(root, "drawing.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Schedule", "mode" => "circuit")).result
        project_id = opened["project_id"]
        model_id = opened["drawing_view_id"]
        edit, switch, create, sheets, save, describe, revision = sheet_actions(state, project_id, opened)
        catalog = "aimora://catalog/system/passive.resistor@1.0.0"
        placed = edit("equipment.place", [catalog], [[10, 20]];
            attributes = Dict("catalog_id" => catalog, "assembly" => false))
        tag = only(placed["equipment"])
        layer = only(placed["drawing_layers"])["id"]
        detail = only(sheets(create("Detail", "420", "297")))
        summary = last(sheets(create("Index", "420", "297")))
        switch(detail["id"])
        edit("viewport.create", [layer]; attributes = Dict("model" => model_id, "margin" => "10",
            "scale" => "2", "rotation" => "90", "offset_x" => "0", "offset_y" => "0"))
        edit("sheet.frame"; attributes = Dict("enabled" => true, "columns" => "8",
            "rows" => "4", "margin" => "10"))
        switch(summary["id"])
        index(notes) = edit("sheet.index"; attributes = Dict("equipment" => true,
            "legend" => true, "notes" => notes))["drawing_scene"]
        @test_throws ServiceError index([""])
        result = index(["All dimensions in mm"])
        table = result["paper"]["index"]
        texts(scene) = [cell["text"] for cell in scene["paper"]["index"]["cells"]]
        @test table["asset_ids"] == [tag["owner_id"]]
        @test "R1" in texts(result)
        @test "passive.resistor" in texts(result)
        key = table["key"]
        @test isempty(key["items"])
        @test only(key["symbol_instances"])["owner_id"] == "passive.resistor"
        @test only(key["symbol_geometries"])["symbol_id"] == "passive.resistor"
        @test !haskey(only(key["symbol_instances"]), "electrical_ports")
        @test "1. All dimensions in mm" in texts(result)
        # Rotation sends (10, 20) to (170, 168.5) on the first sheet.
        @test "1/C4" in texts(result)
        reversed = edit("sheet.reorder", [summary["sheet_id"], detail["sheet_id"]])["drawing_scene"]
        @test "2/C4" in texts(reversed)
        @test edit("edit.undo")["drawing_scene"] == result
        @test edit("edit.redo")["drawing_scene"] == reversed
        @test save()["saved"]
        restored = open_project(path).value.project
        @test AIMORAService._drafting_scene(restored, ProjectId(summary["id"]), configuration.limits) == reversed
        # Keep inventory, but omit screen-only geometry and its sheet references.
        edit("layer.update"; attributes = Dict("layer_id" => layer,
            "name" => "Working", "visible" => true, "printable" => false))
        @test "R1" in texts(describe()["drawing_scene"])
        pages = AIMORAService.dispatch_request!(state, "paper", "project.describe",
            Dict("project_id" => project_id, "base_revision" => revision[],
                "sheet_range" => Dict("first" => 1, "last" => 2))).result["pages"]
        @test pages[1]["scene"]["paper"]["index"]["asset_ids"] == [tag["owner_id"]]
        @test "Not plotted" in texts(pages[1]["scene"])
        @test !("2/C4" in texts(pages[1]["scene"]))
        @test "2/C4" in texts(describe()["drawing_scene"])
        @test isempty(only(pages[2]["scene"]["paper"]["viewports"])["model"]["symbol_instances"])
        @test edit("edit.undo")["drawing_scene"] == reversed
    end
end
end
