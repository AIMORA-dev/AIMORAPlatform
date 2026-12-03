using Test
using Dates
using UUIDs
using AIMORAProject

struct SignatureFixture
    name::String
    values::Tuple
end

function reference_signature(value)
    value === nothing && return "nothing"
    value isa Bool && return value ? "bool:true" : "bool:false"
    value isa Enum && return "enum:" * string(nameof(typeof(value))) * ":" * string(Integer(value))
    value isa Symbol && return AIMORAProject._signature_atom("symbol", String(value))
    value isa AbstractString && return AIMORAProject._signature_atom("string", String(value))
    value isa Integer && return "integer:" * string(value)
    value isa Rational && return "rational:" * string(numerator(value)) * "/" * string(denominator(value))
    value isa DateTime && return "datetime:" * Dates.format(value, dateformat"yyyy-mm-ddTHH:MM:SS.sss")
    value isa VersionNumber && return "version:" * string(value)
    value isa UUID && return "uuid:" * string(value)
    value isa AIMORAProject.CanonicalList && return "list:[" * join(reference_signature.(collect(value)), ",") * "]"
    value isa Tuple && return "tuple:(" * join(reference_signature.(value), ",") * ")"
    parts = [String(name) * "=" * reference_signature(getfield(value, name)) for name in fieldnames(typeof(value))]
    return "struct:" * string(nameof(typeof(value))) * "{" * join(parts, ",") * "}"
end

@testset "Scenario signature construction preserves exact canonical bytes" begin
    values = Any[nothing, true, false, :phase_a, "", "a,:={}\n", "\u03bb\u00e9", -17,
        big(10)^40, 3//7, DateTime(2026, 10, 8, 1, 2, 3, 4), v"1.2.3",
        UUID("00000000-0000-0000-0000-000000000001"), (), (1, "x", (false,)),
        AIMORAProject.CanonicalList{String}(String[]),
        AIMORAProject.CanonicalList{String}(["item.$index" for index in 1:255]),
        SignatureFixture("device", (1, "label", (true, 2//3)))]
    for value in values
        @test AIMORAProject._scenario_value_signature(value) == reference_signature(value)
    end
end
