# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
struct SymbolTerminalAnchor
    symbol_id::String
    port_id::String
    position::SymbolPoint
    direction_degrees::Int
    canonical_hash::String
end

function _quarter_turn_coordinates(x, y, degrees::Integer)
    rotation = mod(degrees, 360)
    rotation == 0 && return x, y
    rotation == 90 && return -y, x
    rotation == 180 && return -x, -y
    rotation == 270 && return y, -x
    throw(ArgumentError("Registered terminal geometry requires a supported quarter-turn rotation."))
end

"""Resolve a declared visual terminal exactly; this does not establish electrical compatibility."""
function symbol_terminal_anchor(symbol::SymbolDefinition, port_id::AbstractString;
    rotation_degrees::Integer = 0, scale::Rational = 1 // 1,
    state = symbol.default_state, level_of_detail = "detail")
    rotation = mod(rotation_degrees, 360)
    rotation in symbol.rotations || throw(ArgumentError("Symbol $(symbol.id) does not admit rotation $rotation."))
    scale > 0 || throw(ArgumentError("Symbol terminal scale must be positive."))
    ports = filter(port -> port.id == port_id, symbol.ports)
    length(ports) == 1 || throw(ArgumentError("Symbol $(symbol.id) has no unique terminal $port_id."))
    port = only(ports)
    transform = select_variant(symbol; state, level_of_detail).transform
    x, y = _quarter_turn_coordinates(port.position.x.value * transform.scale_x.value,
        port.position.y.value * transform.scale_y.value, transform.rotation_degrees)
    x += transform.translation.x.value
    y += transform.translation.y.value
    x, y = _quarter_turn_coordinates(x, y, rotation)
    normal_x, normal_y = _quarter_turn_coordinates(big(1) // big(1), big(0) // big(1), port.direction_degrees)
    normal_x *= transform.scale_x.value
    normal_y *= transform.scale_y.value
    normal_x, normal_y = _quarter_turn_coordinates(normal_x, normal_y, transform.rotation_degrees)
    normal_x, normal_y = _quarter_turn_coordinates(normal_x, normal_y, rotation)
    direction = normal_x > 0 ? 0 : normal_x < 0 ? 180 : normal_y > 0 ? 90 : normal_y < 0 ? 270 :
        throw(ArgumentError("Symbol $(symbol.id) has a degenerate terminal transform."))
    return SymbolTerminalAnchor(symbol.id, port.id,
        SymbolPoint(ExactCoordinate(x * scale), ExactCoordinate(y * scale)), direction, symbol.canonical_hash)
end
