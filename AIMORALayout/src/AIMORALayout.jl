"""Deterministic, topology-safe layout for canonical AIMORA drawings."""
module AIMORALayout
import AIMORASymbols
import AIMORACatalogs
import SHA
export resolve_schematic_symbols
export registered_terminal_anchor

using AIMORAProject

include("layout_types.jl")
include("layout_engine.jl")
include("schematic_symbols.jl")
include("schematic_generation.jl")
export SchematicRepresentationDiagnostic, schematic_representation_diagnostics
export validate_schematic_route_coverage

export LayoutBoundary,
       LayoutFull,
       LayoutIncremental,
       LayoutInitial,
       LayoutLabelPlan,
       LayoutLabelSpec,
       LayoutLeftToRight,
       LayoutLocal,
       LayoutMode,
       LayoutNodeMetric,
       LayoutOptions,
       LayoutOrientation,
       LayoutPage,
       LayoutPlacement,
       LayoutPlan,
       LayoutRequest,
       LayoutResult,
       LayoutRoutePlan,
       LayoutTopDown,
       RepeatedBaySpec,
       layout_project,
       generate_schematic,
       schematic_component_inventory,
       plan_layout

end
