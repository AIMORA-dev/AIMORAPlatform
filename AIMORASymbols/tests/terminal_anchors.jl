# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
@testset "Registered exact visual terminal anchors" begin
    library = load_library(SYMBOL_ROOT)
    symbol = library.symbols["transformer.two_winding"]
    primary = symbol_terminal_anchor(symbol, "primary"; rotation_degrees = 90, scale = 3 // 2)
    @test primary.position.x.value == 0
    @test primary.position.y.value == -15
    @test primary.direction_degrees == 270
    @test primary.port_id == "primary"
    @test primary.canonical_hash == symbol.canonical_hash
    secondary = symbol_terminal_anchor(symbol, "secondary"; rotation_degrees = 270, scale = 5 // 4)
    @test secondary.position.x.value == 0
    @test secondary.position.y.value == -25 // 2
    @test secondary.direction_degrees == 270
    @test_throws ArgumentError symbol_terminal_anchor(symbol, "missing")
    @test_throws ArgumentError symbol_terminal_anchor(symbol, "primary"; rotation_degrees = 45)
    @test_throws ArgumentError symbol_terminal_anchor(symbol, "primary"; scale = 0 // 1)
    for candidate in values(library.symbols), port in candidate.ports, rotation in candidate.rotations
        anchor = symbol_terminal_anchor(candidate, port.id; rotation_degrees = rotation)
        @test anchor.port_id == port.id
        @test anchor.direction_degrees == mod(port.direction_degrees + rotation, 360)
    end
end
println("REGISTERED_SYMBOL_TERMINAL_ANCHORS_VERIFIED")

@testset "Visible leads meet registered pins at every selectable orientation" begin
    library = load_library(SYMBOL_ROOT)
    for symbol in values(library.symbols), ((state, level), variant) in symbol.variants
        @testset "$(symbol.id) $state $level" begin
            ends = SymbolPoint[]
            for primitive in variant.primitives
                if primitive isa LinePrimitive
                    push!(ends, primitive.first, primitive.last)
                elseif primitive isa PolylinePrimitive
                    push!(ends, first(primitive.points), last(primitive.points))
                elseif primitive isa CirclePrimitive && symbol.id in ("power.terminal", "power.junction")
                    # These two ports are marked at the center of the connection glyph.
                    push!(ends, primitive.center)
                end
            end
            transform = variant.transform
            for rotation in symbol.rotations
                function projected(point)
                    x, y = AIMORASymbols._quarter_turn_coordinates(
                        point.x.value * transform.scale_x.value, point.y.value * transform.scale_y.value,
                        transform.rotation_degrees)
                    return AIMORASymbols._quarter_turn_coordinates(x + transform.translation.x.value,
                        y + transform.translation.y.value, rotation)
                end
                positions = Set(projected.(ends))
                for port in symbol.ports
                    anchor = symbol_terminal_anchor(symbol, port.id; rotation_degrees = rotation,
                        state, level_of_detail = level)
                    @test (anchor.position.x.value, anchor.position.y.value) in positions
                end
            end
        end
    end
end

@testset "Single-line convention preserves every terminal anchor" begin
    library = load_library(SYMBOL_ROOT)
    for id in ("transformer.two_winding", "transformer.three_winding", "passive.resistor", "passive.shunt_capacitor")
        symbol = library.symbols[id]
        @test select_variant(symbol; level_of_detail = "iec_sld").level_of_detail == "iec_sld"
        @test geometry_signature(compile_symbol(symbol, RetainedSceneTarget(); level_of_detail = "iec_sld")) !=
            geometry_signature(compile_symbol(symbol, RetainedSceneTarget()))
        for port in symbol.ports, rotation in symbol.rotations
            anchor(level) = symbol_terminal_anchor(symbol, port.id; rotation_degrees = rotation, level_of_detail = level)
            a, b = anchor("detail"), anchor("iec_sld")
            @test (a.position.x.value, a.position.y.value, a.direction_degrees) ==
                (b.position.x.value, b.position.y.value, b.direction_degrees)
        end
    end
end
