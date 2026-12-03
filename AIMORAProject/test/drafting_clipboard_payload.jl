using Test
using AIMORAProject

@testset "Portable drafting clipboard payload" begin
    fixture = include(joinpath(@__DIR__, "..", "examples", "transactional_project.jl"))
    provenance = fixture.project.metadata.provenance
    document = ProjectId("clipboard.document")
    view = ProjectId("clipboard.view")
    layer = DrawingLayer(ObjectIdentity(ProjectId("clipboard.layer")), document, "Drafting", provenance)
    point = DrawingCoordinate(parse_exact_decimal("0.1000000000000000000000000000000001"), parse_exact_decimal("-0"))
    entity = DrawingEntity(ObjectIdentity(ProjectId("clipboard.entity")), view, layer.identity.id,
        ProjectId("entity.line"), [point, DrawingCoordinate(parse_exact_decimal("3"), parse_exact_decimal("4"))], provenance)
    label = DrawingLabel(ObjectIdentity(ProjectId("clipboard.label")), view, layer.identity.id, point, "Portable annotation", provenance)
    clipboard = DraftingClipboard(point,
        CanonicalList{CanonicalDrawingRecord}(CanonicalDrawingRecord[entity, label]),
        CanonicalList{DrawingLayer}([layer]), CanonicalList{DrawingStyle}(DrawingStyle[]))
    payload = drafting_clipboard_payload(clipboard)
    restored = drafting_clipboard_from_payload(payload)
    @test restored.origin == clipboard.origin
    @test restored.records == clipboard.records
    @test restored.layers == clipboard.layers
    @test restored.styles == clipboard.styles
    @test drafting_clipboard_payload(restored) == payload
    @test payload["origin"]["x"]["coefficient"] isa String
    @test payload["origin"]["y"]["negative_zero"]
    for version in (0, 2, true, "1", 1.0)
        invalid = deepcopy(payload)
        invalid["version"] = version
        @test_throws Exception drafting_clipboard_from_payload(invalid)
    end
    for name in ("documents", "views", "sheets", "viewports", "blocks", "projections", "locks")
        invalid = deepcopy(payload)
        invalid["fragment"][name] = [Dict("unrelated" => true)]
        @test_throws Exception drafting_clipboard_from_payload(invalid)
    end
    for (collection, binding) in (("entities", "block_definition"), ("labels", "bound_owner"), ("labels", "bound_field"))
        invalid = deepcopy(payload)
        invalid["fragment"][collection][1][binding] = "electrical.owner"
        @test_throws Exception drafting_clipboard_from_payload(invalid)
    end
    invalid = deepcopy(payload)
    invalid["extra"] = true
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    invalid = deepcopy(payload)
    empty!(invalid["fragment"]["layers"])
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    invalid = deepcopy(payload)
    invalid["fragment"]["entities"] = fill(payload["fragment"]["entities"][1], 10_001)
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    invalid = deepcopy(payload)
    invalid["fragment"]["entities"][1]["points"] = fill(payload["fragment"]["entities"][1]["points"][1], 100_001)
    @test_throws Exception drafting_clipboard_from_payload(invalid)
    nested = Any[]
    for _ in 1:34
        nested = Any[nested]
    end
    @test_throws Exception drafting_clipboard_from_payload(nested)
    @test_throws Exception drafting_clipboard_from_payload(Dict("text" => repeat("x", 16 * 1024 * 1024 + 1)))
end
