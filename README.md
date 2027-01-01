# AIMORA platform components

[![Platform CI](https://github.com/AIMORA-dev/AIMORAPlatform/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/AIMORA-dev/AIMORAPlatform/actions/workflows/ci.yml)
[Engineering manual](https://aimora-dev.github.io/AIMORAResources/) · [Package graph](package-graph.toml) · [Licenses](licensing.toml)

AIMORA uses one project model to describe equipment, connections and study scenarios. The packages here handle the work around a calculation, from importing a project to reviewing the report.

## Follow a project through the platform

1. Inspect the equipment and connections in the [project example](AIMORAProject/examples/transactional_project.jl).
2. Follow the [YAML round trip](AIMORAProject/examples/project_authoring.jl) to see how the example checks that reading a saved project preserves its data.
3. Open a [worked engineering report](https://github.com/AIMORA-dev/AIMORAResources/tree/main/examples/reporting/complete_report) to see how a study is presented.

For the calculation itself, see the [study workflow](https://aimora-dev.github.io/AIMORAResources/professional-workflow/) and [available studies](https://aimora-dev.github.io/AIMORAResources/generated/availability/).

## From input to report

```mermaid
flowchart LR
    A[Equipment data] --> B[Project model]
    C[Network files] --> D[Format checks] --> B
    B --> E[Study request]
    E --> F[Engine and available solver]
    F --> G[Results with units]
    G --> H[Engineering report]
    B --> I[Diagram data]
```

The diagram shows responsibilities across the platform. The [engine](https://github.com/AIMORA-dev/AIMORA.jl) handles study execution. Individual packages have different levels of implementation.

| Component | Scope and entry point |
| --- | --- |
| [Project](AIMORAProject/) | Equipment identities, connections, scenario changes and validation. Start with [project authoring](AIMORAProject/examples/project_authoring.jl). |
| [Formats](AIMORAFormats/) | Read structured engineering files and identify invalid fields. |
| [Reporting](AIMORAReporting/) | Bind results to tables, figures and review records. See a [worked report](https://github.com/AIMORA-dev/AIMORAResources/tree/main/examples/reporting/complete_report). |
| [Layout](AIMORALayout/) | Reserved interface for placing equipment and routing diagram connections. |
| [Service](AIMORAService/) | Reserved interface for communication with external clients. |
| [Visuals](AIMORAVisuals/) | Reserved interface for presentation and export. |
| [Symbols](AIMORASymbols/) | Symbol metadata, profile definitions and artwork permissions. |

## Development

Run `julia test/runtests.jl` from this directory to check repository structure. Use each package’s `Pkg.test()` for local behavior and `julia AIMORASymbols/tests/runtests.jl` for the symbol library.

<details>
<summary>Package identifiers and migration history</summary>

| Path | Package or library | Stable identity |
| --- | --- | --- |
| `AIMORAProject` | `AIMORAProject` | `6e87310f-3ba6-4e69-9b4a-8a1fcbcc0c12` |
| `AIMORAFormats` | `AIMORAFormats` | `55f26d86-12d8-41b3-b163-188390d0187e` |
| `AIMORALayout` | `AIMORALayout` | `6f047e7d-bf2a-40ac-a20c-c55cfda68ba0` |
| `AIMORAService` | `AIMORAService` | `54bbdfc6-6134-4d5a-90dd-4d1a26642ec2` |
| `AIMORAVisuals` | `AIMORAVisuals` | `60d64674-9081-4077-878f-44c1107ce075` |
| `AIMORAReporting` | `AIMORAReporting` | `79e9649d-112a-4870-83df-912117092548` |
| `AIMORASymbols` | `aimora-public-symbols` | content library `0.1.0`; no Julia package UUID |

[Migration history](history-map.toml) records the source revisions from before consolidation. Individual packages retain their identifiers and license terms.

</details>

[Licensing by path](licensing.toml) · [Release notes](CHANGELOG.md) · [Citation](CITATION.cff)

## Using AI tools

AI tools and agents may help you learn AIMORA, run studies and build noncommercial projects. Commercial use, including commercial AI training, needs written permission. Keep license and attribution notices, and do not use AI to bypass activation or obtain the private solver. See the [AI use policy](https://github.com/AIMORA-dev/.github/blob/main/AI-USE.md).
