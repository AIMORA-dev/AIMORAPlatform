# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""Transform declared bounds exactly; non-quarter turns use a conservative origin envelope."""
function transform_symbol_bounds(bounds::SymbolBounds, transform::LocalTransform;
    rotation_degrees::Union{Integer,Rational} = 0, scale::Rational = 1 // 1)
    scale > 0 || throw(ArgumentError("Symbol projection scale must be positive."))
    corners = Tuple{Rational{BigInt},Rational{BigInt}}[]
    for x in (bounds.minimum.x.value, bounds.maximum.x.value), y in (bounds.minimum.y.value, bounds.maximum.y.value)
        px, py = _quarter_turn_coordinates(x * transform.scale_x.value, y * transform.scale_y.value, transform.rotation_degrees)
        push!(corners, (px + transform.translation.x.value, py + transform.translation.y.value))
    end
    rotation = mod(rotation_degrees, 360)
    if rotation in (0, 90, 180, 270)
        rotated = [_quarter_turn_coordinates(x, y, Int(rotation)) for (x, y) in corners]
        xs = [x * scale for (x, _) in rotated]
        ys = [y * scale for (_, y) in rotated]
        return SymbolBounds(SymbolPoint(ExactCoordinate(minimum(xs)), ExactCoordinate(minimum(ys))),
            SymbolPoint(ExactCoordinate(maximum(xs)), ExactCoordinate(maximum(ys))))
    end
    # Each rotated axis is bounded by |x| + |y|, independent of angle.
    radius = maximum(abs(x) + abs(y) for (x, y) in corners) * scale
    return SymbolBounds(SymbolPoint(ExactCoordinate(-radius), ExactCoordinate(-radius)),
        SymbolPoint(ExactCoordinate(radius), ExactCoordinate(radius)))
end

"""Return a registered variant's presentation envelope without engineering mutation."""
function symbol_projection_bounds(symbol::SymbolDefinition;
    rotation_degrees::Union{Integer,Rational} = 0, scale::Rational = 1 // 1,
    state = symbol.default_state, level_of_detail = "detail")
    transform = select_variant(symbol; state, level_of_detail).transform
    return transform_symbol_bounds(symbol.bounds, transform; rotation_degrees, scale)
end
