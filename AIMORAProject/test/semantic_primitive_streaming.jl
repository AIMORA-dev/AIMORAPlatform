module SemanticPrimitiveEncodingTests
using Test
using AIMORAProject

include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))

function reference_primitive_writer(buffer, project, value, layer)
    return invoke(AIMORAProject._write_semantic_signature,
        Tuple{IOBuffer,CanonicalProject,Any,AIMORAProject.SemanticHashLayer},
        buffer, project, value, layer)
end

function primitive_bytes(project, value, layer, writer)
    buffer = IOBuffer()
    writer(buffer, project, value, layer)
    return String(take!(buffer))
end

@testset "Direct semantic primitive writers preserve every hash layer's exact bytes" begin
    decimals = [ExactDecimal(index, -2) for index in -255:255]
    append!(decimals, [ExactDecimal(0, 0; negative_zero = true),
        ExactDecimal(1, 10_000), ExactDecimal(-1, -10_000),
        ExactDecimal(big(10)^4095 + 1, 0)])
    strings = ["", "label", "a,b={c}", "line\nnext", "\0", "\u03a9", "\U0001f600",
        repeat("long label ", 100), SubString("prefix-label", 8)]
    ids = [ProjectId("drawing.entity.item$index") for index in 1:255]
    coordinates = [DrawingCoordinate(value, ExactDecimal(-3, -2)) for value in decimals]
    rationals = [ExactRational(index, 3) for index in -255:255]
    append!(rationals, [ExactRational(0, 1; negative_zero = true),
        ExactRational(big(10)^100 + 1, big(10)^100 + 3)])
    wrappers = [UnitId("V"), UnitId("ohm"), NamespaceId("aimora"),
        ContentDigest(repeat("a", 64)), ContentDigest(repeat("f", 64))]
    values = vcat(decimals, strings, ids, coordinates, rationals, wrappers)
    for layer in instances(AIMORAProject.SemanticHashLayer), value in values
        @test primitive_bytes(project, value, layer, AIMORAProject._write_semantic_signature) ==
            primitive_bytes(project, value, layer, reference_primitive_writer)
    end
end

function measure_primitive_encoding(project, values, writer)
    buffer = IOBuffer()
    for value in values
        writer(buffer, project, value, AIMORAProject.HashResolvedProject)
    end
    return position(buffer)
end

if abspath(PROGRAM_FILE) == (@__FILE__) && "--benchmark" in ARGS
    values = vcat([ExactDecimal(index, -2) for index in 1:255],
        [ProjectId("drawing.entity.item$index") for index in 1:255],
        [DrawingCoordinate(ExactDecimal(index, -2), ExactDecimal(-3, -2)) for index in 1:255],
        [ExactRational(index, 3) for index in 1:255])
    for (name, writer) in (("reference", reference_primitive_writer),
        ("direct", AIMORAProject._write_semantic_signature))
        for _ in 1:3
            measure_primitive_encoding(project, values, writer)
        end
        allocations = sort!([@allocated measure_primitive_encoding(project, values, writer)
                            for _ in 1:20])
        times = sort!([@elapsed measure_primitive_encoding(project, values, writer) for _ in 1:20])
        println("SEMANTIC_PRIMITIVE_MEASUREMENT writer=", name,
            " values=", length(values), " samples=20 median_bytes=", (allocations[10] + allocations[11]) / 2,
            " median_ms=", 1000 * (times[10] + times[11]) / 2)
    end
    println("SEMANTIC_PRIMITIVE_MEASUREMENTS_COMPLETE")
end
end
