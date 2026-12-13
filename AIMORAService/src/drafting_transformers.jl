# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _TRANSFORMER_MODELS = AIMORACatalogs.equipment_model_definitions()
const _TRANSFORMER_SIGNATURES = Dict(id => bytes2hex(SHA.sha256(AIMORACatalogs.equipment_model_signature(m)))
    for (id,m) in _TRANSFORMER_MODELS)
const _TWO_WINDING = "transformer.two_winding"
const _TRANSFORMER_TYPES = (_authoring_type("equipment.transformer.two_winding"),
    _authoring_type("asset.ac_two_winding"))
_transformer_error(reason) = throw(ServiceError("SEMANTIC_EDIT_REJECTED", reason))

function _transformer_model(asset)
    asset.asset_type in _TRANSFORMER_TYPES || return nothing
    index = findfirst(p -> string(p.path) == "model.id", asset.common)
    id = isnothing(index) ? _TWO_WINDING : asset.common[index].value
    haskey(_TRANSFORMER_MODELS, id) || _transformer_error("Unknown transformer model. Check the catalogue version.")
    model = _TRANSFORMER_MODELS[id]
    version = findfirst(p -> string(p.path) == "model.version", asset.common)
    if !isnothing(index) || !isnothing(version)
        !isnothing(index) && !isnothing(version) && asset.common[version].value == model["version"] ||
            _transformer_error("Transformer model ID and version must match the installed catalogue.")
    end
    return model
end

function _transformer_association_issue(common, model)
    allunique(string(item.path) for item in common) || return "Resolve duplicate transformer property paths."
    associations = [item for item in common if startswith(string(item.path), "terminal.")]
    # Pre-catalogue drawings have neither a model binding nor winding metadata.
    isempty(associations) && !any(p -> startswith(string(p.path), "model."), common) &&
        return nothing
    expected = [item for item in _transformer_properties(model, _AUTHORING_PROVENANCE)
        if startswith(string(item.path), "terminal.")]
    for item in expected
        matches = filter(actual -> actual.path == item.path, associations)
        isempty(matches) && return "Restore missing $(string(item.path)) from verified winding data before editing."
        length(matches) == 1 || return "Resolve duplicate $(string(item.path)) before editing."
        value = only(matches).value
        typeof(value) == typeof(item.value) && value == item.value ||
            return "Resolve conflicting $(string(item.path)) against the saved model before editing."
    end
    length(associations) == length(expected) || return "Resolve unexpected winding metadata before editing."
    fingerprints = [p.value for p in common if string(p.path) == "model.definition_sha256"]
    length(fingerprints) == 1 && only(fingerprints) == _TRANSFORMER_SIGNATURES[model["id"]] ||
        return "Resolve missing or mismatched model.definition_sha256 against the versioned catalogue."
    return nothing
end

function _check_transformer_associations(common, model)
    issue = _transformer_association_issue(common, model)
    isnothing(issue) || _transformer_error(issue)
end

function _transformer_nameplate(asset)
    values = Dict(string(item.path) => item.value.quantity for item in asset.common
        if item.value isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity})
    voltages = String[]
    ratings = String[]
    for role in ("primary", "secondary", "tertiary")
        v = get(values, "nameplate.$role.voltage", nothing)
        s = get(values, "nameplate.$role.rating", nothing)
        isnothing(v) || push!(voltages, _engineering_decimal_text(v.value))
        isnothing(s) || push!(ratings, _engineering_decimal_text(s.value; shift = 3))
    end
    return join(filter(!isempty, [isempty(voltages) ? "" : join(voltages, " / ") * " kV",
        isempty(ratings) ? "" : join(unique(ratings), " / ") * " kVA"]), "   ")
end

function _transformer_properties(model, source)
    p = AIMORAProject
    props = p.AssetProperty[p.AssetProperty(p.FieldPath("model.$key"), model[key], source)
        for key in ("id", "version")]
    push!(props, p.AssetProperty(p.FieldPath("model.definition_sha256"), _TRANSFORMER_SIGNATURES[model["id"]], source))
    for pin in model["ports"]
        role = pin["role"]
        for (field, value) in (("phases", join(pin["phases"])), ("sequence", pin["sequence"]),
                ("end_number", pin["end_number"]))
            push!(props, p.AssetProperty(p.FieldPath("terminal.$role.$field"), value, source))
        end
    end
    return props
end

function _transformer_parameter(field, text, source)
    p = AIMORAProject
    path = p.FieldPath("nameplate." * field["field"])
    if haskey(field, "choices")
        text in field["choices"] || _transformer_error("Choose a listed value for $(field["label"]).")
        return p.AssetProperty(path, text, source)
    end
    if get(field, "kind", "") == "clock"
        value = tryparse(Int, text)
        !isnothing(value) && 0 <= value <= 11 || _transformer_error("Enter a clock number from 0 to 11.")
        return p.AssetProperty(path, value, source)
    end
    if get(field, "kind", "") == "end_number"
        value = tryparse(Int, text)
        !isnothing(value) && 1 <= value <= 3 || _transformer_error("Enter a positive CIM end number from 1 to 3.")
        return p.AssetProperty(path, value, source)
    end
    if get(field, "kind", "") == "position"
        value = tryparse(Int, text)
        isnothing(value) && _transformer_error("Enter an integer tap position.")
        return p.AssetProperty(path, value, source)
    end
    alternate = get(field, "alternate_unit", "")
    convert = !isempty(alternate) && endswith(text, alternate)
    exact = p.parse_exact_decimal(convert ? strip(chop(text; tail = length(alternate))) : text)
    if convert
        shift = alternate == "kA" ? 3 : alternate == "%" ? -2 : _transformer_error("Unsupported unit.")
        exact = p.ExactDecimal(exact.coefficient, exact.exponent + shift)
    end
    haskey(field, "minimum_exclusive") && exact.coefficient <= 0 &&
        _transformer_error(field["label"] * " must be positive.")
    return p.AssetProperty(path, p.PhysicalValue(p.ScalarQuantity(exact,
        p.UnitId(field["unit"]), p.OrientationScalar), source), source)
end

function _loading_combinations!(desired, rows, field, source)
    p = AIMORAProject
    rows isa AbstractVector && length(rows) <= _DraftingInspection.MAXIMUM_TABLE_ROWS ||
        _transformer_error("Use a bounded table of winding loads.")
    filter!(kv -> !startswith(first(kv), "nameplate.loading."), desired)
    seen = Set{String}()
    for (i, row) in enumerate(rows)
        row isa AbstractDict && Set(keys(row)) == Set(["row_id"; field["columns"]]) &&
            all(v -> v isa AbstractString, values(row)) ||
            _transformer_error("Enter one MVA value per winding in each loading combination.")
        id = row["row_id"]
        _DraftingInspection._valid_identifier(id) && !(id in seen) ||
            _transformer_error("Loading combinations require unique row IDs.")
        push!(seen, id)
        all(k -> isempty(strip(row[k])), field["columns"]) && continue
        prefix = "nameplate.loading.row" * lpad(string(i), 5, '0') * "."
        key = prefix * "row_id"
        desired[key] = p.AssetProperty(p.FieldPath(key), id, source)
        for column in field["columns"]
            input = strip(row[column])
            isempty(input) && _transformer_error("Supply all winding loads or clear the whole row.")
            value = p.parse_exact_decimal(input)
            value.coefficient >= field["minimum"] || _transformer_error("Winding MVA cannot be negative.")
            key = prefix * column
            desired[key] = p.AssetProperty(p.FieldPath(key), p.PhysicalValue(
                p.ScalarQuantity(value, p.UnitId(field["unit"]), p.OrientationScalar), source), source)
        end
    end
end

function _loading_rows(props, field)
    rows = Dict{String,String}[]
    for key in sort!(collect(keys(props)))
        startswith(key, "nameplate.loading.") && endswith(key, ".row_id") || continue
        row = Dict("row_id" => props[key])
        prefix = chop(key; tail = length("row_id"))
        for column in field["columns"]
            cell = get(props, prefix * column, nothing)
            cell isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
                cell.quantity.unit.value == field["unit"] || _transformer_error("Check winding load units.")
            row[column] = _engineering_decimal_text(cell.quantity.value)
        end
        push!(rows, row)
    end
    # The native table derives columns from its rows. An empty input row stores no nameplate values.
    if isempty(rows)
        row = Dict(column => "" for column in field["columns"])
        row["row_id"] = "load-1"
        push!(rows, row)
    end
    return rows
end

# IEC 61970-301:2020 §§6.4.60 and 6.4.92. Exchange metadata only.
# Keep the immutable winding association intact when changing clock reference.
function _validate_winding_clocks(rows)
    for row in rows
        value = row.clock
        isnothing(value) && continue
        value isa Integer && !(value isa Bool) && 0 <= value <= 11 ||
            _transformer_error("Use an integer clock from 0 to 11 for $(row.role).")
    end
end

function _reference_clocks(rows, reference)
    _validate_winding_clocks(rows)
    base = only(row.clock for row in rows if row.role == reference)
    return [merge(row, (clock = row.role == reference ? 0 :
        isnothing(base) || isnothing(row.clock) ? nothing : mod(row.clock - base, 12),)) for row in rows]
end

function _exchange_windings(rows)
    allunique(row.role for row in rows) || _transformer_error("Duplicate winding role.")
    _validate_winding_clocks(rows)
    for row in rows
        value = row.override
        isnothing(value) && continue
        value isa Integer && !(value isa Bool) && 1 <= value <= length(rows) ||
            _transformer_error("Use an integer CIM end number from 1 to $(length(rows)) for $(row.role).")
    end
    ratings = [row.voltage for row in rows]
    overrides = [row.override for row in rows]
    if all(isnothing, overrides)
        (any(isnothing, ratings) || !allunique(ratings)) && return nothing
        # Rank end metadata only, never the terminal or connectivity arrays.
        numbers = [1 + count(>(v), ratings) for v in ratings]
    else
        Set(overrides) == Set(1:length(rows)) ||
            _transformer_error("Specify one unique CIM end number per winding, starting at 1.")
        numbers = Int.(overrides)
        for i in eachindex(rows), j in eachindex(rows)
            (isnothing(ratings[i]) || isnothing(ratings[j])) && continue
            numbers[i] < numbers[j] && ratings[i] < ratings[j] &&
                _transformer_error("Higher voltage windings need lower CIM end numbers.")
        end
    end
    any(isnothing, ratings) && return nothing
    reference = rows[only(findall(==(1), numbers))].role
    any(row -> isnothing(row.clock), rows) && return nothing
    return [merge(row, (exchange_end = number,)) for (row, number) in
        zip(_reference_clocks(rows, reference), numbers)]
end

function _validate_transformer_fields(model, paths)
    allowed = Set("nameplate." * f["field"] for f in model["fields"] if get(f, "kind", "") != "table")
    table = findfirst(f -> f["field"] == "loading", model["fields"])
    for path in paths
        startswith(path, "nameplate.") || continue
        path in allowed && continue
        if !isnothing(table) && startswith(path, "nameplate.loading.")
            parts = split(path, '.')
            if length(parts) == 4 && occursin(r"^row[0-9]{5}$", parts[3]) &&
                    (parts[4] == "row_id" || parts[4] in model["fields"][table]["columns"])
                continue
            end
        end
        _transformer_error("Unsupported $path for $(model["label"]). Resolve the saved winding data before editing.")
    end
end

function _transformer_exchange(model, props)
    # The local primary is the implicit zero reference. It has no displacement input.
    _validate_transformer_fields(model, keys(props))
    rows = map(model["ports"]) do pin
        role = pin["role"]
        voltage = get(props, "nameplate.$role.voltage", nothing)
        rating = if !isnothing(voltage)
            voltage isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
                voltage.quantity.unit.value == "kV" && isnothing(voltage.quantity.base) &&
                voltage.quantity.orientation == AIMORAProject.OrientationScalar ||
                _transformer_error("Use line-to-line RMS kV for $(role) winding voltage.")
            value = AIMORAProject.exact_rational(voltage.quantity.value)
            value.numerator > 0 || _transformer_error("Use a positive $(role) winding voltage.")
            value.numerator // value.denominator
        end
        (; role, sequence = pin["sequence"], phases = pin["phases"], voltage = rating,
            override = get(props, "nameplate.$role.exchange_end", nothing),
            clock = role == "primary" ? 0 : get(props, "nameplate.$role.displacement", nothing))
    end
    return _exchange_windings(rows)
end

function _transformer_inputs!(desired, changes, current, target)
    source = _AUTHORING_PROVENANCE
    fields = Dict("nameplate." * f["field"] => f for f in target["fields"])
    for (path, text) in changes
        if path == "nameplate.loading"
            table = only(f for f in _TRANSFORMER_MODELS["transformer.three_winding"]["fields"]
                if f["field"] == "loading")
            _loading_combinations!(desired, text, table, source)
        elseif isempty(text)
            startswith(path, "nameplate.") && any(f -> path == "nameplate." * f["field"],
                vcat(current["fields"], target["fields"])) || _transformer_error("Unknown input $path.")
            delete!(desired, path)
        else
            haskey(fields, path) || _transformer_error("Clear $path explicitly before switching models.")
            desired[path] = _transformer_parameter(fields[path], text, source)
        end
    end
    for key in keys(desired)
        startswith(key, "nameplate.loading.") && haskey(fields, "nameplate.loading") && continue
        startswith(key, "nameplate.") && !haskey(fields, key) &&
            _transformer_error("Clear incompatible $key explicitly before switching models.")
    end
    for key in target["required"]
        haskey(desired, "nameplate." * key) || _transformer_error("Enter $key before applying this model.")
    end
    for pin in target["ports"]
        role = pin["role"]
        prefix = "nameplate.$role.tap_"
        positions = [desired[prefix * key].value for key in ("min", "neutral", "max")
            if haskey(desired, prefix * key)]
        issorted(positions) || _transformer_error("Check $role tap positions. Minimum ≤ neutral ≤ maximum.")
        test = get(desired, "nameplate.test.$(role)_tap", nothing)
        if !isnothing(test)
            for (bound, valid) in (("min", <=), ("max", >=))
                limit = get(desired, prefix * bound, nothing)
                isnothing(limit) || valid(limit.value, test.value) ||
                    _transformer_error("Test tap outside the $role tap range.")
            end
        end
    end
    _transformer_exchange(target, Dict(key => prop.value for (key, prop) in desired))
    return desired
end

function _transformer_edit(project, action, owner, edits)
    p = AIMORAProject
    asset = p.canonical_asset(project, owner)
    current = _transformer_model(asset)
    isnothing(current) && _transformer_error("Select a power transformer.")
    _check_transformer_associations(asset.common, current)
    _transformer_exchange(current, Dict(string(item.path) => item.value for item in asset.common))
    isempty(asset.realizations) || _transformer_error("Remove dependent study realizations before changing model.")
    changes = Dict{String,Any}()
    for edit in edits
        path = edit["path"]
        !haskey(changes, path) &&
            (path == "nameplate.loading" ? edit["value"] isa AbstractVector : edit["value"] isa AbstractString) &&
            isempty(get(edit, "display_unit", "")) || _transformer_error("Use one value per input in the indicated unit.")
        changes[path] = path == "nameplate.loading" ? edit["value"] : strip(edit["value"])
    end
    target = get(_TRANSFORMER_MODELS, pop!(changes, "model.id", current["id"]), nothing)
    isnothing(target) && _transformer_error("Choose a listed transformer model.")
    source = _AUTHORING_PROVENANCE
    previous = Dict(string(prop.path) => prop for prop in asset.common)
    desired = copy(previous)
    for prop in _transformer_properties(current, source)
        path = string(prop.path)
        delete!(desired, path)
    end
    for prop in _transformer_properties(target, source)
        desired[string(prop.path)] = prop
    end
    _transformer_inputs!(desired, changes, current, target)
    patches = p.ProjectPatch[]
    for path in sort!(collect(union(keys(previous), keys(desired))))
        if !haskey(desired, path)
            push!(patches, p.UnsetAssetCommonPropertyPatch(owner, previous[path].path))
        elseif !haskey(previous, path) || previous[path].value != desired[path].value
            push!(patches, p.SetAssetCommonPropertyPatch(owner, desired[path]))
        end
    end
    isempty(patches) && return nothing
    _transformer_ports!(patches, project, asset, current, target)
    commands = [p._semantic_sld_command(action, i, "transformer", patch) for (i, patch) in enumerate(patches)]
    return p._semantic_sld_plan(project, commands; physical_topology_changed = current["symbol"] != target["symbol"])
end

function _winding_bindings(bindings, model)
    length(bindings) == length(model["terminals"]) && allunique(b.visual_port for b in bindings) &&
        allunique(b.terminal for b in bindings) &&
        all(b -> b.symbol == model["symbol"] && b.visual_port in model["terminals"], bindings) ||
        _transformer_error("Resolve duplicate or missing winding roles and terminal identities.")
    return Dict(b.visual_port => b.terminal for b in bindings)
end

function _check_winding_removal(roles, target, connections)
    for (role, id) in roles
        role in target["terminals"] && continue
        any(c -> c.port == id, connections) &&
            _transformer_error("Disconnect or reroute the $role winding before removing it.")
    end
end

function _transformer_ports!(patches, project, asset, current, target)
    p = AIMORAProject
    owner = asset.identity.id
    views = Set(item.identity.id for item in project.graphs.view_projections if item.semantic_owner == owner)
    drawings = [d for d in project.drawings.projections if d.semantic_projection in views]
    isempty(drawings) && _transformer_error("A transformer projection is required.")
    roles = _winding_bindings(first(drawings).terminal_bindings, current)
    ports = Dict(port.identity.id => port for port in project.graphs.ports if port.owner == owner)
    Set(keys(roles)) == Set(current["terminals"]) && Set(values(roles)) == Set(keys(ports)) &&
        length(roles) == length(ports) || _transformer_error("Resolve ambiguous winding roles and terminal IDs.")
    domain = p.electrical_ac_domain()
    carrier = p.CarrierIdentity(domain, p.ProjectId("carrier.three_phase"))
    all(port -> port.domain == domain && length(port.carriers) == 1 && only(port.carriers) == carrier,
        values(ports)) || _transformer_error("Only declared three-phase AC winding ports are compatible.")
    for drawing in drawings
        _winding_bindings(drawing.terminal_bindings, current) == roles ||
            _transformer_error("The winding associations differ between views. Resolve them before applying.")
        any(lock -> lock.owner in (drawing.identity.id, drawing.layer) && p.DrawingContentLock in lock.aspects,
            project.drawings.locks) && _transformer_error("Unlock all transformer projections and layers first.")
    end
    current["symbol"] == target["symbol"] && return
    _check_winding_removal(roles, target, project.graphs.physical_connections)
    for role in setdiff(current["terminals"], target["terminals"])
        id = pop!(roles, role)
        push!(patches, p.RemoveGraphElementPatch(p.GraphPortElement, id))
    end
    for role in setdiff(target["terminals"], current["terminals"])
        id = p.ProjectId(owner.value * "." * role)
        roles[role] = id
        push!(patches, p.AddGraphElementPatch(p.SemanticPort(p.ObjectIdentity(id), owner, domain,
            p.PortBidirectional, [carrier], _AUTHORING_PROVENANCE)))
    end
    for d in drawings
        bindings = [p.DrawingTerminalBinding(roles[role], target["symbol"], role) for role in target["terminals"]]
        replacement = p.DrawingProjection(d.identity, d.view, d.semantic_projection, d.layer, d.position,
            d.rotation_degrees, d.scale, d.provenance; terminal_bindings = bindings)
        old = _drafting_symbol_terminal_offsets(d, _DRAFTING_SYMBOL_LIBRARY.symbols[current["symbol"]])
        new = _drafting_symbol_terminal_offsets(replacement, _DRAFTING_SYMBOL_LIBRARY.symbols[target["symbol"]])
        all(id -> old[id] == new[id], intersect(keys(old), keys(new))) ||
            _transformer_error("Reconcile changed terminal locations before applying.")
        push!(patches, p.ReplaceDrawingRecordPatch(replacement))
    end
end

function _transformer_fields!(fields, choices, tables, editable, asset, model, writable)
    issue = _transformer_association_issue(asset.common, model)
    if !isnothing(issue)
        pushfirst!(fields["general"], ("model.association_issue", "Winding data", issue))
        return
    end
    props = Dict(string(item.path) => item.value for item in asset.common)
    bound = haskey(props, "model.id")
    exchange = try
        bound ? _transformer_exchange(model, props) : nothing
    catch error
        error isa ServiceError || rethrow()
        pushfirst!(fields["general"], ("model.association_issue", "Winding data", error.message))
        return
    end
    choice = _DraftingInspection.InspectionChoice
    models = sort!(collect(values(_TRANSFORMER_MODELS)); by = m -> m["id"])
    pushfirst!(fields["general"], ("model.id", "Model", model["id"]))
    choices["model.id"] = [choice(; value = m["id"], label = m["label"]) for m in models]
    writable && push!(editable, "model.id")
    push!(fields["general"], ("model.version", "Model version", bound ? model["version"] : "Unbound legacy drawing"))
    if bound
        push!(fields["provenance_audit"], ("model.definition_sha256", "Definition SHA-256", _TRANSFORMER_SIGNATURES[model["id"]]))
    end
    push!(fields["general"], ("model.limit", "Study", model["study"]))
    limits = get!(fields, "validation_readiness", Tuple{String,String,String}[])
    for (key, label) in (("neutral","Neutral"), ("clock","Clock convention"), ("test_limit","Test coverage"),
            ("tap_limit","Tap data"), ("current_limit","Current"))
        push!(limits, ("model." * key, label, model[key]))
    end
    connection_fields = fields["connections_terminals"]
    push!(connection_fields, ("model.exchange", "CIM mapping", model["exchange"]))
    if isnothing(exchange)
        push!(connection_fields, ("model.exchange_gap", "CIM exchange",
            "Incomplete. Check model binding, winding voltages, end assignments and clock displacements."))
    else
        for row in exchange
            clock = isnothing(row.clock) ? "unknown" : string(row.clock)
            push!(connection_fields, ("exchange." * row.role, "CIM " * row.role,
                "End $(row.exchange_end) · terminal sequence $(row.sequence) · clock $clock"))
        end
    end
    for pin in model["ports"]
        role = pin["role"]
        push!(fields["connections_terminals"], ("terminal." * role, uppercasefirst(role),
            join(pin["phases"]) * " · local end $(pin["end_number"]) · sequence $(pin["sequence"])"))
    end
    ratings = get!(fields, "ratings", Tuple{String,String,String}[])
    seen = Set{String}()
    for variant in models, f in variant["fields"]
        path = "nameplate." * f["field"]
        path in seen && continue
        push!(seen, path)
        value = get(props, path, nothing)
        label = f["label"]
        if get(f, "kind", "") == "table"
            tables[path] = _loading_rows(props, f)
            section = get!(fields, "curves_tables", Tuple{String,String,String}[])
            push!(section, (path, label * " ($(f["unit"])) · " * variant["label"], ""))
            writable && push!(editable, path)
            continue
        end
        if haskey(f, "choices")
            choices[path] = [choice(; value = v, label = isempty(v) ? "Unknown" : v)
                for v in vcat([""], f["choices"])]
        elseif haskey(f, "unit")
            unit = f["unit"]
            label *= unit == "1" ? " (pu or %)" : unit == "A" ? " (A or kA)" : " ($unit)"
        end
        f["required"] && (label *= " · required for " * variant["label"])
        text = isnothing(value) ? "" : value isa AIMORAProject.PhysicalValue ?
            _engineering_decimal_text(value.quantity.value) : string(value)
        push!(ratings, (path, label, text))
        writable && push!(editable, path)
    end
end

function _transformer_previews()
    models = sort!(collect(values(_TRANSFORMER_MODELS)); by = m -> (m["id"] != _TWO_WINDING, m["id"]))
    return [begin
        item = Dict{String,Any}(key => model[key] for key in
            ("id", "version", "label", "aliases", "terminals", "study"))
        item["required"] = [field for field in model["fields"] if field["required"]]
        item["definition_sha256"] = _TRANSFORMER_SIGNATURES[model["id"]]
        item["after_placement"] = ["nameplate." * f["field"] for f in model["fields"] if !f["required"]]
        item["paths"] = ["nameplate." * f["field"] for f in model["fields"]]
        _equipment_preview!(item, model["symbol"])
    end for model in models]
end
