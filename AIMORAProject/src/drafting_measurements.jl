export DraftingDistanceMeasurement, measure_drafting_distance, measure_drafting_area

struct DraftingDistanceMeasurement
    delta::DrawingCoordinate
    squared_distance::ExactDecimal
    exact_distance::Union{Nothing,ExactDecimal}
end

_drafting_decimal_product(left::ExactDecimal, right::ExactDecimal) =
    ExactDecimal(left.coefficient * right.coefficient, left.exponent + right.exponent)

"""Measure exact displacement and squared distance; irrational lengths retain an exact radicand."""
function measure_drafting_distance(first::DrawingCoordinate, last::DrawingCoordinate)
    delta = _drafting_block_delta(last, first)
    squared = _drafting_coordinate_sum(_drafting_decimal_product(delta.x, delta.x),
        _drafting_decimal_product(delta.y, delta.y))
    coefficient = squared.coefficient
    exponent = squared.exponent
    if isodd(exponent)
        coefficient *= 10
        exponent -= 1
    end
    root = isqrt(coefficient)
    exact = root * root == coefficient ? ExactDecimal(root, div(exponent, 2)) : nothing
    return DraftingDistanceMeasurement(delta, squared, exact)
end

function _drafting_orientation(first, second, third)
    a = _drafting_block_delta(second, first)
    b = _drafting_block_delta(third, first)
    cross = _drafting_coordinate_sum(_drafting_decimal_product(a.x, b.y),
        _drafting_decimal_product(ExactDecimal(-a.y.coefficient, a.y.exponent), b.x))
    return sign(cross.coefficient)
end

function _drafting_point_on_segment(point, first, last)
    _drafting_orientation(first, last, point) == 0 || return false
    within(value, left, right) = min(exact_rational(left), exact_rational(right)) <= exact_rational(value) <=
        max(exact_rational(left), exact_rational(right))
    return within(point.x, first.x, last.x) && within(point.y, first.y, last.y)
end

function _drafting_segments_contact(a, b, c, d)
    first_side, second_side = _drafting_orientation(a, b, c), _drafting_orientation(a, b, d)
    third_side, fourth_side = _drafting_orientation(c, d, a), _drafting_orientation(c, d, b)
    crossing = first_side * second_side < 0 && third_side * fourth_side < 0
    touching = _drafting_point_on_segment(c, a, b) || _drafting_point_on_segment(d, a, b) ||
        _drafting_point_on_segment(a, c, d) || _drafting_point_on_segment(b, c, d)
    return crossing || touching
end

"""Measure the unsigned exact area of a simple polygon, rejecting crossings and ambiguous boundaries."""
function measure_drafting_area(input::AbstractVector{DrawingCoordinate})
    3 <= length(input) <= 1001 || _semantic_fail(:invalid_area_polygon, "area requires three to 1000 vertices plus optional closure")
    points = collect(input)
    first(points) == last(points) && pop!(points)
    3 <= length(points) <= 1000 && length(unique(points)) == length(points) ||
        _semantic_fail(:invalid_area_polygon, "area requires three to 1000 distinct vertices")
    count = length(points)
    for index in 1:count
        a, b = points[index], points[mod1(index + 1, count)]
        for other in (index + 1):count
            (other == index + 1 || (index == 1 && other == count)) && continue
            c, d = points[other], points[mod1(other + 1, count)]
            _drafting_segments_contact(a, b, c, d) && _semantic_fail(:self_intersecting_area, "area polygon must not cross, touch or overlap itself")
        end
    end
    twice_area = parse_exact_decimal("0")
    for index in 1:count
        first, last = points[index], points[mod1(index + 1, count)]
        cross = _drafting_coordinate_sum(_drafting_decimal_product(first.x, last.y),
            _drafting_decimal_product(ExactDecimal(-first.y.coefficient, first.y.exponent), last.x))
        twice_area = _drafting_coordinate_sum(twice_area, cross)
    end
    iszero(twice_area.coefficient) && _semantic_fail(:degenerate_area_polygon, "area polygon has zero area")
    return _drafting_decimal_product(ExactDecimal(abs(twice_area.coefficient), twice_area.exponent), parse_exact_decimal("0.5"))
end
