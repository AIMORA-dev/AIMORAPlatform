# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _EQUIPMENT_MODELS = AIMORACatalogs.equipment_model_definitions()
const _TRANSFORMER_MODELS = filter(kv -> last(kv)["family"] == "transformer", _EQUIPMENT_MODELS)
const _MODEL_SIGNATURES = Dict(id => bytes2hex(SHA.sha256(AIMORACatalogs.equipment_model_signature(m)))
    for (id,m) in _EQUIPMENT_MODELS)
const _ORIGINAL_WINDINGS = filter(kv -> last(kv)["family"] == "transformer",
    AIMORACatalogs.equipment_model_definitions(;original_windings=true))
function _winding_signature(model)
    live = _TRANSFORMER_MODELS[model["id"]]
    return live["version"] == model["version"] ? _MODEL_SIGNATURES[model["id"]] :
        bytes2hex(SHA.sha256(AIMORACatalogs.equipment_model_signature(model)))
end
const _WINDING_TABLES = Dict("nameplate." * f["field"] => f
    for m in values(_TRANSFORMER_MODELS) for f in m["fields"] if get(f,"kind","") == "table")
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
        if !isnothing(version) && asset.common[version].value == "1.0.0" && model["version"] != "1.0.0"
            model = _ORIGINAL_WINDINGS[id]
        end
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
    expected = [item for item in _model_properties(model, _AUTHORING_PROVENANCE)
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
    length(fingerprints) == 1 && only(fingerprints) == _winding_signature(model) ||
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
    named = String[]
    roles = _transformer_model(asset)["terminals"]
    # Keep electrical role order independent of the symbol's backing port list.
    for role in ("primary", "secondary", "tertiary")
        role in roles || continue
        v = get(values, "nameplate.$role.voltage", nothing)
        s = get(values, "nameplate.$role.rating", nothing)
        isnothing(v) || push!(voltages, _engineering_decimal_text(v.value))
        isnothing(s) || push!(ratings, _engineering_decimal_text(s.value; shift = 3))
        if !isnothing(v) || !isnothing(s)
            push!(named, join(filter(!isempty, [uppercasefirst(role),
                isnothing(v) ? "" : last(voltages) * " kV",
                isnothing(s) ? "" : last(ratings) * " kVA"]), " "))
        end
    end
    (length(voltages) == length(roles) && length(ratings) == length(roles)) ||
        return join(named, "\n")
    return join(filter(!isempty, [isempty(voltages) ? "" : join(voltages, " / ") * " kV",
        (allequal(ratings) ? first(ratings) : join(ratings, " / ")) * " kVA"]), "   ")
end

function _model_properties(model, source)
    signature = model["family"] == "transformer" ? _winding_signature(model) : _MODEL_SIGNATURES[model["id"]]
    entries = AIMORACatalogs.equipment_model_binding(model, signature)
    return AIMORAProject.AssetProperty[AIMORAProject.AssetProperty(AIMORAProject.FieldPath(path), value, source)
        for (path,value) in entries]
end

function _transformer_parameter(field, text, source)
    p = AIMORAProject
    path = p.FieldPath("nameplate." * field["field"])
    if get(field,"kind","") == "reference"
        ncodeunits(text) <= 256 && !any(iscntrl,text) || _transformer_error("Use a short test reference.")
        return p.AssetProperty(path,String(text),source)
    end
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
    haskey(field,"minimum") && exact.coefficient < 0 && _transformer_error(field["label"] * " cannot be negative.")
    temperature = field["unit"] == "Cel"
    temperature && p.exact_rational(exact) < p.ExactRational(-27315,100) &&
        _transformer_error("Temperature is below absolute zero.")
    return p.AssetProperty(path, p.PhysicalValue(p.ScalarQuantity(exact,
        p.UnitId(field["unit"]), temperature ? p.OrientationAbsoluteTemperature : p.OrientationScalar), source), source)
end

function _loading_combinations!(desired, rows, field, source)
    p = AIMORAProject
    rows isa AbstractVector && length(rows) <= _DraftingInspection.MAXIMUM_TABLE_ROWS ||
        _transformer_error("Use a bounded table of winding loads.")
    root = "nameplate." * field["field"] * "."
    filter!(kv -> !startswith(first(kv),root), desired)
    previous = nothing
    seen = Set{String}()
    for (i, row) in enumerate(rows)
        row isa AbstractDict && Set(keys(row)) == Set(["row_id"; field["columns"]]) &&
            all(v -> v isa AbstractString, values(row)) ||
            _transformer_error("Enter one value per column of $(field["label"]).")
        id = row["row_id"]
        _DraftingInspection._valid_identifier(id) && !(id in seen) ||
            _transformer_error("Table rows require unique row IDs.")
        push!(seen, id)
        all(k -> isempty(strip(row[k])), field["columns"]) && continue
        prefix = root * "row" * lpad(string(i), 5, '0') * "."
        key = prefix * "row_id"
        desired[key] = p.AssetProperty(p.FieldPath(key), id, source)
        for (index,column) in enumerate(field["columns"])
            input = strip(row[column])
            isempty(input) && _transformer_error("Supply all cells or clear the whole row.")
            value = p.parse_exact_decimal(input)
            haskey(field,"minimum") && value.coefficient < 0 && _transformer_error("$column cannot be negative.")
            exact = p.exact_rational(value)
            if index == 1
                column == "position" && !isone(exact.denominator) && _transformer_error("Tap positions must be integers.")
                !isnothing(previous) && !(previous < exact) && _transformer_error("Enter $column in strictly increasing order.")
                field["field"] == "loading" || (previous = exact)
            elseif column == "signed_ratio" && iszero(value.coefficient)
                _transformer_error("A tap ratio must be nonzero.")
            end
            unit = haskey(field,"units") ? field["units"][index] : field["unit"]
            key = prefix * column
            desired[key] = p.AssetProperty(p.FieldPath(key), p.PhysicalValue(
                p.ScalarQuantity(value, p.UnitId(unit), p.OrientationScalar), source), source)
        end
    end
end

function _loading_rows(props, field)
    rows = Dict{String,String}[]
    for key in sort!(collect(keys(props)))
        startswith(key, "nameplate." * field["field"] * ".") && endswith(key, ".row_id") || continue
        props[key] isa String || _transformer_error("Check the saved table row identity.")
        row = Dict("row_id" => props[key])
        prefix = chop(key; tail = length("row_id"))
        for (index,column) in enumerate(field["columns"])
            unit = haskey(field,"units") ? field["units"][index] : field["unit"]
            cell = get(props, prefix * column, nothing)
            cell isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} &&
                cell.quantity.unit.value == unit && isnothing(cell.quantity.base) &&
                cell.quantity.orientation == AIMORAProject.OrientationScalar &&
                cell.quantity.value isa AIMORAProject.ExactDecimal ||
                _transformer_error("Check saved cells and units for $(field["label"]).")
            row[column] = _engineering_decimal_text(cell.quantity.value)
        end
        push!(rows, row)
    end
    # The native table derives columns from its rows. An empty input row stores no nameplate values.
    if isempty(rows)
        row = Dict(column => "" for column in field["columns"])
        row["row_id"] = field["field"] == "loading" ? "load-1" : field["field"] * "-1"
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
    tables = Dict("nameplate." * f["field"] => f for f in model["fields"] if get(f,"kind","") == "table")
    for path in paths
        startswith(path, "nameplate.") || continue
        path in allowed && continue
        parts = split(path, '.')
        table = get(tables,join(parts[1:2],"."),nothing)
        if !isnothing(table)
            if length(parts) == 4 && occursin(r"^row[0-9]{5}$", parts[3]) &&
                    (parts[4] == "row_id" || parts[4] in table["columns"])
                continue
            end
        end
        _transformer_error("Unsupported $path for $(model["label"]). Resolve the saved winding data before editing.")
    end
end

# Comparisons apply only to the explicitly stated test base. No R/X or
# excitation branch is synthesized for a drawing.
function _check_measurements(model, props)
    p = AIMORAProject
    function amount(key)
        item = get(props,"nameplate." * key,nothing)
        isnothing(item) && return nothing
        item isa p.PhysicalValue{p.ScalarQuantity} || _transformer_error("Check the measured value for $key.")
        return p.exact_rational(item.quantity.value)
    end
    for field in model["fields"]
        path = "nameplate." * field["field"]
        if get(field, "kind", "") == "table"
            prefix = path * "."
            cells = count(key -> startswith(key, prefix), keys(props))
            iszero(cells) && continue
            rows = _loading_rows(props, field)
            cells == length(rows) * (1 + length(field["columns"])) ||
                _transformer_error("Restore missing row identities or cells in $path.")
            validated = Dict{String,p.AssetProperty}()
            _loading_combinations!(validated, rows, field, _AUTHORING_PROVENANCE)
            length(validated) == cells || _transformer_error("Resolve blank saved rows in $path.")
            continue
        end
        haskey(props, path) || continue
        value = props[path]
        if haskey(field, "choices")
            value in field["choices"] || _transformer_error("Clear or replace $path before switching winding models.")
        elseif haskey(field, "unit")
            orientation = field["unit"] == "Cel" ? p.OrientationAbsoluteTemperature : p.OrientationScalar
            value isa p.PhysicalValue{p.ScalarQuantity} && value.quantity.unit.value == field["unit"] &&
                isnothing(value.quantity.base) && value.quantity.orientation == orientation &&
                value.quantity.value isa p.ExactDecimal || _transformer_error("Check the units and basis of $path.")
            exact = p.exact_rational(value.quantity.value)
            haskey(field, "minimum_exclusive") && exact.numerator <= 0 &&
                _transformer_error("$path must be positive.")
            haskey(field, "minimum") && exact.numerator < 0 && _transformer_error("$path cannot be negative.")
            field["unit"] == "Cel" && exact < p.ExactRational(-27315,100) &&
                _transformer_error("$path is below absolute zero.")
        elseif get(field, "kind", "") == "position"
            value isa Integer && !(value isa Bool) || _transformer_error("Check the integer position in $path.")
        elseif get(field, "kind", "") == "reference"
            value isa AbstractString && ncodeunits(value) <= 256 && !any(iscntrl,value) ||
                _transformer_error("Check the test reference in $path.")
        end
    end
    for group in ("test","test_pt","test_st")
        loss, base, magnitude = amount(group * ".load_loss"),amount(group * ".reference"),amount(group * ".impedance")
        if !any(isnothing,(loss,base,magnitude))
            maximum_loss = base * p.ExactRational(1_000_000) * magnitude
            loss <= maximum_loss ||
                _transformer_error("$group.load_loss exceeds the short-circuit magnitude on the specified MVA base.")
            sign = get(props, "nameplate.$group.reactance_sign", nothing)
            if !isnothing(sign) && (sign == "zero") != (loss == maximum_loss)
                _transformer_error("Check $group.reactance_sign. Zero reactance requires the resistive part to equal the impedance magnitude.")
            end
        end
    end
    loss, base, current = amount("excitation.loss"),amount("excitation.reference"),amount("excitation.current")
    if !any(isnothing,(loss,base,current))
        loss <= base * p.ExactRational(10_000) * current ||
            _transformer_error("excitation.loss exceeds apparent excitation power on the stated base.")
    end
    for role in model["terminals"]
        prefix = "nameplate.$role."
        grounding = get(props,prefix * "grounding",nothing)
        if any(haskey(props,prefix * key) for key in ("ground_resistance","ground_reactance"))
            grounding == "impedance" || _transformer_error("Choose impedance for $role.grounding or clear its path data.")
        end
        connection = get(props,prefix * "connection",nothing)
        !isnothing(grounding) && connection == "D" && _transformer_error("A delta winding has no neutral terminal.")
        function check_position(path, position)
            position isa Integer && !(position isa Bool) ||
                _transformer_error("Use an integer tap for $path.")
            for (bound,valid) in (("min",<=),("max",>=))
                limit = get(props,prefix * "tap_" * bound,nothing)
                isnothing(limit) || (limit isa Integer && valid(limit,position)) ||
                    _transformer_error("$path lies outside the declared tap range.")
            end
        end
        for path in (prefix * "tap_operating", "nameplate.test.$(role)_tap",
                "nameplate.test_pt.$(role)_tap", "nameplate.test_st.$(role)_tap")
            haskey(props, path) && check_position(path, props[path])
        end
        if get(props, "nameplate.excitation.winding", nothing) == role && haskey(props, "nameplate.excitation.tap")
            check_position("nameplate.excitation.tap", props["nameplate.excitation.tap"])
        end
        if get(props, "nameplate.control.winding", nothing) == role
            for path in keys(props)
                startswith(path, "nameplate.tap_schedule.") && endswith(path, ".position") || continue
                position = amount(chop(path; head = 10, tail = 0))
                isone(position.denominator) || _transformer_error("Tap positions must be integers.")
                check_position(path, position.numerator)
                if get(props, prefix * "tap_neutral", nothing) == position.numerator
                    ratio = amount(chop(path; head = 10, tail = length("position")) * "signed_ratio")
                    abs(ratio.numerator) == ratio.denominator ||
                        _transformer_error("Use a signed ratio of +1 or -1 at the declared neutral tap of $role.")
                end
            end
        end
    end
end

function _transformer_exchange(model, props)
    # The local primary is the implicit zero reference. It has no displacement input.
    _validate_transformer_fields(model, keys(props))
    _check_measurements(model,props)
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
        if haskey(_WINDING_TABLES,path)
            table = _WINDING_TABLES[path]
            haskey(fields,path) || any(f -> path == "nameplate." * f["field"],current["fields"]) ||
                _transformer_error("Unknown table $path.")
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
        any(root -> startswith(key, root * ".") && haskey(fields, root), keys(_WINDING_TABLES)) && continue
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
    end
    _transformer_exchange(target, Dict(key => prop.value for (key, prop) in desired))
    return desired
end

function _equipment_model_edit(project, action, owner, edits)
    p = AIMORAProject
    asset = p.canonical_asset(project, owner)
    options = _available_contact_models(_fixed_port_models(asset),_is_balanced_feeder(project))
    if !isempty(options)
        return _fixed_port_edit(project, action, asset, options, edits)
    end
    current = _transformer_model(asset)
    isnothing(current) && _transformer_error("Select a power transformer.")
    _check_transformer_associations(asset.common, current)
    _transformer_exchange(current, Dict(string(item.path) => item.value for item in asset.common))
    isempty(asset.realizations) || _transformer_error("Remove dependent study realizations before changing model.")
    changes = Dict{String,Any}()
    for edit in edits
        path = edit["path"]
        !haskey(changes, path) &&
            (haskey(_WINDING_TABLES,path) ? edit["value"] isa AbstractVector : edit["value"] isa AbstractString) &&
            isempty(get(edit, "display_unit", "")) || _transformer_error("Use one value per input in the indicated unit.")
        changes[path] = haskey(_WINDING_TABLES,path) ? edit["value"] : strip(edit["value"])
    end
    target_id = pop!(changes, "model.id", current["id"])
    target = target_id == current["id"] ? current : get(_TRANSFORMER_MODELS, target_id, nothing)
    isnothing(target) && _transformer_error("Choose a listed transformer model.")
    if haskey(changes, "model.version")
        live = _TRANSFORMER_MODELS[current["id"]]
        target_id == current["id"] && current["version"] != live["version"] &&
            pop!(changes, "model.version") == live["version"] ||
            _transformer_error("Apply the available model version separately from a model change.")
        target = live
    end
    source = _AUTHORING_PROVENANCE
    previous = Dict(string(prop.path) => prop for prop in asset.common)
    desired = copy(previous)
    for prop in _model_properties(current, source)
        path = string(prop.path)
        delete!(desired, path)
    end
    for prop in _model_properties(target, source)
        desired[string(prop.path)] = prop
    end
    _transformer_inputs!(desired, changes, current, target)
    patches = _property_patches(owner, previous, desired)
    isempty(patches) && return nothing
    _transformer_ports!(patches, project, asset, current, target)
    commands = [p._semantic_sld_command(action, i, "transformer", patch) for (i, patch) in enumerate(patches)]
    return p._semantic_sld_plan(project, commands; physical_topology_changed = current["symbol"] != target["symbol"])
end

function _property_patches(owner, previous, desired)
    p = AIMORAProject
    patches = p.ProjectPatch[]
    for path in sort!(collect(union(keys(previous), keys(desired))))
        if !haskey(desired, path)
            push!(patches, p.UnsetAssetCommonPropertyPatch(owner, previous[path].path))
        elseif !haskey(previous, path) || previous[path].value != desired[path].value
            push!(patches, p.SetAssetCommonPropertyPatch(owner, desired[path]))
        end
    end
    return patches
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
        live = _TRANSFORMER_MODELS[model["id"]]
        if model["version"] != live["version"]
            choices["model.version"] = [
                choice(; value=model["version"], label=model["version"] * " (saved)"),
                choice(; value=live["version"], label=live["version"] * " (apply to enable measurements)")]
            writable && push!(editable, "model.version")
        end
        push!(fields["provenance_audit"], ("model.definition_sha256", "Definition SHA-256", _winding_signature(model)))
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
            units = haskey(f,"units") ? join([column * " " * unit for (column, unit) in
                zip(f["columns"], f["units"])], ", ") : f["unit"]
            push!(section, (path,label * " (" * units * ")", ""))
            writable && push!(editable, path)
            continue
        end
        if haskey(f, "choices")
            alternatives = unique([value for m in models for item in m["fields"]
                if item["field"] == f["field"] for value in item["choices"]])
            choices[path] = [choice(; value = v, label = isempty(v) ? "Unknown" : v)
                for v in vcat([""], alternatives)]
        elseif haskey(f, "unit")
            unit = f["unit"]
            label *= unit == "1" ? " (pu or %)" :
                get(f, "alternate_unit", "") == "kA" ? " (A or kA)" : " ($unit)"
        end
        required = [m["label"] for m in models if f["field"] in m["required"]]
        isempty(required) || (label *= " · required for " * join(required,", "))
        text = isnothing(value) ? "" : value isa AIMORAProject.PhysicalValue ?
            _engineering_decimal_text(value.quantity.value) : string(value)
        section = get!(fields,get(f,"section","ratings"),Tuple{String,String,String}[])
        push!(section, (path, label, text))
        writable && push!(editable, path)
    end
end

function _model_previews(models; projection = nothing)
    return [begin
        item = Dict{String,Any}(key => model[key] for key in
            ("id", "version", "label", "aliases", "terminals", "study"))
        item["required"] = [field for field in model["fields"] if field["required"]]
        item["definition_sha256"] = model["family"] == "transformer" ?
            _winding_signature(model) : _MODEL_SIGNATURES[model["id"]]
        item["after_placement"] = ["nameplate." * f["field"] for f in model["fields"] if !f["required"]]
        item["paths"] = [_model_editor_path(f) for f in model["fields"]]
        item["choices"] = Dict(_model_editor_path(f) => f["choices"] for f in model["fields"]
            if haskey(f, "choices"))
        specs = get(model, "mode", "three-phase AC") == "compact" ?
            _AUTHORING_SPECIFICATIONS : _AC_SPECIFICATIONS
        item["snap_role"] = get(model,"common_node",false) ? first(model["terminals"]) : first(specs[model["catalog"]].terminals)
        contact_state = get(model,"contact_state",nothing)
        if !isnothing(projection)
            symbol = _DRAFTING_SYMBOL_LIBRARY.symbols[model["symbol"]]
            variant = AIMORASymbols.select_variant(symbol; state = something(contact_state, symbol.default_state), level_of_detail = "detail")
            item["projection_transform"] = _drawing_symbol_projection_matrix(projection, variant)
        end
        _equipment_preview!(item, model["symbol"]; contact_state)
    end for model in models]
end
