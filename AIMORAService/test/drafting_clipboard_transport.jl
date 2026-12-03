# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using Test
using AIMORAService
using AIMORAProject

@testset "Bounded portable clipboard JSON transport" begin
    fixture = include(joinpath(@__DIR__, "..", "..", "AIMORAProject", "examples", "transactional_project.jl"))
    provenance = fixture.project.metadata.provenance
    document = ProjectId("clipboard.document")
    view = ProjectId("clipboard.view")
    layer = DrawingLayer(ObjectIdentity(ProjectId("clipboard.layer")), document, "Drafting", provenance)
    point = DrawingCoordinate(parse_exact_decimal("0.1000000000000000000000000000000001"), parse_exact_decimal("-0"))
    label = DrawingLabel(ObjectIdentity(ProjectId("clipboard.label")), view, layer.identity.id,
        point, "Quoted \"text\", backslash \\, brackets [{ and closing ]}", provenance)
    clipboard = DraftingClipboard(point,
        CanonicalList{CanonicalDrawingRecord}(CanonicalDrawingRecord[label]),
        CanonicalList{DrawingLayer}([layer]), CanonicalList{DrawingStyle}(DrawingStyle[]))
    encoded = AIMORAService._encode_drafting_clipboard_json(clipboard)
    restored = AIMORAService._decode_drafting_clipboard_json(encoded)
    @test restored.origin == clipboard.origin
    @test restored.records == clipboard.records
    @test restored.layers == clipboard.layers
    @test restored.styles == clipboard.styles
    @test drafting_clipboard_payload(restored) == drafting_clipboard_payload(clipboard)
    @test AIMORAService._decode_drafting_clipboard_json(encoded; max_bytes = ncodeunits(encoded)).records == clipboard.records
    @test_throws ArgumentError AIMORAService._decode_drafting_clipboard_json(encoded; max_bytes = ncodeunits(encoded) - 1)
    @test_throws ArgumentError AIMORAService._encode_drafting_clipboard_json(clipboard; max_bytes = 1)
    for limit in (0, -1, 16 * 1024 * 1024 + 1)
        @test_throws ArgumentError AIMORAService._decode_drafting_clipboard_json(encoded; max_bytes = limit)
    end
    for malformed in ("", "{", "}", "{\"text\":\"unfinished", repeat("[", 33) * repeat("]", 33), "{}", "[]", "null")
        @test_throws Exception AIMORAService._decode_drafting_clipboard_json(malformed)
    end
    @test_throws ArgumentError AIMORAService._decode_drafting_clipboard_json(repeat(" ", 1_048_577))
end
