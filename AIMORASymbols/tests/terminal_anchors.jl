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
