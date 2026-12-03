# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAProject, SHA, Test

@testset "semantic digest byte buffer preserves exact published hash encoding" begin
    for domain in ("resolved", "physics", "view"), signature in
        ("", "ASCII canonical fixture", "Unicode \u03a9 \u0645", repeat("canonical-field|", 8192))
        original = bytes2hex(SHA.sha256(domain * "\n" * signature))
        @test AIMORAProject._semantic_digest(domain, signature).sha256 == original
    end
end
