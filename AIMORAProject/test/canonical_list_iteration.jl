# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAProject, Test

@testset "canonical list iteration retains tuple state bounds and snapshot ownership" begin
    for values in (Int[], [7], collect(1:255))
        source = copy(values)
        list = CanonicalList(source)
        expected = Tuple(values)
        @test collect(list) == values
        @test iterate(list) == iterate(expected)
        for state in 1:(length(values) + 2)
            @test iterate(list, state) == iterate(expected, state)
        end
        @test iterate(list, typemax(Int)) == nothing
        @test_throws BoundsError iterate(list, 0)
        @test_throws BoundsError list[0]
        @test_throws BoundsError list[length(values) + 1]
        @test length(list) == length(expected)
        empty!(source)
        @test collect(list) == values
    end
end
