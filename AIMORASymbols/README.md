# AIMORASymbols

AIMORASymbols owns AIMORA's redistributable, independently authored electrical symbol sources.

The canonical format is strict open-text TOML using exact decimal coordinates and typed vector primitives. It is not SVG. One validated source compiles deterministically to retained-scene, reference-geometry, PDF-vector, and DXF-block command streams without backend-specific geometry.

The baseline `aimora` profile contains 28 searchable electrical symbols with stable IDs, semantic ports, snap and label anchors, quarter-turn metadata, styles, accessibility descriptions, state and level-of-detail variants, provenance, licence, source hashes, and canonical content hashes.

The three-phase grid supply `power.grid_supply` has one electrical port named `terminal`. The two-terminal AC source `power.source` retains separate `positive` and `negative` ports. Each port has its own snap anchor.

Run the contract from AIMORAPlatform.

```text
julia AIMORASymbols/tests/runtests.jl
```
