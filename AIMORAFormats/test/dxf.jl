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
