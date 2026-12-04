# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

const _SERIES_RLC_TYPES = (
    source = "asset.step_voltage_source",
    branch = "asset.series_rl_branch",
    capacitor = "asset.shunt_capacitor",
)
const _SERIES_RLC_STUDY = "study.series_rlc_step"
const _SERIES_RESISTANCE_PATH = FieldPath("electrical.resistance")

_series_rlc_type(name) = SemanticTypeId(NamespaceId("aimora"), ProjectId(name), v"1.0.0")

function _series_rlc_quantity(value, unit)
    value isa PhysicalValue{ScalarQuantity} &&
        value.quantity.unit == UnitId(unit) &&
        isnothing(value.quantity.base) &&
        value.quantity.value isa ExactDecimal ||
        _semantic_fail(:invalid_series_rlc_quantity, "Expected an exact declared value in $unit.")
    quantity = value.quantity.value
    quantity.coefficient > 0 ||
        _semantic_fail(:invalid_series_rlc_quantity, "The declared $unit value must be positive.")
    return quantity
end

function _series_rlc_property(asset::CanonicalAsset, field, unit)
    index = findfirst(property -> property.path == FieldPath(field), asset.common)
    isnothing(index) && _semantic_fail(:missing_series_rlc_property,
        "Equipment $(asset.identity.id.value) requires $field.")
    return _series_rlc_quantity(asset.common[index].value, unit)
end

function _circuit_device_name(project, asset)
    record = project_record(project, asset.identity.id)
    index = findfirst(field -> field.name == "name", record.fields)
    return isnothing(index) ? asset.identity.id.value : record.fields[index].value
end

function _series_rlc_terminal_node(project, asset, role)
    graphs = project.graphs
    owner = asset.identity.id
    record = project_record(project, owner)
    declared = findfirst(field -> field.name == "terminal_" * role, record.fields)
    terminal = if isnothing(declared)
        # Older prepared projects declare roles in their registered terminal bindings.
        projections = Set(item.identity.id for item in graphs.view_projections if item.semantic_owner == owner)
        candidates = Set(binding.terminal for projection in project.drawings.projections
            if projection.semantic_projection in projections for binding in projection.terminal_bindings
            if binding.visual_port == role)
        length(candidates) == 1 || _semantic_fail(:ambiguous_series_rlc_terminal,
            "$(_circuit_device_name(project, asset)) requires one declared $role terminal.")
        only(candidates)
    else
        ProjectId(record.fields[declared].value)
    end
    any(port -> port.identity.id == terminal && port.owner == owner &&
        port.domain == electrical_dc_domain(), graphs.ports) ||
        _semantic_fail(:missing_series_rlc_terminal, "$(_circuit_device_name(project, asset)) requires a DC $role terminal.")
    connected = [connection for connection in graphs.physical_connections if connection.port == terminal]
    length(connected) == 1 || _semantic_fail(:invalid_series_rlc_terminal_connection,
        "$(_circuit_device_name(project, asset)) terminal $role requires one electrical connection.")
    return only(connected).node
end

function _series_rlc_asset(project, name)
    assets = [asset for asset in project.asset_library.assets if asset.asset_type == _series_rlc_type(name)]
    length(assets) == 1 || _semantic_fail(:invalid_series_rlc_inventory,
        "The series RLC study requires exactly one $(replace(last(split(name, '.')), '_' => ' ')).")
    return only(assets)
end

_series_rlc_study_record(record) =
    record.schema.namespace == NamespaceId("aimora") &&
    record.schema.name == ProjectId(_SERIES_RLC_STUDY) && record.schema.version == v"1.0.0"

function _series_rlc_settings(project::CanonicalProject)
    studies = [record for record in project.records if _series_rlc_study_record(record)]
    length(studies) == 1 || _semantic_fail(:invalid_series_rlc_study, "Choose one declared series RLC transient.")
    study = only(studies)
    function parameter(name)
        index = findfirst(field -> field.name == name, study.fields)
        isnothing(index) && _semantic_fail(:missing_series_rlc_setting, "The study requires $name in seconds.")
        return _series_rlc_quantity(study.fields[index].value, "s")
    end
    return (timestep = parameter("timestep"), duration = parameter("duration"))
end

"""Resolve the admitted zero-state series R–L and shunt-C transient from canonical model values and connections."""
function series_rlc_study_input(project::CanonicalProject)
    settings = _series_rlc_settings(project)
    combined = any(asset -> asset.asset_type == _series_rlc_type(_SERIES_RLC_TYPES.branch),
        project.asset_library.assets)
    admitted = combined ? (_SERIES_RLC_TYPES.branch,) : ("asset.resistor", "asset.inductor", "asset.circuit_reference")
    allowed = (_SERIES_RLC_TYPES.source, _SERIES_RLC_TYPES.capacitor, admitted...)
    for asset in project.asset_library.assets
        any(name -> asset.asset_type == _series_rlc_type(name), allowed) ||
            _semantic_fail(:unsupported_series_rlc_device,
                "$(_circuit_device_name(project, asset)) is outside the supported series RLC study.")
    end
    source = _series_rlc_asset(project, _SERIES_RLC_TYPES.source)
    capacitor = _series_rlc_asset(project, _SERIES_RLC_TYPES.capacitor)
    branch = _series_rlc_asset(project, combined ? _SERIES_RLC_TYPES.branch : "asset.resistor")
    inductive = combined ? branch : _series_rlc_asset(project, "asset.inductor")
    terminal(asset, role) = _series_rlc_terminal_node(project, asset, role)
    high = terminal(source, "positive")
    ground = terminal(source, "negative")
    middle = terminal(capacitor, "bus")
    if !combined
        reference = _series_rlc_asset(project, "asset.circuit_reference")
        terminal(reference, "connection") == ground || _semantic_fail(:invalid_series_rlc_reference,
            "The circuit reference must connect to the negative source terminal.")
        junction = terminal(branch, "out")
        length(Set((high, middle, ground, junction))) == 4 &&
            junction == terminal(inductive, "in") ||
            _semantic_fail(:invalid_series_rlc_junction, "Connect the resistor output to the inductor input.")
    end
    length(Set((high, middle, ground))) == 3 &&
        high == terminal(branch, "in") && middle == terminal(inductive, "out") &&
        ground == terminal(capacitor, "return") ||
        _semantic_fail(:invalid_series_rlc_topology, "The declared terminals do not form the supported series RLC circuit.")
    length(project.graphs.ports) == (combined ? 6 : 9) &&
        length(project.graphs.nodes) == (combined ? 3 : 4) &&
        length(project.graphs.physical_connections) == length(project.graphs.ports) ||
        _semantic_fail(:invalid_series_rlc_inventory, "Remove extra ports or junctions from this series RLC circuit.")
    return (
        settings...,
        voltage = _series_rlc_property(source, "electrical.step_voltage", "V"),
        resistance = _series_rlc_property(branch, "electrical.resistance", "ohm"),
        inductance = _series_rlc_property(inductive, "electrical.inductance", "H"),
        capacitance = _series_rlc_property(capacitor, "electrical.capacitance", "F"),
        capacitor_node = middle, series_branch = inductive.identity.id, combined,
    )
end
