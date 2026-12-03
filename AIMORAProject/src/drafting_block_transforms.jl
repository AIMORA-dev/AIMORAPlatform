export plan_drafting_block_transform

struct DraftingBlockTransform
    origin::DrawingCoordinate
    horizontal::DrawingCoordinate
    vertical::DrawingCoordinate
end

function _expanded_block_text_style(project::CanonicalProject, record::DrawingLabel,
    transform::DraftingBlockTransform, styles::Vector{DrawingStyle},
    cache::Dict{Tuple{Union{Nothing,ProjectId},ExactDecimal},ProjectId}, prefix::ProjectId)
    squared(vector) = _drafting_coordinate_sum(_block_product(vector.x, vector.x),
        _block_product(vector.y, vector.y))
    horizontal = squared(transform.horizontal)
    vertical = squared(transform.vertical)
    horizontal == vertical || _semantic_fail(:unsupported_block_text_transform,
        "block text requires uniform axis scaling; glyph distortion is not supported")
    vertical == parse_exact_decimal("1") && return record.style
    -4096 <= vertical.exponent <= 4096 && vertical.coefficient > 0 ||
        _semantic_fail(:unsupported_block_text_transform, "block text scale exceeds its range")
    factor = setprecision(BigFloat, 256) do
        parse_exact_decimal(string(sqrt(BigFloat(vertical.coefficient) *
            BigFloat(10)^vertical.exponent)))
    end
    return get!(cache, (record.style, factor)) do
        original = isnothing(record.style) ? nothing : drawing_record(project.drawings, record.style)
        isnothing(original) || original isa DrawingStyle ||
            _semantic_fail(:invalid_block_text_style, "block text style is missing")
        properties = isnothing(original) ? DrawingStyleProperty[] : collect(original.properties)
        size_name = ProjectId("property.font_point_size")
        position = findfirst(property -> property.name == size_name, properties)
        size = isnothing(position) ? parse_exact_decimal("10") : properties[position].value
        size isa ExactDecimal || _semantic_fail(:invalid_block_text_style,
            "block font size must be an exact decimal in points")
        scaled_size = _block_product(size, factor)
        rational = exact_rational(scaled_size)
        scaled_size.coefficient > 0 && rational.numerator <= 1000 * rational.denominator ||
            _semantic_fail(:unsupported_block_text_transform,
                "transformed block font size must be positive and at most 1000 points")
        filter!(property -> property.name != size_name, properties)
        push!(properties, DrawingStyleProperty(size_name, scaled_size))
        container = drawing_record(project.drawings, record.view)
        container isa Union{DrawingView,DrawingBlockDefinition} ||
            _semantic_fail(:invalid_block_text_style, "block text must belong to a drawing document")
        serial = length(styles) + 1
        id = ProjectId(prefix.value * ".style" * string(serial))
        while any(style -> style.identity.id == id, project.drawings.styles) ||
            any(style -> style.identity.id == id, styles)
            serial += 1
            id = ProjectId(prefix.value * ".style" * string(serial))
        end
        provenance = isnothing(original) ? record.provenance : original.provenance
        candidate = DrawingStyle(ObjectIdentity(id), container.document, "Transformed block text",
            DrawingTextStyle, properties, provenance)
        matching = findfirst(style -> style.document == candidate.document &&
            style.kind == candidate.kind && style.properties == candidate.properties,
            project.drawings.styles)
        if !isnothing(matching)
            return project.drawings.styles[matching].identity.id
        end
        push!(styles, candidate)
        return candidate.identity.id
    end
end

_block_product(left::ExactDecimal, right::ExactDecimal) =
    ExactDecimal(left.coefficient * right.coefficient, left.exponent + right.exponent)
_block_negative(value::ExactDecimal) = ExactDecimal(-value.coefficient, value.exponent)

function _drafting_rotation_coefficients(degrees::ExactDecimal)
    -4096 <= degrees.exponent <= 4096 || _semantic_fail(
        :invalid_rotation_angle, "rotation angle exponent exceeds the supported range")
    return setprecision(BigFloat, 256) do
        angle = BigFloat(degrees.coefficient) * BigFloat(10)^degrees.exponent
        abs(angle) <= BigFloat(1_000_000_000) || _semantic_fail(
            :invalid_rotation_angle, "rotation angle exceeds one billion degrees")
        normalized = mod(angle, BigFloat(360))
        if normalized == 0
            return (parse_exact_decimal("1"), parse_exact_decimal("0"))
        elseif normalized == 90
            return (parse_exact_decimal("0"), parse_exact_decimal("1"))
        elseif normalized == 180
            return (parse_exact_decimal("-1"), parse_exact_decimal("0"))
        elseif normalized == 270
            return (parse_exact_decimal("0"), parse_exact_decimal("-1"))
        end
        radians = normalized * BigFloat(pi) / BigFloat(180)
        cosine = parse_exact_decimal(string(cos(radians)))
        sine = parse_exact_decimal(string(sin(radians)))
        return (cosine, sine)
    end
end

function _block_vector(transform::DraftingBlockTransform, point::DrawingCoordinate)
    return DrawingCoordinate(
        _drafting_coordinate_sum(_block_product(transform.horizontal.x, point.x), _block_product(transform.vertical.x, point.y)),
        _drafting_coordinate_sum(_block_product(transform.horizontal.y, point.x), _block_product(transform.vertical.y, point.y)))
end

_block_point(transform::DraftingBlockTransform, point::DrawingCoordinate) =
    _translated_drafting_point(transform.origin, _block_vector(transform, point))

function _block_identity_transform()
    zero, one = parse_exact_decimal("0"), parse_exact_decimal("1")
    return DraftingBlockTransform(DrawingCoordinate(zero, zero), DrawingCoordinate(one, zero), DrawingCoordinate(zero, one))
end

function _block_instance_transform(instance::DrawingEntity)
    length(instance.points) in (1, 3) || _semantic_fail(:invalid_block_transform, "block placement requires an insertion point or three orthogonal frame points")
    identity = _block_identity_transform()
    origin = first(instance.points)
    length(instance.points) == 1 && return DraftingBlockTransform(origin, identity.horizontal, identity.vertical)
    horizontal = _drafting_block_delta(instance.points[2], origin)
    vertical = _drafting_block_delta(instance.points[3], origin)
    horizontal_nonzero = !iszero(horizontal.x.coefficient) || !iszero(horizontal.y.coefficient)
    vertical_nonzero = !iszero(vertical.x.coefficient) || !iszero(vertical.y.coefficient)
    dot = _drafting_coordinate_sum(_block_product(horizontal.x, vertical.x),
        _block_product(horizontal.y, vertical.y))
    determinant = _drafting_coordinate_sum(_block_product(horizontal.x, vertical.y),
        _block_negative(_block_product(horizontal.y, vertical.x)))
    horizontal_nonzero && vertical_nonzero && iszero(dot.coefficient) && !iszero(determinant.coefficient) ||
        _semantic_fail(:unsupported_block_transform, "block frame must have nonzero perpendicular axes")
    return DraftingBlockTransform(origin, horizontal, vertical)
end

function _compose_block_transform(parent::DraftingBlockTransform, child::DraftingBlockTransform)
    return DraftingBlockTransform(_block_point(parent, child.origin),
        _block_vector(parent, child.horizontal), _block_vector(parent, child.vertical))
end

function _block_frame_points(transform::DraftingBlockTransform)
    return [transform.origin, _translated_drafting_point(transform.origin, transform.horizontal),
        _translated_drafting_point(transform.origin, transform.vertical)]
end

"""Transform block placements about a pivot, preserving shared definitions and exact member geometry."""
function plan_drafting_block_transform(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, pivot::DrawingCoordinate;
    quarter_turns::Int = 0, scale::ExactDecimal = parse_exact_decimal("1"),
    scale_x::Union{Nothing,ExactDecimal} = nothing, scale_y::Union{Nothing,ExactDecimal} = nothing,
    rotation_degrees::ExactDecimal = parse_exact_decimal("0"), mirror::Symbol = :none)
    0 < length(selection) <= 100_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_block_selection, "select distinct block instances")
    horizontal_scale = isnothing(scale_x) ? scale : scale_x
    vertical_scale = isnothing(scale_y) ? scale : scale_y
    horizontal_scale.coefficient > 0 && vertical_scale.coefficient > 0 ||
        _semantic_fail(:invalid_drafting_scale, "block axis scales must be positive")
    mirror in (:none, :horizontal, :vertical) || _semantic_fail(:invalid_block_mirror, "choose horizontal or vertical reflection")
    turns = mod(quarter_turns, 4)
    cosine, sine = _drafting_rotation_coefficients(rotation_degrees)
    turns != 0 || horizontal_scale != parse_exact_decimal("1") ||
        vertical_scale != parse_exact_decimal("1") || mirror != :none ||
        cosine != parse_exact_decimal("1") || !iszero(sine.coefficient) ||
        _semantic_fail(:unchanged_block_transform, "block transform has no effect")
    function vector(point)
        x = _block_product(point.x, horizontal_scale)
        y = _block_product(point.y, vertical_scale)
        mirror == :vertical && (x = _block_negative(x))
        mirror == :horizontal && (y = _block_negative(y))
        rotated_x = _drafting_coordinate_sum(_block_product(x, cosine),
            _block_negative(_block_product(y, sine)))
        rotated_y = _drafting_coordinate_sum(_block_product(x, sine), _block_product(y, cosine))
        x, y = rotated_x, rotated_y
        for _ in 1:turns
            x, y = _block_negative(y), x
        end
        return DrawingCoordinate(x,y)
    end
    replacements = DrawingEntity[]
    for id in sort!(collect(selection); by = id -> id.value)
        instance = drawing_record(project.drawings, id)
        instance isa DrawingEntity && instance.container == view_id && !isnothing(instance.block_definition) ||
            _semantic_fail(:invalid_block_selection, "select block instances in the active view")
        placement = _block_instance_transform(instance)
        transformed = DraftingBlockTransform(_translated_drafting_point(pivot,
            vector(_drafting_block_delta(placement.origin, pivot))), vector(placement.horizontal), vector(placement.vertical))
        replacement = DrawingEntity(instance.identity, instance.container, instance.layer, instance.kind,
            _block_frame_points(transformed), instance.provenance; style = instance.style,
            block_definition = instance.block_definition)
        expand_drafting_block(project, replacement)
        push!(replacements, replacement)
    end
    return plan_drafting_edit(project, action; replacements)
end
