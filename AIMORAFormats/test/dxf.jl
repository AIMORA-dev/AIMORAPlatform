@testset "Deterministic editable ASCII DXF lines" begin
    revision = repeat("a", 64)
    line = DxfLine("line.a", "layer.a", "Construction", (0.0, 1.0), (2.0, 3.0))
    other = DxfLine("line.b", "layer.b", "Notes", (1.0, 2.0), (4.0, -5.0))
    drawing = write_dxf_lines([line, other], "model.a", revision)
    @test drawing == write_dxf_lines([other, line], "model.a", revision)
    @test endswith(drawing, "0\r\nEOF\r\n")
    @test occursin("\$INSUNITS\r\n70\r\n4\r\n", drawing)
    @test count("0\r\nLINE\r\n", drawing) == 2
    @test occursin("1001\r\nAIMORA\r\n1000\r\nline.a\r\n", drawing)
    @test_throws ArgumentError write_dxf_lines([line, line], "model.a", revision)
    @test_throws ArgumentError write_dxf_lines([line], "model.a", revision; max_bytes = 100)
    @test_throws ArgumentError write_dxf_lines([line], "model.a", revision * "\n")
    for bad in ("Notes\r\n0\r\nEOF", "DEFPOINTS", "construction", "a/b")
        invalid = DxfLine("line.b", "layer.b", bad, other.start, other.stop)
        @test_throws ArgumentError write_dxf_lines([line, invalid], "model.a", revision)
    end
    for bad in ((NaN, 0.0), (Inf, 0.0), line.start)
        invalid = DxfLine(line.id, line.layer_id, line.layer, line.start, bad)
        @test_throws ArgumentError write_dxf_lines([invalid], "model.a", revision)
    end
end

@testset "Editable straight paths retain vertex order and explicit closure" begin
    revision = repeat("b", 64)
    line = DxfLine("line.a", "layer.a", "Outline", (2.0, 3.0), (0.0, 1.0))
    points = [(1.0, 2.0), (5.0, -3.0), (4.0, 0.0)]
    path = DxfPolyline("path.b", "layer.b", "Survey", points)
    loop = DxfPolyline("path.a", "layer.a", "Outline", [points; first(points)])
    entities = DxfEntity[line, path, loop]
    output = write_dxf_entities(entities, "model.a", revision)
    @test output == write_dxf_entities(reverse(entities), "model.a", revision)
    @test write_dxf_entities([line], "model.a", revision) == write_dxf_lines([line], "model.a", revision)
    @test count("0\r\nLWPOLYLINE\r\n", output) == 2
    for closed in (0, 1)
        @test occursin("100\r\nAcDbPolyline\r\n90\r\n3\r\n70\r\n$closed\r\n" *
            "10\r\n1.0\r\n20\r\n2.0\r\n10\r\n5.0\r\n20\r\n-3.0\r\n" *
            "10\r\n4.0\r\n20\r\n0.0\r\n1001\r\nAIMORA\r\n", output)
    end
    for invalid in (points[1:0], points[1:1], points[[1, 2, 1]], points[[1, 2, 2, 3]],
        [points; (NaN, 1.0)], [points; (0.0, Inf)], repeat(points, 22000))
        bad = DxfPolyline(path.id, path.layer_id, path.layer, invalid)
        @test_throws ArgumentError write_dxf_entities([bad], "model.a", revision)
    end
    @test_throws ArgumentError write_dxf_entities(entities, "model.a", revision; max_bytes = 900)
end

@testset "Analytic circular and elliptic model geometry" begin
    revision = repeat("d", 64)
    layer = ("layer.b", "Outline")
    center = (8.0, -3.0)
    circle = DxfCircle("disc.a", layer..., center, 5.0)
    arc = DxfArc("rim.a", layer..., center, 5.0, 330.0, 45.0)
    ellipse = DxfEllipse("ring.a", layer..., center, (4.0, 3.0), 0.25)
    curves = DxfEntity[circle, arc, ellipse]
    text = write_dxf_entities(curves, "model.a", revision)
    @test text == write_dxf_entities(reverse(curves), "model.a", revision)
    @test occursin("100\r\nAcDbArc\r\n50\r\n330.0\r\n51\r\n45.0\r\n", text)
    @test occursin("100\r\nAcDbEllipse\r\n", text)
    @test !occursin("POLYLINE", text)
    for invalid in (DxfCircle(circle.id, layer..., center, 0.0),
        DxfArc(arc.id, layer..., center, -1.0, 5.0, 30.0),
        DxfArc(arc.id, layer..., center, 1.0, 0.0, 360.0),
        DxfArc(arc.id, layer..., center, 1.0, 1.0, 1.0),
        DxfEllipse(ellipse.id, layer..., center, (1.0, 0.0), 1e-8),
        DxfEllipse(ellipse.id, layer..., center, (NaN, 0.0), 0.3),
        DxfEllipse(ellipse.id, layer..., center, (0.0, 0.0), 1.0),
        DxfEllipse(ellipse.id, layer..., center, (1.0, 0.0), 1.1))
        @test_throws ArgumentError write_dxf_entities([invalid], "model.a", revision)
    end
end

@testset "Editable single-line DXF text" begin
    label(text, anchor = (-1.0, 2.0), height = 3.5) =
        DxfText("label.a", "layer.a", "Notes", anchor, height, text)
    drawing(item) = write_dxf_entities([item], "model.a", repeat("b", 64))
    content = "Feeder A - 50% load"
    bytes = drawing(label(content))
    @test occursin("0\r\nTEXT\r\n", bytes)
    @test occursin("40\r\n3.5\r\n1\r\n$content\r\n7\r\nStandard\r\n", bytes)
    @test occursin(repeat("a", 255), drawing(label(repeat("a", 255))))
    for bad in ("", " ", " padded", "end ", "a\tB", "a\r\n0\r\nEOF", "a\0b", "a\x7fb",
        "%%c", "^J", raw"\U+0041", raw"\(x\)", "%<field>%", "Ω", repeat("a", 256))
        @test_throws ArgumentError drawing(label(bad))
    end
    @test_throws ArgumentError drawing(label(content, (Inf, 1.0)))
    for height in (0.0, -1.0, Inf, NaN)
        @test_throws ArgumentError drawing(label(content, (0.0, 0.0), height))
    end
end

@testset "Independent layer flags and editable model strokes" begin
    revision = repeat("d", 64)
    line = DxfLine("line.a", "layer.a", "Construction", (0.0, 0.0), (40.0, 0.0))
    arc = DxfArc("arc.b", "layer.b", "Edges", (0.0, 0.0), 10.0, 0.0, 90.0)
    note = DxfText("text.c", "layer.b", "Edges", (0.0, 1.0), 3.5, "Panel")
    items = DxfEntity[line, arc, note]
    states = Dict(line.layer_id => DxfLayerState(true, false), arc.layer_id => DxfLayerState(false, true))
    export_model(input; kwargs...) = write_dxf_entities(input, "model.a", revision; kwargs...)
    for (pattern, name, segments) in ((:dash, "AIMORA_DASH", 2), (:dot, "AIMORA_DOT", 2),
            (:dash_dot, "AIMORA_DASH_DOT", 4), (:solid, "CONTINUOUS", 0))
        strokes = Dict(line.id => DxfStroke(pattern, 35), arc.id => DxfStroke(:solid))
        output = export_model(items; layer_states = states, strokes)
        @test export_model(reverse(items); layer_states = states, strokes) == output
        @test occursin("2\r\nConstruction\r\n70\r\n0\r\n62\r\n7\r\n6\r\nCONTINUOUS\r\n290\r\n0\r\n", output)
        @test occursin("2\r\nEdges\r\n70\r\n0\r\n62\r\n-7\r\n6\r\nCONTINUOUS\r\n1001\r\n", output)
        @test occursin("3\r\n$name\r\n72\r\n65\r\n73\r\n$segments\r\n", output)
        @test occursin("8\r\nConstruction\r\n6\r\n$name\r\n370\r\n35\r\n", output)
        @test count("370\r\n", output) == 1
        @test_throws ArgumentError export_model(items; strokes, max_bytes = 180)
    end
    @test_throws ArgumentError DxfStroke(:unsupported)
    for weight in (-3, 0, 34, 212)
        @test_throws ArgumentError DxfStroke(:dash, weight)
    end
    @test_throws ArgumentError export_model([line]; layer_states = states)
    @test_throws ArgumentError export_model(items; strokes = Dict(note.id => DxfStroke(:dash)))
    @test_throws ArgumentError export_model(items; strokes = Dict("missing" => DxfStroke(:dot)))
end

@testset "Shared editable block geometry and translation-only references" begin
    line = DxfLine("member.a", "layer.a", "Detail", (2, 4), (7, 9))
    label = DxfText("member.b", "layer.b", "Notes", (2, 3), 2.5, "T1")
    frame = DxfBlock("block.a", "Frame", (2, 3), [line, label])
    a = DxfInsert("insert.a", "layer.c", "Plan", frame.id, frame.base)
    b = DxfInsert("insert.b", "layer.c", "Plan", frame.id, (20, 40))
    render(items, blocks; kwargs...) = write_dxf_entities(items, "view.a", repeat("f", 64); blocks, kwargs...)
    drawing = render([a, b], [frame])
    @test drawing == render([b, a], [DxfBlock(frame.id, frame.name, frame.base, [label, line])])
    for (kind, n) in (("BLOCK", 1), ("ENDBLK", 1), ("INSERT", 2), ("LINE", 1), ("TEXT", 1))
        @test count("\r\n0\r\n$kind\r\n", drawing) == n
    end
    @test occursin("Frame\r\n70\r\n0\r\n10\r\n2.0\r\n20\r\n3.0", drawing)
    @test count("1000\r\nblock.a\r\n", drawing) == 3
    @test_throws ArgumentError render([a], DxfBlock[])
    @test_throws ArgumentError render([line], [frame])
    @test_throws ArgumentError render(DxfEntity[a, line], [frame])
    @test_throws ArgumentError render([a], [frame]; strokes = Dict(a.id => DxfStroke(:dot)))
    @test_throws ArgumentError render([a], [frame]; max_bytes = 100)
    for bad in (DxfBlock(frame.id, "*Model_Space", frame.base, [line]),
        DxfBlock(frame.id, "Frame", (Inf, 0), [line]),
        DxfBlock(frame.id, "Frame", frame.base, DxfLine[]),
        DxfBlock(frame.id, "Frame", frame.base, [DxfLine("a", "layer.a", "0", line.start, line.stop)]))
        @test_throws ArgumentError render([a], [bad])
    end
end
