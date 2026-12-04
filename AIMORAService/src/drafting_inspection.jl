# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
const _DraftingInspection = AIMORA.InspectionCore

function _drafting_inspection_document(session::DraftingSession, identity)
    project = session.revision.project
    identity["view_id"] == session.view.value || throw(ServiceError(
        "INSPECTOR_SCHEMA_UNAVAILABLE", "Choose equipment in the active drawing view."))
    asset_id = identity["asset_id"]
    get(identity, "asset_ids", [asset_id]) == [asset_id] || throw(ServiceError(
        "INSPECTOR_SCHEMA_UNAVAILABLE", "Choose one registered equipment asset to inspect."))
    projection_id = identity["projection_id"]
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
        ("asset.type", "Equipment type", equipment_class)]
    if !isnothing(asset.catalog)
        target = asset.catalog.catalog.target
        catalogue_id = target isa AIMORAProject.LocalReferenceTarget ? target.id.value : target.id.uri
        push!(general, ("asset.catalogue", "Catalogue entry", catalogue_id))
    end
    terminals = [port.identity.id.value for port in project.graphs.ports if port.owner == asset.identity.id]
    ratings = Tuple{String,String,String}[]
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
        push!(ratings, ("rating." * name, name, string(text, " ", quantity.unit.value)))
    end
    fields = Dict(
        "general" => general,
        "connections_terminals" => [("asset.terminals", "Canonical terminals", join(terminals, ", "))],
        "drawing_view" => [("drawing.projection", "Projection ID", projection_id),
            ("drawing.view", "Drawing view", session.view.value)],
        "provenance_audit" => [("asset.provenance", "Source", asset.provenance.citation)],
    )
    isempty(ratings) || (fields["ratings"] = ratings)
    sections = _DraftingInspection.InspectionSection[]
    values = Dict{String,String}()
    for section in _DraftingInspection.INSPECTION_SECTION_IDS
        title = uppercasefirst(replace(section, '_' => ' '))
        entries = get(fields, section, nothing)
        if isnothing(entries)
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title,
                available = false, unavailable_reason = "This drawing does not provide an inspection adapter for this section."))
        else
            definitions = [_DraftingInspection.InspectionField(; path, label, kind = :text, read_only = true)
                for (path, label, _) in entries]
            merge!(values, Dict(path => value for (path, _, value) in entries))
            push!(sections, _DraftingInspection.InspectionSection(; id = section, title, fields = definitions))
        end
    end
    schema = _DraftingInspection.InspectionSchema(; equipment_class, sections)
    target = _DraftingInspection.InspectionIdentity(; project_id = identity["project_id"],
        asset_id, projection_id, view_id = session.view.value,
        equipment_class)
    return _DraftingInspection.inspection_document(
        _DraftingInspection.InspectionSession(target, schema, values; revision = session.revision_number))
end

function _drafting_inspection_provider(session::DraftingSession)
    unavailable(_) = throw(ServiceError("INSPECTOR_EDIT_UNAVAILABLE",
        "This drawing exposes equipment inspection without engineering edits."))
    return InspectionProvider(; describe = identity -> _drafting_inspection_document(session, identity),
        commit = unavailable, undo = unavailable, redo = unavailable)
end
