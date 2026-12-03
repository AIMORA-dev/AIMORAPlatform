module TransactionExampleReuseTests

using Test

module FreshTransactionExample
include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))
end

module PreloadedTransactionExample
include(joinpath(@__DIR__, "..", "examples", "canonical_primitives.jl"))
const primitive_builder_method = only(methods(build_canonical_primitive_example))
include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))
end

@testset "transactional examples reuse canonical builders without method replacement" begin
    @test length(methods(FreshTransactionExample.build_canonical_primitive_example)) == 1
    @test PreloadedTransactionExample.primitive_builder_method ===
          only(methods(PreloadedTransactionExample.build_canonical_primitive_example))
    @test FreshTransactionExample.revision.id.sha256 ==
          PreloadedTransactionExample.revision.id.sha256
    original_digest = PreloadedTransactionExample.revision.id.sha256
    repeated = Base.include(
        PreloadedTransactionExample,
        joinpath(@__DIR__, "..", "examples", "transactional_project.jl"),
    )
    @test repeated.id.sha256 == original_digest
    @test PreloadedTransactionExample.primitive_builder_method ===
          only(methods(PreloadedTransactionExample.build_canonical_primitive_example))
end

end
