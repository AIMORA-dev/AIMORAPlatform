# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export new_drawing_project
export plan_drawing_sheet_creation, plan_drawing_sheet_reorder
export drawing_sheet_sizes

"""ISO A-series sheet dimensions in millimetres, in portrait orientation."""
drawing_sheet_sizes() = (
    (name = "A0", width = 841, height = 1189),
    (name = "A1", width = 594, height = 841),
    (name = "A2", width = 420, height = 594),
    (name = "A3", width = 297, height = 420),
    (name = "A4", width = 210, height = 297),
)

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

export plan_drawing_viewport_creation, drawing_viewport_frame

_half_sheet_distance(value::ExactDecimal) = ExactDecimal(value.coefficient * 5, value.exponent - 1)

"""Return the centered paper clip. The viewport origin translates model zero, independently of clipping."""
function drawing_viewport_frame(sheet::DrawingSheet, viewport::DrawingViewport)
    viewport.sheet == sheet.identity.id || _semantic_fail(:invalid_viewport_sheet,
        "A model viewport must belong to this sheet.")
    inset(total, extent) = _half_sheet_distance(_drafting_coordinate_sum(total,
        ExactDecimal(-extent.coefficient, extent.exponent)))
    return (DrawingCoordinate(inset(sheet.width, viewport.width), inset(sheet.height, viewport.height)),
        viewport.width, viewport.height)
end

"""Add a centered model viewport without copying model entities into paper space."""
function plan_drawing_viewport_creation(project::CanonicalProject, action::ProjectId,
    paper::ProjectId, model::ProjectId, margin::ExactDecimal, scale::ExactDecimal,
    rotation::ExactDecimal, offset::DrawingCoordinate, layers::AbstractVector{ProjectId})
    document = _sheet_document(project, paper)
    index = findfirst(sheet -> sheet.view == paper, project.drawings.sheets)
    isnothing(index) && _semantic_fail(:invalid_viewport_sheet, "Choose a paper sheet first.")
    sheet = project.drawings.sheets[index]
    model in document.views && drawing_record(project.drawings, model).space == DrawingModelSpace ||
        _semantic_fail(:invalid_viewport_view, "Choose a model view from the same document.")
    any(item -> item.sheet == sheet.identity.id, project.drawings.viewports) &&
        _semantic_fail(:duplicate_sheet_viewport, "This sheet already contains a viewport.")
    isempty(layers) && _semantic_fail(:invalid_viewport_layer, "Choose at least one layer.")
    margin.coefficient >= 0 || _semantic_fail(:invalid_viewport_geometry, "Margins cannot be negative.")
    inset = ExactDecimal(-2 * margin.coefficient, margin.exponent)
    center = DrawingCoordinate(_half_sheet_distance(sheet.width), _half_sheet_distance(sheet.height))
    viewport = DrawingViewport(ObjectIdentity(ProjectId(action.value * ".viewport")),
        sheet.identity.id, model, _translated_drafting_point(center, offset),
        _drafting_coordinate_sum(sheet.width, inset), _drafting_coordinate_sum(sheet.height, inset),
        scale, rotation, layers, sheet.provenance)
    return _semantic_sld_plan(project, [
        _semantic_sld_command(action, 1, "viewport", AddDrawingRecordPatch(viewport)),
    ]; physical_topology_changed = false)
end

export DrawingSheetFrame, DrawingSheetRevision, DrawingTitleBlock, plan_sheet_frame, plan_sheet_title

"""Replace only the active sheet's frame while keeping its paper view, order and model intact."""
function plan_sheet_frame(project::CanonicalProject, action::ProjectId, view::ProjectId,
    frame::Union{Nothing,DrawingSheetFrame})
    return _plan_sheet_artwork(project, action, view; frame)
end

function plan_sheet_title(project::CanonicalProject, action::ProjectId, view::ProjectId,
    title::Union{Nothing,DrawingTitleBlock})
    return _plan_sheet_artwork(project, action, view; title)
end

export DrawingSheetIndex, plan_sheet_index

function plan_sheet_index(project::CanonicalProject, action::ProjectId, view::ProjectId,
    index::Union{Nothing,DrawingSheetIndex})
    return _plan_sheet_artwork(project, action, view; sheet_index = index)
end

function _plan_sheet_artwork(project, action, view; frame = missing, title = missing, sheet_index = missing)
    index = findfirst(item -> item.view == view, project.drawings.sheets)
    isnothing(index) && _semantic_fail(:invalid_sheet_view, "Choose a paper sheet to edit its artwork.")
    sheet = project.drawings.sheets[index]
    replacement = DrawingSheet(sheet.identity, sheet.document, view, sheet.name, sheet.width,
        sheet.height, sheet.provenance; frame = ismissing(frame) ? sheet.frame : frame,
        title = ismissing(title) ? sheet.title : title,
        index = ismissing(sheet_index) ? sheet.index : sheet_index)
    sheet == replacement && return nothing
    return _semantic_sld_plan(project, [
        _semantic_sld_command(action, 1, "sheet_artwork", ReplaceDrawingRecordPatch(replacement)),
    ]; physical_topology_changed = false)
end
