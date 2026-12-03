module DraftingMeasurementTests
using AIMORAProject, Test
@testset "Exact drawing distance and simple polygon area" begin
    point(x,y) = DrawingCoordinate(parse_exact_decimal(x), parse_exact_decimal(y))
    distance = measure_drafting_distance(point("0", "0"), point("3", "4"))
    @test distance.delta == point("3", "4")
    @test distance.squared_distance == parse_exact_decimal("25")
    @test distance.exact_distance == parse_exact_decimal("5")
    @test measure_drafting_distance(point("0", "0"), point("0.3", "0.4")).exact_distance == parse_exact_decimal("0.5")
    @test measure_drafting_distance(point("0", "0"), point("1", "1")).exact_distance === nothing
    @test measure_drafting_distance(point("0", "0"), point("1", "1")).squared_distance == parse_exact_decimal("2")
    @test measure_drafting_distance(point("-0", "0"), point("0", "0")).exact_distance == parse_exact_decimal("0")
    @test measure_drafting_distance(point("0.1000000000000000000000000000000001", "0"), point("0.1", "0")).exact_distance == parse_exact_decimal("1e-34")
    rectangle = [point("0", "0"), point("3", "0"), point("3", "4"), point("0", "4")]
    @test measure_drafting_area(rectangle) == parse_exact_decimal("12")
    @test measure_drafting_area(reverse(rectangle)) == parse_exact_decimal("12")
    @test measure_drafting_area([rectangle; first(rectangle)]) == parse_exact_decimal("12")
    @test measure_drafting_area([point("0", "0"), point("0.1", "0"), point("0", "0.1")]) == parse_exact_decimal("0.005")
    @test_throws SemanticValidationError measure_drafting_area(rectangle[[1,3,2,4]])
    @test_throws SemanticValidationError measure_drafting_area(rectangle[1:2])
    @test_throws SemanticValidationError measure_drafting_area([rectangle; rectangle[2]])
    @test_throws SemanticValidationError measure_drafting_area([point("0", "0"), point("1", "1"), point("2", "2")])
end
end
