# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""Resolve explicit canonical catalogue bindings; never infer device or terminal semantics."""
function resolve_schematic_symbols(project::CanonicalProject)
    selected = Pair{ProjectId,AIMORASymbols.SymbolDefinition}[]
    diagnostics = SchematicRepresentationDiagnostic[]
    assets = sort!(collect(project.asset_library.assets); by = asset -> asset.identity.id.value)
    electrical_nodes = [node for node in project.graphs.nodes
        if node.domain in (electrical_ac_domain(), electrical_dc_domain())]
    has_catalogue = any(asset -> !isnothing(asset.catalog), assets)
    has_catalogue || !isempty(electrical_nodes) || return (; symbols = selected, diagnostics)
    library = AIMORASymbols.load_library(pkgdir(AIMORASymbols))
    node_symbol = get(library.symbols, AIMORASymbols.ELECTRICAL_GRAPH_NODE_SYMBOL, nothing)
    if !isnothing(node_symbol)
        append!(selected, (node.identity.id => node_symbol for node in electrical_nodes))
    end
    has_catalogue || return (; symbols = selected, diagnostics)
    catalogue_path = joinpath(pkgdir(AIMORACatalogs), "equipment", "system.toml")
    catalogue_hash = bytes2hex(SHA.sha256(read(catalogue_path)))
    entries = Dict(entry.catalogue_id => entry for entry in AIMORACatalogs.equipment_terminal_inventory())
    for asset in assets
        binding = asset.catalog
        isnothing(binding) && continue
        target = binding.catalog.target
        code = :unsupported_catalogue_reference
        reason = "Registered schematic symbols require an explicit global catalogue reference."
        symbol = nothing
        if target isa GlobalReferenceTarget
            if binding.version != v"1.0.0" || !endswith(target.id.uri, "@" * string(binding.version))
                code = :unsupported_catalogue_version
                reason = "The catalogue reference/version is not the supported immutable version 1.0.0."
            elseif binding.content_hash.sha256 != catalogue_hash
                code = :catalogue_content_mismatch
                reason = "The canonical catalogue digest does not match the installed catalogue."
            else
                entry = get(entries, target.id.uri, nothing)
                if isnothing(entry)
                    code = :missing_catalogue_entry
                    reason = "The installed catalogue has no entry for $(target.id.uri)."
                else
                    symbol = get(library.symbols, entry.symbol_id, nothing)
                    code = :missing_registered_symbol
                    reason = "The registered symbol $(entry.symbol_id) is unavailable."
                end
            end
        end
        if isnothing(symbol)
            model_type = string(asset.asset_type.namespace, ":", asset.asset_type.name, "@", asset.asset_type.version)
            push!(diagnostics, SchematicRepresentationDiagnostic(asset.identity.id, model_type, code, reason))
        else
            push!(selected, asset.identity.id => symbol)
        end
    end
    return (; symbols = selected, diagnostics)
end

function _layout_decimal_ratio(value::ExactDecimal)
    return value.exponent >= 0 ? (value.coefficient * big(10)^value.exponent) // big(1) :
        value.coefficient // big(10)^(-value.exponent)
end

function _registered_symbol_layout_request(request::LayoutRequest, symbols; project = nothing)
    metrics = Dict{ProjectId,LayoutNodeMetric}(metric.semantic_owner => metric for metric in request.node_metrics)
    projections = Dict{ProjectId,Vector{DrawingProjection}}()
    if !isnothing(project)
        owners = Dict(item.identity.id => item.semantic_owner for item in project.graphs.view_projections)
        for projection in project.drawings.projections
            projection.view == request.view || continue
            owner = get(owners, projection.semantic_projection, nothing)
            isnothing(owner) && throw(ArgumentError("Drawing projection has no canonical semantic owner."))
            push!(get!(projections, owner, DrawingProjection[]), projection)
        end
    end
    for (owner, symbol) in symbols
        haskey(metrics, owner) && continue
        existing = get(projections, owner, DrawingProjection[])
        envelopes = isempty(existing) ? [AIMORASymbols.symbol_projection_bounds(symbol)] :
            [AIMORASymbols.symbol_projection_bounds(symbol;
                rotation_degrees = _layout_decimal_ratio(projection.rotation_degrees),
                scale = _layout_decimal_ratio(projection.scale)) for projection in existing]
        # Metrics are centered on the projection origin, not the bounds center.
        width = max(1, maximum(ceil(Int, 2 * max(abs(bounds.minimum.x.value), abs(bounds.maximum.x.value))) for bounds in envelopes))
        height = max(1, maximum(ceil(Int, 2 * max(abs(bounds.minimum.y.value), abs(bounds.maximum.y.value))) for bounds in envelopes))
        metrics[owner] = LayoutNodeMetric(owner, width, height)
    end
    return LayoutRequest(request.view, request.layer, request.provenance; mode = request.mode,
        focus = request.focus, manual_records = request.manual_records,
        node_metrics = LayoutNodeMetric[metric for metric in values(metrics)], terminal_anchors = request.terminal_anchors,
        terminal_bindings = request.terminal_bindings,
        labels = request.labels, repeated_bays = request.repeated_bays, rank_hints = request.rank_hints,
        origin_x = request.origin_x, origin_y = request.origin_y, options = request.options)
end
