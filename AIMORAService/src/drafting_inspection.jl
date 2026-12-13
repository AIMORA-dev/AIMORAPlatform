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
    unit == "H" && return _engineering_decimal_text(number; shift = 3) * " mH"
    unit == "F" && return _engineering_decimal_text(number; shift = 6) * " µF"
    unit == "ohm" && return _engineering_decimal_text(number) * " Ω"
    return _engineering_decimal_text(number) * " " * unit
end

function _drafting_rating_history_available(entries, asset_id)
    isempty(entries) && return false
    entry = last(entries)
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
    end
    for property in asset.common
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
                startswith(name, "electrical.") && scalar isa AIMORAProject.ExactDecimal ?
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
    return _drafting_inspection_sections(session, identity, equipment_class, fields, editable_ratings)
end

function _drafting_inspection_sections(session, identity, equipment_class, fields, editable_ratings)
    asset_id, projection_id = identity["asset_id"], identity["projection_id"]
    sections = _DraftingInspection.InspectionSection[]
    values = Dict{String,String}()
    for section in _DraftingInspection.INSPECTION_SECTION_IDS
        title = uppercasefirst(replace(section, '_' => ' '))
        entries = get(fields, section, nothing)
        if isnothing(entries)
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title,
                available = false, unavailable_reason = "This drawing does not provide an inspection adapter for this section."))
        else
            definitions = [_DraftingInspection.InspectionField(; path, label, kind = :text,
                read_only = !(path in editable_ratings))
                for (path, label, _) in entries]
            merge!(values, Dict(path => value for (path, _, value) in entries))
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title, fields = definitions))
        end
    end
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
        length(edits) == 1 || throw(ServiceError("INSPECTOR_EDIT_UNAVAILABLE",
            "Edit one declared engineering value at a time."))
        edit = only(edits)
        rename = edit["path"] == "asset.name"
        (rename || startswith(edit["path"], "rating.")) && edit["value"] isa AbstractString &&
            isempty(get(edit, "display_unit", "")) || throw(ServiceError(
                "INSPECTOR_EDIT_UNAVAILABLE", "Use the declared engineering value in its fixed unit."))
        if rename
            attributes["designator"] = edit["value"]
        else
            attributes["rating"] = edit["value"]
            attributes["field"] = chop(edit["path"]; head = length("rating."), tail = 0)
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
    return merge(_drafting_study_description(session.revision.project), Dict{String,Any}(
        "status" => "accepted", "base_revision" => revision,
        "revision" => string(session.revision_number), "issues" => updated["issues"],
        "affected_model_paths" => [asset_id], "affected_view_ids" => [session.view.value],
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
