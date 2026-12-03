# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _drawing_measurement_decimal(value::AIMORAProject.ExactDecimal)
    digits = string(abs(value.coefficient))
    exponent = value.exponent
    sign_text = value.coefficient < 0 || (iszero(value.coefficient) && value.negative_zero) ? "-" : ""
    if exponent >= 0 && length(digits) + exponent <= 64
        return sign_text * digits * repeat("0", exponent)
    elseif exponent < 0 && -exponent <= 64 && length(digits) <= 64
        split = length(digits) + exponent
        return sign_text * (split > 0 ? digits[1:split] * "." * digits[(split + 1):end] :
            "0." * repeat("0", -split) * digits)
    end
    return string(value)
end

function _drafting_measurement_response(session, request)
    isempty(request["semantic_ids"]) || throw(ServiceError("INVALID_REQUEST", "Point measurement does not accept selected owners."))
    points = _drafting_points(request)
    operation = request["operation"]
    text = if operation == "measure.distance"
        length(points) == 2 || throw(ServiceError("INVALID_REQUEST", "Distance requires two points."))
        measured = AIMORAProject.measure_drafting_distance(points...)
        length_text = if isnothing(measured.exact_distance)
            dx = parse(Float64, string(measured.delta.x))
            dy = parse(Float64, string(measured.delta.y))
            approximate = hypot(dx, dy)
            isfinite(approximate) || throw(ServiceError("RESOURCE_TOO_LARGE", "Measurement exceeds display range."))
            string(approximate) * " (approximate; exact sqrt(" * string(measured.squared_distance) * "))"
        else
            _drawing_measurement_decimal(measured.exact_distance) * " (exact)"
        end
        "Distance: " * length_text * " drawing units\nDelta X: " * _drawing_measurement_decimal(measured.delta.x) *
            "\nDelta Y: " * _drawing_measurement_decimal(measured.delta.y)
    elseif operation == "measure.area"
        area = AIMORAProject.measure_drafting_area(points)
        "Area: " * _drawing_measurement_decimal(area) * " square drawing units (exact)"
    else
        throw(ServiceError("INVALID_REQUEST", "Unsupported drawing measurement."))
    end
    result = merge(_drafting_description(session), Dict{String,Any}(
        "status" => "accepted", "measurement_text" => text,
        "changed_owner_ids" => String[], "affected_view_ids" => String[],
        "invalidations" => String[], "issues" => Any[]))
    return _bounded_drafting_response(session, result)
end
