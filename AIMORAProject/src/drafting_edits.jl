export DraftingEditPlan, plan_drafting_edit, plan_drafting_translation, apply_drafting_edit!
export plan_drafting_rectangle
export plan_drafting_copy
export plan_drafting_scale
export resolve_drafting_cartesian
export plan_drafting_command_replay
export plan_drafting_ellipse_axis

"""Replace one ellipse axis endpoint without moving its center or other axis."""
function plan_drafting_ellipse_axis(project::CanonicalProject, action::ProjectId,
    view_id::ProjectId, selection::AbstractVector{ProjectId}, axis_index::Int,
    destination::DrawingCoordinate)
    length(selection) == 1 || _semantic_fail(:invalid_drafting_ellipse_selection,
        "Choose exactly one independent drafting ellipse.")
    axis_index in (-2, -1, 1, 2) || _semantic_fail(:invalid_drafting_ellipse_axis,
        "Choose either endpoint of the first or second ellipse axis.")
    ellipse = _require_drafting_record(drawing_record(project.drawings, only(selection)))
    ellipse isa DrawingEntity && ellipse.kind == ProjectId("entity.ellipse") &&
        isnothing(ellipse.block_definition) && length(ellipse.points) in (2, 3) ||
        _semantic_fail(:unsupported_drafting_ellipse_axis,
            "Axis edits require an independent drafting ellipse.")
    ellipse.container == view_id || _semantic_fail(:cross_view_drafting_ellipse_axis,
        "Edit an ellipse in the active drawing view only.")
    points = length(ellipse.points) == 2 ? _drafting_ellipse_axis_points(ellipse.points...) :
        collect(ellipse.points)
    destination = axis_index < 0 ?
        _scaled_drafting_point(destination, points[1], parse_exact_decimal("-1")) : destination
    endpoint_index = abs(axis_index) + 1
    points[endpoint_index] != destination || _semantic_fail(:unchanged_drafting_ellipse_axis,
        "The ellipse axis destination must differ from its current position.")
    points[endpoint_index] = destination
    drawing_ellipse_display_points(points...; segments_per_ellipse = 8)
    replacement = DrawingEntity(ellipse.identity, ellipse.container, ellipse.layer,
        ellipse.kind, points, ellipse.provenance; style = ellipse.style)
    return plan_drafting_edit(project, action; replacements = [replacement])
end

"""Replan a retained drawing-only command batch against the current canonical project."""
function plan_drafting_command_replay(project::CanonicalProject, action::ProjectId, commands)
    projections = [command.patch.record for command in commands
        if command.patch isa ReplaceDrawingRecordPatch && command.patch.record isa DrawingProjection]
    if !isempty(projections)
        length(projections) == 1 || _semantic_fail(:invalid_projection_history,
            "Drawing history may move only one electrical projection at a time.")
        projection = only(projections)
        return length(commands) == 1 ? plan_projection_edit(project, action, projection) :
            _plan_projection_history(project, action, commands, projection)
    end
    if length(commands) == 1
        patch = only(commands).patch
        if patch isa ReplaceDrawingRecordPatch && patch.record isa DrawingRoute &&
            !isnothing(patch.record.semantic_connection)
            return _plan_conductor_route_shape(project, action, patch.record)
        end
    end
    additions = CanonicalDrawingRecord[]
    replacements = CanonicalDrawingRecord[]
    removals = ProjectId[]
    for command in commands
        patch = command.patch
        if patch isa AddDrawingRecordPatch
            push!(additions, patch.record)
        elseif patch isa ReplaceDrawingRecordPatch
            push!(replacements, patch.record)
        elseif patch isa RemoveDrawingRecordPatch
            push!(removals, patch.owner)
        else
            _semantic_fail(:non_drafting_history, "Drafting history may replay only drawing record patches.")
        end
    end
    return plan_drafting_edit(project, action; additions, replacements, removals,
        allow_layer_changes = true, allow_style_changes = true, allow_block_changes = true,
        allow_group_changes = true, allow_selection_set_changes = true,
        allow_link_changes = true, allow_bound_label_changes = true)
end

"""Resolve an absolute or relative Cartesian literal using exact decimal coordinates."""
function resolve_drafting_cartesian(input::AbstractString, anchor::DrawingCoordinate)
    text = strip(input)
    relative = startswith(text, "@")
    coordinates = split(relative ? text[2:end] : text, ','; keepempty = true)
    length(coordinates) == 2 || _semantic_fail(:invalid_drafting_coordinate, "Cartesian input requires x,y")
    point = DrawingCoordinate(parse_exact_decimal(strip(coordinates[1])),
        parse_exact_decimal(strip(coordinates[2])))
    return relative ? _translated_drafting_point(anchor, point) : point
end

export plan_drafting_rotation

function _scaled_drafting_coordinate(value::ExactDecimal, pivot::ExactDecimal, factor::ExactDecimal)
    delta = _drafting_coordinate_sum(value, ExactDecimal(-pivot.coefficient, pivot.exponent))
    return _drafting_coordinate_sum(pivot,
        ExactDecimal(delta.coefficient * factor.coefficient, delta.exponent + factor.exponent))
end

function _rotated_drafting_point(point::DrawingCoordinate, pivot::DrawingCoordinate,
    cosine::ExactDecimal, sine::ExactDecimal)
    dx = _drafting_coordinate_sum(point.x, ExactDecimal(-pivot.x.coefficient, pivot.x.exponent))
    dy = _drafting_coordinate_sum(point.y, ExactDecimal(-pivot.y.coefficient, pivot.y.exponent))
    x = _drafting_coordinate_sum(_scaled_drafting_coordinate(dx, ExactDecimal(0, 0), cosine),
        ExactDecimal(-_scaled_drafting_coordinate(dy, ExactDecimal(0, 0), sine).coefficient,
            _scaled_drafting_coordinate(dy, ExactDecimal(0, 0), sine).exponent))
    y = _drafting_coordinate_sum(_scaled_drafting_coordinate(dx, ExactDecimal(0, 0), sine),
        _scaled_drafting_coordinate(dy, ExactDecimal(0, 0), cosine))
    return _translated_drafting_point(pivot, DrawingCoordinate(x, y))
end

"""Rotate selected drafting geometry and unbound label anchors about an exact pivot."""
function plan_drafting_rotation(project::CanonicalProject, action::ProjectId,
    selection::AbstractVector{ProjectId}, pivot::DrawingCoordinate, degrees::ExactDecimal)
    0 < length(selection) <= 100_000 && length(unique(selection)) == length(selection) ||
        _semantic_fail(:invalid_drafting_selection, "rotation requires distinct selected drafting records")
    cosine, sine = _drafting_rotation_coefficients(degrees)
    cosine != parse_exact_decimal("1") || !iszero(sine.coefficient) ||
        _semantic_fail(:unchanged_drafting_rotation, "rotation angle has no effect")
    replacements = CanonicalDrawingRecord[]
    for id in sort!(collect(selection); by = id -> id.value)
        record = _require_drafting_record(drawing_record(project.drawings, id))
        if record isa DrawingEntity && isnothing(record.block_definition)
            points = record.kind == ProjectId("entity.ellipse") && length(record.points) == 2 &&
                !iszero(cosine.coefficient) && !iszero(sine.coefficient) ?
                _drafting_ellipse_axis_points(record.points...) : record.points
            push!(replacements, DrawingEntity(record.identity, record.container, record.layer, record.kind,
                [_rotated_drafting_point(point, pivot, cosine, sine) for point in points],
                record.provenance; style = record.style))
        elseif record isa DrawingRoute
            push!(replacements, DrawingRoute(record.identity, record.view, record.layer,
                [_rotated_drafting_point(point, pivot, cosine, sine) for point in record.points],
                record.provenance; style = record.style))
        elseif record isa DrawingLabel && isnothing(record.bound_owner)
            push!(replacements, DrawingLabel(record.identity, record.view, record.layer,
                _rotated_drafting_point(record.anchor, pivot, cosine, sine), record.text,
                record.provenance; style = record.style, bound_owner = record.bound_owner,
                bound_field = record.bound_field))
        else
            _semantic_fail(:unsupported_drafting_rotation,
                "block instances require their dedicated rotation transforms")
        end
    end
    return plan_drafting_edit(project, action; replacements)
end

function _scaled_drafting_point(point::DrawingCoordinate, pivot::DrawingCoordinate, factor::ExactDecimal)
    return DrawingCoordinate(_scaled_drafting_coordinate(point.x, pivot.x, factor),
        _scaled_drafting_coordinate(point.y, pivot.y, factor))
end

function _scaled_drafting_point(point::DrawingCoordinate, pivot::DrawingCoordinate,
    horizontal_scale::ExactDecimal, vertical_scale::ExactDecimal)
    return DrawingCoordinate(_scaled_drafting_coordinate(point.x, pivot.x, horizontal_scale),
        _scaled_drafting_coordinate(point.y, pivot.y, vertical_scale))
end

"""Scale drafting geometry about an exact pivot without changing physical owners or lineweights."""
function plan_drafting_scale(
    project::CanonicalProject, action::ProjectId, selection::AbstractVector{ProjectId},
    pivot::DrawingCoordinate, factor::Union{ExactDecimal,NTuple{2,ExactDecimal}},
)
    horizontal_scale, vertical_scale = factor isa ExactDecimal ? (factor, factor) : factor
    horizontal_scale.coefficient > 0 && vertical_scale.coefficient > 0 ||
        _semantic_fail(:invalid_drafting_scale, "both scale factors must be positive")
    0 < length(selection) <= 100_000 || _semantic_fail(
        :invalid_drafting_batch_size, "drafting selection requires one to 100000 records",
    )
    replacements = CanonicalDrawingRecord[]
    additions = DrawingStyle[]
    text_styles = Dict{Tuple{ProjectId,Union{Nothing,ProjectId}},ProjectId}()
    for id in sort!(collect(selection); by = id -> id.value)
        record = _require_drafting_record(drawing_record(project.drawings, id))
        if record isa DrawingEntity && isnothing(record.block_definition)
            record.kind == ProjectId("entity.circle") && horizontal_scale != vertical_scale &&
                _semantic_fail(:nonuniform_drafting_circle_scale,
                    "A circle requires equal axis factors; use an explicit ellipse for independent axes.")
            record.kind == ProjectId("entity.arc") && horizontal_scale != vertical_scale &&
                _semantic_fail(:nonuniform_drafting_arc_scale,
                    "A circular arc requires equal axis factors; elliptical arcs are not yet represented.")
            push!(replacements, DrawingEntity(record.identity, record.container, record.layer, record.kind,
                [_scaled_drafting_point(point, pivot, horizontal_scale, vertical_scale) for point in record.points],
                record.provenance; style = record.style))
        elseif record isa DrawingRoute
            push!(replacements, DrawingRoute(record.identity, record.view, record.layer,
                [_scaled_drafting_point(point, pivot, horizontal_scale, vertical_scale) for point in record.points],
                record.provenance; style = record.style))
        elseif record isa DrawingLabel
            horizontal_scale == vertical_scale || _semantic_fail(
                :nonuniform_drafting_text_scale, "Text scaling requires equal axis factors to preserve glyph proportions.")
            owner = drawing_record(project.drawings, record.view)
            owner isa Union{DrawingView,DrawingBlockDefinition} || _semantic_fail(
                :invalid_drafting_text_container, "Text must belong to a drawing view or block definition.")
            document = owner.document
            style_id = get!(text_styles, (document, record.style)) do
                original = isnothing(record.style) ? nothing : drawing_record(project.drawings, record.style)
                isnothing(original) || (original isa DrawingStyle && original.document == document) ||
                    _semantic_fail(:invalid_drawing_style, "Text style must belong to its drawing document.")
                properties = isnothing(original) ? DrawingStyleProperty[] : collect(original.properties)
                size_name = ProjectId("property.font_point_size")
                size_index = findfirst(property -> property.name == size_name, properties)
                size = isnothing(size_index) ? parse_exact_decimal("10") : properties[size_index].value
                size isa ExactDecimal || _semantic_fail(
                    :invalid_drawing_font_size, "Font size must be an exact decimal in points.")
                scaled_size = ExactDecimal(size.coefficient * horizontal_scale.coefficient,
                    size.exponent + horizontal_scale.exponent)
                scaled_size.coefficient > 0 &&
                    !isless(exact_rational(parse_exact_decimal("1000")), exact_rational(scaled_size)) ||
                    _semantic_fail(:invalid_drawing_font_size, "Scaled font size must be positive and at most 1000 points.")
                filter!(property -> property.name != size_name, properties)
                push!(properties, DrawingStyleProperty(size_name, scaled_size))
                candidate = DrawingStyle(ObjectIdentity(ProjectId(action.value * ".text_style" *
                    string(length(additions) + 1))), document, "Scaled text",
                    isnothing(original) ? DrawingTextStyle : original.kind, properties,
                    isnothing(original) ? record.provenance : original.provenance)
                for existing in Iterators.flatten((project.drawings.styles, additions))
                    existing.document == candidate.document && existing.kind == candidate.kind &&
                        existing.properties == candidate.properties && existing.provenance == candidate.provenance &&
                        return existing.identity.id
                end
                push!(additions, candidate)
                return candidate.identity.id
            end
            push!(replacements, DrawingLabel(record.identity, record.view, record.layer,
                _scaled_drafting_point(record.anchor, pivot, horizontal_scale), record.text,
                record.provenance; style = style_id))
        else
            _semantic_fail(:unsupported_drafting_scale, "Block instances require their dedicated transformations.")
        end
    end
    return plan_drafting_edit(project, action; additions, replacements, allow_style_changes = true)
end

function _copied_drafting_record(record::DrawingEntity, identity::ObjectIdentity)
    return DrawingEntity(identity, record.container, record.layer, record.kind,
        collect(record.points), record.provenance; style = record.style,
        block_definition = record.block_definition)
end

function _copied_drafting_record(record::DrawingRoute, identity::ObjectIdentity)
    return DrawingRoute(identity, record.view, record.layer, collect(record.points),
        record.provenance; style = record.style)
end

function _copied_drafting_record(record::DrawingLabel, identity::ObjectIdentity)
    return DrawingLabel(identity, record.view, record.layer, record.anchor, record.text,
        record.provenance; style = record.style)
end

"""Copy selected drafting records with fresh identities and an exact base-to-destination displacement."""
function plan_drafting_copy(
    project::CanonicalProject, action::ProjectId, selection::AbstractVector{ProjectId},
    start::DrawingCoordinate, destination::DrawingCoordinate,
)
    0 < length(selection) <= 100_000 || _semantic_fail(
        :invalid_drafting_batch_size, "drafting selection requires one to 100000 records",
    )
    length(unique(selection)) == length(selection) || _semantic_fail(
        :duplicate_drafting_target, "a copy selection may address each identity only once",
    )
    delta = DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-start.x.coefficient, start.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-start.y.coefficient, start.y.exponent)),
    )
    additions = CanonicalDrawingRecord[]
    for (index, id) in enumerate(sort!(collect(selection); by = id -> id.value))
        record = _require_drafting_record(drawing_record(project.drawings, id))
        translated = _translated_drafting_record(record, delta)
        identity = ObjectIdentity(ProjectId(action.value * ".copy" * string(index)))
        push!(additions, _copied_drafting_record(translated, identity))
    end
    return plan_drafting_edit(project, action; additions)
end

"""Create an axis-aligned drafting rectangle from two exact opposite corners."""
function plan_drafting_rectangle(
    project::CanonicalProject, action::ProjectId, identity::ObjectIdentity,
    view::ProjectId, layer::ProjectId, first::DrawingCoordinate,
    second::DrawingCoordinate, provenance::ProvenanceSource,
)
    first_x, second_x = exact_rational(first.x), exact_rational(second.x)
    first_y, second_y = exact_rational(first.y), exact_rational(second.y)
    (first_x < second_x || second_x < first_x) &&
        (first_y < second_y || second_y < first_y) || _semantic_fail(
            :degenerate_drafting_rectangle, "rectangle width and height must both be nonzero",
        )
    left, right = first_x < second_x ? (first.x, second.x) : (second.x, first.x)
    top, bottom = first_y < second_y ? (first.y, second.y) : (second.y, first.y)
    entity = DrawingEntity(identity, view, layer, ProjectId("entity.rectangle"),
        [DrawingCoordinate(left, top), DrawingCoordinate(right, top),
         DrawingCoordinate(right, bottom), DrawingCoordinate(left, bottom)], provenance)
    return plan_drafting_edit(project, action; additions = [entity])
end

"""A validated drawing-only command batch against one exact canonical project."""
struct DraftingEditPlan
    base_hash::ContentDigest
    commands::CanonicalList{ProjectCommand}
    changed_owners::CanonicalList{ProjectId}
    invalidations::CanonicalList{DependencyInvalidation}
    base_project::Union{Nothing,CanonicalProject}

    # Preserve manually constructed plans: they still require a complete base hash check.
    function DraftingEditPlan(base_hash::ContentDigest,
        commands::CanonicalList{ProjectCommand}, changed_owners::CanonicalList{ProjectId},
        invalidations::CanonicalList{DependencyInvalidation})
        return new(base_hash, commands, changed_owners, invalidations, nothing)
    end

    # The immutable snapshot and its digest are captured together, never supplied separately.
    function DraftingEditPlan(project::CanonicalProject,
        commands::CanonicalList{ProjectCommand}, changed_owners::CanonicalList{ProjectId},
        invalidations::CanonicalList{DependencyInvalidation})
        return new(project_resolved_hash(project), commands, changed_owners, invalidations, project)
    end
end

function _require_drafting_record(record::CanonicalDrawingRecord)
    admitted = record isa DrawingEntity ||
        (record isa DrawingRoute && isnothing(record.semantic_connection)) ||
        (record isa DrawingLabel && isnothing(record.bound_owner))
    admitted || _semantic_fail(
        :non_drafting_selection,
        "drafting edits require geometry, unbound routes, or unbound labels",
    )
    return record
end

"""Plan one atomic drafting batch; each stable identity may appear only once."""
function plan_drafting_edit(
    project::CanonicalProject,
    action::ProjectId;
    additions::AbstractVector{<:CanonicalDrawingRecord} = CanonicalDrawingRecord[],
    replacements::AbstractVector{<:CanonicalDrawingRecord} = CanonicalDrawingRecord[],
    removals::AbstractVector{ProjectId} = ProjectId[],
    allow_layer_changes::Bool = false,
    allow_style_changes::Bool = false,
    allow_block_changes::Bool = false,
    allow_group_changes::Bool = false,
    allow_selection_set_changes::Bool = false,
    allow_link_changes::Bool = false,
    allow_bound_label_changes::Bool = false,
)
    require_record(record) = (allow_layer_changes && record isa DrawingLayer) ||
        (allow_style_changes && record isa DrawingStyle) ||
        (allow_block_changes && record isa DrawingBlockDefinition) ||
        (allow_group_changes && record isa DrawingGroup) ||
        (allow_selection_set_changes && record isa DrawingSelectionSet) ||
        (allow_link_changes && record isa DrawingLink) ||
        (allow_bound_label_changes && record isa DrawingLabel && !isnothing(record.bound_owner)) ? record :
        _require_drafting_record(record)
    count = length(additions) + length(replacements) + length(removals)
    0 < count <= 100_000 || _semantic_fail(
        :invalid_drafting_batch_size, "drafting batches require one to 100000 records",
    )
    ids = ProjectId[]
    patches = ProjectPatch[]
    for record in additions
        require_record(record)
        push!(ids, record.identity.id)
        push!(patches, AddDrawingRecordPatch(record))
    end
    for record in replacements
        require_record(record)
        original = require_record(drawing_record(project.drawings, record.identity.id))
        typeof(original) == typeof(record) || _semantic_fail(
            :drafting_record_type_change, "replacement must preserve the drawing record type",
        )
        push!(ids, record.identity.id)
        push!(patches, ReplaceDrawingRecordPatch(record))
    end
    for id in removals
        require_record(drawing_record(project.drawings, id))
        push!(ids, id)
        push!(patches, RemoveDrawingRecordPatch(id))
    end
    length(unique(ids)) == count || _semantic_fail(
        :duplicate_drafting_target, "a drafting batch may address each identity only once",
    )
    # Stable ordering makes selection enumeration irrelevant to replay identity.
    order = sortperm(ids; by = id -> id.value)
    commands = ProjectCommand[
        _semantic_sld_command(action, index, "drafting", patches[position])
        for (index, position) in enumerate(order)
    ]
    working = project
    effects = CommandEffect[]
    for command in commands
        working, effect = _apply_command(working, command)
        push!(effects, effect)
    end
    verified_project(working)
    project_physics_hash(working) == project_physics_hash(project) || _semantic_fail(
        :drafting_physics_change, "drafting commands must preserve physical project identity",
    )
    return DraftingEditPlan(
        project,
        CanonicalList{ProjectCommand}(commands),
        CanonicalList{ProjectId}(_unique_changed_owners(effects)),
        CanonicalList{DependencyInvalidation}(_unique_invalidations(effects)),
    )
end

function _drafting_coordinate_sum(left::ExactDecimal, right::ExactDecimal)
    iszero(right.coefficient) && return left
    iszero(left.coefficient) && return right
    exponent = min(left.exponent, right.exponent)
    coefficient = left.coefficient * big(10)^(left.exponent - exponent) +
        right.coefficient * big(10)^(right.exponent - exponent)
    return ExactDecimal(coefficient, exponent)
end

_translated_drafting_point(point::DrawingCoordinate, delta::DrawingCoordinate) =
    DrawingCoordinate(
        _drafting_coordinate_sum(point.x, delta.x),
        _drafting_coordinate_sum(point.y, delta.y),
    )

function _translated_drafting_record(record::DrawingEntity, delta::DrawingCoordinate)
    return DrawingEntity(
        record.identity, record.container, record.layer, record.kind,
        [_translated_drafting_point(point, delta) for point in record.points],
        record.provenance; style = record.style, block_definition = record.block_definition,
    )
end

function _translated_drafting_record(record::DrawingRoute, delta::DrawingCoordinate)
    return DrawingRoute(
        record.identity, record.view, record.layer,
        [_translated_drafting_point(point, delta) for point in record.points],
        record.provenance; style = record.style,
    )
end

function _translated_drafting_record(record::DrawingLabel, delta::DrawingCoordinate)
    return DrawingLabel(
        record.identity, record.view, record.layer,
        _translated_drafting_point(record.anchor, delta), record.text,
        record.provenance; style = record.style,
    )
end

"""Translate selected drafting records in exact base-ten coordinates, preserving bindings and styles."""
function plan_drafting_translation(
    project::CanonicalProject,
    action::ProjectId,
    selection::AbstractVector{ProjectId},
    delta::DrawingCoordinate,
)
    0 < length(selection) <= 100_000 || _semantic_fail(
        :invalid_drafting_batch_size, "drafting selection requires one to 100000 records",
    )
    replacements = CanonicalDrawingRecord[
        _translated_drafting_record(
            _require_drafting_record(drawing_record(project.drawings, id)), delta,
        ) for id in selection
    ]
    return plan_drafting_edit(project, action; replacements)
end

"""Apply a validated drafting batch through the canonical transaction and undo machinery."""
function plan_drafting_translation(
    project::CanonicalProject, action::ProjectId, selection::AbstractVector{ProjectId},
    start::DrawingCoordinate, destination::DrawingCoordinate,
)
    delta = DrawingCoordinate(
        _drafting_coordinate_sum(destination.x, ExactDecimal(-start.x.coefficient, start.x.exponent)),
        _drafting_coordinate_sum(destination.y, ExactDecimal(-start.y.coefficient, start.y.exponent)),
    )
    return plan_drafting_translation(project, action, selection, delta)
end

"""Apply a validated drafting batch through the canonical transaction and undo machinery."""
function apply_drafting_edit!(transaction::ProjectTransaction, plan::DraftingEditPlan)
    (transaction.working === plan.base_project ||
        project_resolved_hash(transaction.working) == plan.base_hash) || _semantic_fail(
        :drafting_edit_base_mismatch, "drafting plan does not match the transaction working state",
    )
    for command in plan.commands
        apply!(transaction, command)
    end
    validate!(transaction)
    return transaction
end

"""Translate presentation coordinates exactly, without changing engineering state."""
translate_drawing_coordinate(point::DrawingCoordinate, delta::DrawingCoordinate) =
    _translated_drafting_point(point, delta)
