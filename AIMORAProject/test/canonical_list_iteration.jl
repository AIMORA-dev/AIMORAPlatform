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

@testset "canonical list uses a single concrete type across lengths with value identity" begin
    empty_list = CanonicalList(Int[])
    one_list = CanonicalList([1])
    long_list = CanonicalList(collect(1:255))
    @test isconcretetype(typeof(empty_list))
    @test typeof(empty_list) === CanonicalList{Int}
    @test typeof(one_list) === CanonicalList{Int}
    @test typeof(long_list) === CanonicalList{Int}

    a = CanonicalList([ProjectId("bus.A"), ProjectId("bus.B")])
    b = CanonicalList([ProjectId("bus.A"), ProjectId("bus.B")])
    c = CanonicalList([ProjectId("bus.A")])
    @test a === b
    @test a == b
    @test isequal(a, b)
    @test hash(a) == hash(b)
    @test a != c

    widened = CanonicalList{Any}(Any[1])
    @test one_list == widened
    @test isequal(one_list, widened)
    @test hash(one_list) == hash(widened)
end
