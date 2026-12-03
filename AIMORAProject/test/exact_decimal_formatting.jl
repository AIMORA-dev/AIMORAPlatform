using Test
using AIMORAProject

function previous_decimal_format(value::ExactDecimal)
    prefix = value.negative_zero ? "-" : ""
    return string(prefix, value.coefficient, 'e', value.exponent)
end

@testset "Exact decimal formatting preserves canonical bytes and round trips" begin
    values = [ExactDecimal(index, -2) for index in -255:255]
    append!(values, [
        ExactDecimal(0, 0; negative_zero = true),
        ExactDecimal(1, 10_000),
        ExactDecimal(-1, -10_000),
        ExactDecimal(typemin(Int), -100),
        ExactDecimal(typemax(Int), 100),
        ExactDecimal(big(10)^4095 + 1, -10_000),
        ExactDecimal(-(big(10)^4095 + 1), 10_000),
    ])
    for value in values
        @test string(value) == previous_decimal_format(value)
        @test parse_exact_decimal(string(value)) == value
    end
end

function measure_decimal_formatting(values)
    bytes = 0
    for value in values
        bytes += ncodeunits(string(value))
    end
    return bytes
end

if abspath(PROGRAM_FILE) == (@__FILE__) && "--benchmark" in ARGS
    values = [ExactDecimal(index, -2) for index in 1:255]
    for _ in 1:3
        measure_decimal_formatting(values)
    end
    allocations = sort!([@allocated measure_decimal_formatting(values) for _ in 1:20])
    times = sort!([@elapsed measure_decimal_formatting(values) for _ in 1:20])
    println("DECIMAL_FORMAT_MEASUREMENTS_COMPLETE values=255 samples=20 median_bytes=",
        (allocations[10] + allocations[11]) / 2,
        " median_ms=", 1000 * (times[10] + times[11]) / 2,
        " max_ms=", 1000 * last(times))
end
