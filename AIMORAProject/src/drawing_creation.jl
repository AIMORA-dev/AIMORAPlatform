# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export new_drawing_project
export plan_drawing_sheet_creation, plan_drawing_sheet_reorder

"""Create an empty verified model-space drawing with caller-owned metadata and schema registrations."""
function new_drawing_project(metadata::ProjectMetadata, registry::SemanticSchemaRegistry,
    units::UnitRegistry = UnitRegistry();
    semantic_view::Union{Nothing,ProjectId} = nothing,
    records::AbstractVector{CanonicalRecord} = CanonicalRecord[])
    document_id = ProjectId(metadata.identity.id.value * ".drawing")
    view_id = ProjectId(metadata.identity.id.value * ".model")
    layer_id = ProjectId(metadata.identity.id.value * ".layer.default")
    source = metadata.provenance
    document = DrawingDocument(ObjectIdentity(document_id), metadata.name, [view_id], ProjectId[], source)
    view = DrawingView(ObjectIdentity(view_id), document_id, "Model", DrawingModelSpace, source; semantic_view)
    layer = DrawingLayer(ObjectIdentity(layer_id), document_id, "Default", source)
    drawings = DrawingWorkspace(documents = [document], views = [view], layers = [layer])
    project = CanonicalProject(metadata, registry, units, records, SemanticGraphs(),
        AssetLibrary(), HierarchyModel(), ControlSystem(), EventScenarioModel(), OrchestrationModel(),
        ProjectUnverified, drawings)
    return verified_project(project)
end

function _sheet_document(project::CanonicalProject, view_id::ProjectId)
    view = drawing_record(project.drawings, view_id)
    view isa DrawingView || _semantic_fail(:invalid_drawing_view, "Choose a drawing view.")
    return drawing_record(project.drawings, view.document)::DrawingDocument
end

"""Plan one reversible addition of a paper view and sheet to the active document."""
function plan_drawing_sheet_creation(project::CanonicalProject, action::ProjectId, view_id::ProjectId,
    name::AbstractString, width::ExactDecimal, height::ExactDecimal)
    document = _sheet_document(project, view_id)
    normalized = strip(_drawing_text(name, "sheet name"))
    any(id -> lowercase(drawing_record(project.drawings, id).name) == lowercase(normalized),
        document.sheets) && _semantic_fail(:duplicate_drawing_sheet_name,
        "Sheet names must be distinct within a document.")
    document_id = document.identity.id
    paper = DrawingView(ObjectIdentity(ProjectId(action.value * ".paper_view")), document_id,
        normalized, DrawingPaperSpace, document.provenance)
    sheet = DrawingSheet(ObjectIdentity(ProjectId(action.value * ".sheet")), document_id,
        paper.identity.id, normalized, width, height, document.provenance)
    replacement = DrawingDocument(document.identity, document.name,
        [collect(document.views); paper.identity.id], [collect(document.sheets); sheet.identity.id],
        document.provenance)
    return _semantic_sld_plan(project, [
        _semantic_sld_command(action, 1, "paper_view", AddDrawingRecordPatch(paper)),
        _semantic_sld_command(action, 2, "sheet", AddDrawingRecordPatch(sheet)),
        _semantic_sld_command(action, 3, "document", ReplaceDrawingRecordPatch(replacement)),
    ]; physical_topology_changed = false)
end

"""Plan a new order for the same stable sheets in the active document."""
function plan_drawing_sheet_reorder(project::CanonicalProject, action::ProjectId, view_id::ProjectId,
    order::AbstractVector{ProjectId})
    document = _sheet_document(project, view_id)
    length(order) == length(document.sheets) && Set(order) == Set(document.sheets) ||
        _semantic_fail(:invalid_drawing_sheet_order,
            "The new order must contain each sheet in this document exactly once.")
    order == collect(document.sheets) && return nothing
    replacement = DrawingDocument(document.identity, document.name, collect(document.views), order,
        document.provenance)
    return _semantic_sld_plan(project, [
        _semantic_sld_command(action, 1, "sheet_order", ReplaceDrawingRecordPatch(replacement)),
    ]; physical_topology_changed = false)
end
