# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _DraftingInspection = AIMORA.InspectionCore

function _engineering_decimal_text(exact; shift = 0)
    exponent = exact.exponent + shift
    digits = string(abs(exact.coefficient))
    -8 <= exponent <= 8 && length(digits) <= 16 ||
        return string(exact.coefficient, "e", exponent)
    sign = exact.coefficient < 0 || exact.negative_zero ? "-" : ""
    point = length(digits) + exponent
    if point <= 0
        return sign * "0." * repeat("0", -point) * digits
    elseif point >= length(digits)
        return sign * digits * repeat("0", point - length(digits))
    end
    return sign * digits[1:point] * "." * digits[point+1:end]
end

function _drafting_engineering_value(quantity)
    number, unit = quantity.value, quantity.unit.value
    number isa AIMORAProject.ExactDecimal || return string(number, " ", unit)
    unit == "W" && return _engineering_decimal_text(number; shift = -3) * " kW"
    unit == "H" && return _engineering_decimal_text(number; shift = 3) * " mH"
    unit == "F" && return _engineering_decimal_text(number; shift = 6) * " µF"
    unit == "ohm" && return _engineering_decimal_text(number) * " Ω"
    return _engineering_decimal_text(number) * " " * unit
end

function _drafting_rating_history_available(entries, asset_id)
    isempty(entries) && return false
    entry = last(entries)
    entry.kind == :calculation && return all(c -> c.patch.owner.value == asset_id,entry.forward)
    if entry.kind == :equipment_model
        return any(c -> c.patch isa Union{AIMORAProject.SetAssetCommonPropertyPatch,
            AIMORAProject.UnsetAssetCommonPropertyPatch,AIMORAProject.ReplaceStudyRealizationPatch} && c.patch.owner.value == asset_id, entry.forward)
    end
    return entry.kind == :rating && only(entry.forward).patch.owner.value == asset_id
end

function _drafting_inspection_document(session::DraftingSession, identity)
    project = session.revision.project
    identity["view_id"] == session.view.value || throw(ServiceError(
        "INSPECTOR_SCHEMA_UNAVAILABLE", "Choose equipment in the active drawing view."))
    asset_id = identity["asset_id"]
    get(identity, "asset_ids", [asset_id]) == [asset_id] || throw(ServiceError(
        "INSPECTOR_SCHEMA_UNAVAILABLE", "Choose one registered equipment asset to inspect."))
    projection_id = identity["projection_id"]
    route_index = findfirst(route -> route.identity.id.value == projection_id &&
        route.view == session.view && !isnothing(route.semantic_connection), project.drawings.routes)
    if !isnothing(route_index)
        route = project.drawings.routes[route_index]
        connected = [connection for connection in project.graphs.physical_connections
            if connection.node.value == asset_id]
        any(connection -> connection.identity.id == route.semantic_connection, connected) ||
            throw(ServiceError("INSPECTOR_SCHEMA_UNAVAILABLE", "The selected wire is not on this node."))
        terminals = Set(connection.port for connection in connected)
        names = Dict(asset.identity.id => AIMORAProject._circuit_device_name(project, asset)
            for asset in project.asset_library.assets if !isnothing(asset.catalog))
        pins = sort!([get(names, port.owner, port.owner.value) * " · " * port.identity.id.value
            for port in project.graphs.ports if port.identity.id in terminals])
        fields = Dict(
            "general" => [("connection.node", "Electrical node", asset_id),
                ("connection.pins", "Connected terminals", join(pins, ", "))],
            "connections_terminals" => [("connection.terminal_" * string(index), "Terminal " * string(index), pin)
                for (index, pin) in enumerate(pins)],
            "drawing_view" => [("drawing.route", "Selected route", projection_id),
                ("drawing.view", "Drawing view", session.view.value)])
        return _drafting_inspection_sections(session, identity, "electrical.connection", fields, Set{String}())
    end
    projection_index = findfirst(projection -> projection.identity.id.value == projection_id &&
        projection.view == session.view, project.drawings.projections)
    if isnothing(projection_index) || !any(record ->
        record.identity.id == project.drawings.projections[projection_index].semantic_projection &&
        record.semantic_owner.value == asset_id, project.graphs.view_projections)
        throw(ServiceError(
            "INSPECTOR_SCHEMA_UNAVAILABLE", "The selected drawing projection does not belong to this equipment."))
    end
    asset_index = findfirst(asset -> asset.identity.id.value == asset_id, project.asset_library.assets)
    isnothing(asset_index) && throw(ServiceError(
        "INSPECTOR_SCHEMA_UNAVAILABLE", "This drawing object has no canonical equipment asset."))
    asset = project.asset_library.assets[asset_index]
    equipment_class = asset.asset_type.name.value
    general = [("asset.id", "Equipment ID", asset_id),
        ("asset.type", "Equipment type", equipment_class),
        ("asset.name", "Designator", AIMORAProject._circuit_device_name(project, asset))]
    if !isnothing(asset.catalog)
        target = asset.catalog.catalog.target
        catalogue_id = target isa AIMORAProject.LocalReferenceTarget ? target.id.value : target.id.uri
        push!(general, ("asset.catalogue", "Catalogue entry", catalogue_id))
    end
    terminals = [port.identity.id.value for port in project.graphs.ports if port.owner == asset.identity.id]
    ratings = Tuple{String,String,String}[]
    editable_ratings = Set{String}()
    if session.inline_updates && AIMORAProject._has_designator(project, asset.identity.id)
        push!(editable_ratings, "asset.name")
        display = _equipment_display_name(project, asset)
        if !isnothing(display)
            push!(general, ("asset.display_name", "Display name", display))
            push!(editable_ratings, "asset.display_name")
        end
    end
    model = _transformer_model(asset)
    options = _available_contact_models(_fixed_port_models(asset),_is_balanced_feeder(project))
    for property in asset.common
        isempty(options) || continue
        !isnothing(model) && startswith(string(property.path), "nameplate.") && continue
        value = property.value
        value isa AIMORAProject.PhysicalValue{AIMORAProject.ScalarQuantity} || continue
        quantity = value.quantity
        isnothing(quantity.base) || continue
        name = string(property.path)
        scalar = quantity.value
        text = if scalar isa AIMORAProject.ExactDecimal
            string(scalar)
        else
            prefix = scalar.negative_zero ? "-" : ""
            string(prefix, scalar.numerator, "/", scalar.denominator)
        end
        path = "rating." * name
        spec = session.inline_updates ? AIMORAProject._editable_engineering_field(asset, property) : nothing
        if isnothing(spec)
            label = name == "electrical.inductance" ? "Inductance" :
                name == "electrical.capacitance" ? "Capacitance" :
                name == "electrical.step_voltage" ? "Step voltage" :
                name == "electrical.length" ? "Length" : name
            rendered = startswith(name, "electrical.") ? _drafting_engineering_value(quantity) :
                string(text, " ", quantity.unit.value)
            push!(ratings, (path, label, rendered))
        else
            push!(editable_ratings, path)
            pushfirst!(ratings, (path, spec.label,
                (startswith(name, "electrical.") || name == "nameplate.output") && scalar isa AIMORAProject.ExactDecimal ?
                    _engineering_decimal_text(scalar) : text))
        end
    end
    fields = Dict(
        "general" => general,
        "connections_terminals" => [("asset.terminals", "Canonical terminals", join(terminals, ", "))],
        "drawing_view" => [("drawing.projection", "Projection ID", projection_id),
            ("drawing.view", "Drawing view", session.view.value)],
        "provenance_audit" => [("asset.provenance", "Source", asset.provenance.citation)],
    )
    isempty(ratings) || (fields["ratings"] = ratings)
    choices = Dict{String,Vector{_DraftingInspection.InspectionChoice}}()
    tables = Dict{String,Any}()
    if !isnothing(model)
        # Parent catalogue identities can differ from the selected winding model.
        for (path, label, value) in general
            if path in ("asset.type", "asset.catalogue")
                push!(fields["provenance_audit"], (path, "Parent " * lowercase(label), value))
            end
        end
        filter!(item -> first(item) ∉ ("asset.type", "asset.catalogue"), general)
        _transformer_fields!(fields, choices, tables, editable_ratings, asset, model, session.inline_updates)
        options = [option["id"] == model["id"] ? model : option
            for option in _placement_models(model["catalog"], true)]
    elseif !isempty(options)
        _fixed_port_fields!(fields, choices, editable_ratings, project, asset, options, session.inline_updates)
    end
    if session.inline_updates && equipment_class == "asset.ac_static_load" && _is_balanced_feeder(project) &&
        any(r -> r.model == AIMORAProject._PQ_MODEL, asset.realizations)
        push!(fields["general"],("calculator.load","Calculate","Balanced demand at nominal voltage"))
    end
    if any(x -> string(x.path) == "policy.length_locked" && x.value isa Bool,asset.common) && _is_balanced_feeder(project)
        push!(fields["general"],("calculator.branch","Calculate","Series cable parameters"))
    end
    if !isnothing(model) && model["id"] == "transformer.two_winding_tests" && _is_balanced_feeder(project)
        push!(fields["general"],("calculator.branch","Calculate","Transformer series parameters"))
    end
    kind = AIMORAProject.terminal_kind(asset)
    isnothing(kind) || _terminal_inspector!(fields,choices,editable_ratings,asset,kind,
        session.inline_updates && !AIMORAProject.terminal_content_locked(project,asset.identity.id))
    conventions = _drawing_convention_choices(asset)
    if session.inline_updates && length(conventions) > 1
        key = "drawing.convention"
        push!(fields["drawing_view"], (key, "Symbol for this session", get(session.symbol_conventions, asset_id, "detail")))
        choices[key] = conventions
        push!(editable_ratings, key)
    end
    document = _drafting_inspection_sections(session, identity, equipment_class, fields, editable_ratings; choices, tables)
    haskey(choices, "model.id") && (document["model_options"] = _model_previews(options;
        projection = project.drawings.projections[projection_index]))
    return document
end

function _drafting_inspection_sections(session, identity, equipment_class, fields, editable_ratings; choices = Dict(), tables = Dict())
    asset_id, projection_id = identity["asset_id"], identity["projection_id"]
    sections = _DraftingInspection.InspectionSection[]
    values = Dict{String,Any}()
    for section in _DraftingInspection.INSPECTION_SECTION_IDS
        title = uppercasefirst(replace(section, '_' => ' '))
        entries = get(fields, section, nothing)
        if isnothing(entries)
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title,
                available = false, unavailable_reason = "This drawing does not provide an inspection adapter for this section."))
        else
            definitions = [_DraftingInspection.InspectionField(; path, label,
                kind = haskey(tables, path) ? :table : haskey(choices, path) ? :choice : :text,
                choices = get(choices, path, _DraftingInspection.InspectionChoice[]),
                read_only = !(path in editable_ratings))
                for (path, label, _) in entries]
            merge!(values, Dict(path => value for (path, _, value) in entries))
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title, fields = definitions))
        end
    end
    merge!(values, tables)
    schema = _DraftingInspection.InspectionSchema(; equipment_class, sections)
    target = _DraftingInspection.InspectionIdentity(; project_id = identity["project_id"],
        asset_id, projection_id, view_id = session.view.value,
        equipment_class)
    document = _DraftingInspection.inspection_document(
        _DraftingInspection.InspectionSession(target, schema, values; revision = session.revision_number))
    document["undo_available"] = _drafting_rating_history_available(session.history.undo, asset_id)
    document["redo_available"] = _drafting_rating_history_available(session.history.redo, asset_id)
    return document
end

function _drafting_rating_asset_is_visible(session::DraftingSession, asset_id)
    project = session.revision.project
    visible_layers = Set(layer.identity.id for layer in project.drawings.layers if layer.visible)
    projections = Set(projection.semantic_projection for projection in project.drawings.projections
        if projection.view == session.view && projection.layer in visible_layers)
    return any(projection -> projection.identity.id in projections &&
        projection.semantic_owner.value == asset_id, project.graphs.view_projections)
end

const _SYMBOL_CONVENTIONS = AIMORACatalogs.equipment_symbol_conventions()

function _drawing_convention_choices(asset)
    choice = _DraftingInspection.InspectionChoice
    options = [choice(; value = "detail", label = "AIMORA original")]
    id = _drafting_projection_symbol_id(asset, nothing)
    for (key, mapping) in sort!(collect(_SYMBOL_CONVENTIONS); by = first)
        reference = get(mapping["references"], id, nothing)
        isnothing(reference) && continue
        symbol = _DRAFTING_SYMBOL_LIBRARY.symbols[id]
        haskey(symbol.variants, (symbol.default_state, key)) || continue
        push!(options, choice(; value = key, label = mapping["edition"] * " · " * reference))
    end
    return options
end

function _set_drawing_convention!(session, request, edit)
    project = session.revision.project
    owner = request["asset_id"]
    asset = AIMORAProject.canonical_asset(project, AIMORAProject.ProjectId(owner))
    options = _drawing_convention_choices(asset)
    selected = edit["value"]
    length(options) > 1 && isempty(get(edit, "display_unit", "")) &&
        any(option -> option.value == selected, options) || throw(ServiceError(
            "INSPECTOR_EDIT_UNAVAILABLE", "Choose a listed symbol convention for this equipment."))
    preferences = copy(session.symbol_conventions)
    if selected == "detail"
        delete!(preferences, owner)
    else
        preferences[owner] = selected
    end
    length(preferences) <= session.limits.max_semantic_ids ||
        throw(ServiceError("RESOURCE_TOO_LARGE", "Too many symbol preferences for this session."))
    views = Set(p.identity.id for p in project.graphs.view_projections if p.semantic_owner.value == owner)
    affected = sort!(unique([d.view.value for d in project.drawings.projections if d.semantic_projection in views]))
    result = merge(_drafting_study_description(project; writable = session.inline_updates), Dict{String,Any}(
        "status" => "accepted", "base_revision" => request["base_revision"],
        "revision" => string(session.revision_number), "issues" => Any[],
        "affected_model_paths" => String[], "affected_view_ids" => affected,
        "invalidated_result_ids" => String[], "drawing_revision" => drafting_revision(session),
        "project_id" => request["project_id"], "modified" => session.revision.resolved_hash != session.saved_resolved_hash,
        "can_undo" => !isempty(session.history.undo), "can_redo" => !isempty(session.history.redo),
        "drawing_scene" => _drafting_scene(project, session.view, session.limits; feeder = _current_feeder_display(session), conventions = preferences)))
    _bounded_drafting_response(session, result)
    session.symbol_conventions = preferences
    return result
end

function _drafting_inspection_edit(session::DraftingSession, request, operation)
    revision = string(session.revision_number)
    request["base_revision"] == revision || return Dict{String,Any}(
        "status" => "conflict", "base_revision" => request["base_revision"],
        "revision" => revision, "issues" => Any[])
    session.inline_updates || throw(ServiceError("INSPECTOR_EDIT_UNAVAILABLE",
        "This drawing exposes equipment inspection without engineering edits."))
    asset_id = request["asset_id"]
    get(request, "asset_ids", [asset_id]) == [asset_id] &&
        _drafting_rating_asset_is_visible(session, asset_id) || throw(ServiceError(
            "INSPECTOR_EDIT_UNAVAILABLE", "Choose one registered asset in the active drawing."))
    attributes = Dict{String,Any}()
    owners = String[]
    if operation == "inspector.change_rating"
        edits = request["edits"]
        asset = AIMORAProject.canonical_asset(session.revision.project,AIMORAProject.ProjectId(asset_id))
        fixed = !isempty(_fixed_port_models(asset))
        if !isnothing(AIMORAProject.terminal_kind(asset)) && !isempty(edits) &&
                all(e -> startswith(e["path"],"terminal."),edits)
            attributes["terminal_inputs"] = edits
        elseif !isempty(edits) && all(e -> e["path"] in ("model.id", "model.version") || startswith(e["path"], "nameplate.") ||
                (fixed && startswith(e["path"],"rating.")), edits)
            attributes["model_inputs"] = edits
        else
            length(edits) == 1 || throw(ServiceError("INSPECTOR_EDIT_UNAVAILABLE",
                "Edit one declared engineering value at a time."))
            edit = only(edits)
            edit["path"] == "drawing.convention" && return _set_drawing_convention!(session, request, edit)
            rename = edit["path"] in ("asset.name", "asset.display_name")
            (rename || startswith(edit["path"], "rating.")) && edit["value"] isa AbstractString &&
                isempty(get(edit, "display_unit", "")) || throw(ServiceError(
                    "INSPECTOR_EDIT_UNAVAILABLE", "Use the declared engineering value in its fixed unit."))
            if rename
                attributes[edit["path"] == "asset.name" ? "designator" : "display_name"] = edit["value"]
            else
                attributes["rating"] = edit["value"]
                attributes["field"] = chop(edit["path"]; head = length("rating."), tail = 0)
            end
        end
        push!(owners, asset_id)
    else
        entries = operation == "edit.undo" ? session.history.undo : session.history.redo
        _drafting_rating_history_available(entries, asset_id) || throw(ServiceError(
            "INSPECTOR_EDIT_UNAVAILABLE", "There is no retained rating edit for this asset in that direction."))
    end
    updated = _commit_drafting!(session, Dict{String,Any}(
        "base_revision" => drafting_revision(session), "transaction_id" => string(uuid4()),
        "operation" => operation, "semantic_ids" => owners, "points" => Any[],
        "attributes" => attributes))
    if updated["status"] != "accepted"
        return Dict{String,Any}("status" => updated["status"], "base_revision" => revision,
            "revision" => string(session.revision_number), "issues" => updated["issues"])
    end
    project = session.revision.project
    affected = Set(view.identity.id for view in project.graphs.view_projections
        if view.semantic_owner.value == asset_id)
    views = sort!(unique([drawing.view.value for drawing in project.drawings.projections
        if drawing.semantic_projection in affected]))
    return merge(_drafting_study_description(project; writable = session.inline_updates), Dict{String,Any}(
        "status" => "accepted", "base_revision" => revision,
        "revision" => string(session.revision_number), "issues" => updated["issues"],
        "affected_model_paths" => [asset_id], "affected_view_ids" => views,
        "invalidated_result_ids" => String[],
        "drawing_revision" => updated["revision"], "project_id" => request["project_id"],
        "modified" => updated["modified"], "can_undo" => updated["can_undo"], "can_redo" => updated["can_redo"],
        "equipment" => updated["equipment"], "drawing_scene" => updated["drawing_scene"]))
end

function _drafting_inspection_provider(session::DraftingSession)
    return InspectionProvider(; describe = identity -> _drafting_inspection_document(session, identity),
        commit = request -> _drafting_inspection_edit(session, request, "inspector.change_rating"),
        undo = request -> _drafting_inspection_edit(session, request, "edit.undo"),
        redo = request -> _drafting_inspection_edit(session, request, "edit.redo"))
end
