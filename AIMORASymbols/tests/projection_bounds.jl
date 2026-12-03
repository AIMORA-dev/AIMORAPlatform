@testset "Exact and conservative symbol projection envelopes" begin
    point(x, y) = AIMORASymbols.SymbolPoint(AIMORASymbols.ExactCoordinate(big(x) // big(1)), AIMORASymbols.ExactCoordinate(big(y) // big(1)))
    bounds = AIMORASymbols.SymbolBounds(point(-3, -1), point(5, 2))
    transform = AIMORASymbols.LocalTransform(point(2, 3), 90, AIMORASymbols.ExactCoordinate(big(2) // big(1)), AIMORASymbols.ExactCoordinate(big(1) // big(2)))
    projected = transform_symbol_bounds(bounds, transform; rotation_degrees = 90, scale = 3 // 2)
    @test projected.minimum.x.value == -39 // 2
    @test projected.maximum.x.value == 9 // 2
    @test projected.minimum.y.value == 3 // 2
    @test projected.maximum.y.value == 15 // 4
    wrapped = transform_symbol_bounds(bounds, transform; rotation_degrees = -270, scale = 3 // 2)
    @test wrapped.minimum.x == projected.minimum.x
    @test wrapped.maximum.y == projected.maximum.y
    conservative = transform_symbol_bounds(bounds, transform; rotation_degrees = 45 // 1, scale = 3 // 2)
    @test conservative.minimum.x.value == -93 // 4
    @test conservative.maximum.x.value == 93 // 4
    @test conservative.minimum.y == conservative.minimum.x
    @test conservative.maximum.y == conservative.maximum.x
    @test_throws ArgumentError transform_symbol_bounds(bounds, transform; scale = 0 // 1)
    @test_throws ArgumentError transform_symbol_bounds(bounds, transform; scale = -1 // 1)
    library = load_library(SYMBOL_ROOT)
    for symbol in values(library.symbols), rotation in (0, 90, 180, 270)
        envelope = symbol_projection_bounds(symbol; rotation_degrees = rotation, scale = 5 // 4)
        @test envelope.minimum.x.value < envelope.maximum.x.value
        @test envelope.minimum.y.value < envelope.maximum.y.value
    end
end
println("SYMBOL_PROJECTION_ENVELOPES_VERIFIED")
