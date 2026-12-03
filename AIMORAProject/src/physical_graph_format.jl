# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _graph_domain_node(domain::GraphDomainIdentity)
    return _format_mapping("family" => _format_string(_enum_string(domain.family)),
        "type" => _semantic_type_node(domain.type))
end

function _graph_domain(node::AIMORAFormats.FormatNode)
    values = _mapping(node, ["family", "type"])
    return GraphDomainIdentity(_parse_enum(GraphFamily, values["family"]),
        _semantic_type(values["type"]))
end

function _carrier_node(carrier::CarrierIdentity)
    return _format_mapping("domain" => _graph_domain_node(carrier.domain),
        "name" => _format_string(carrier.name.value))
end

function _carrier(node::AIMORAFormats.FormatNode)
    values = _mapping(node, ["domain", "name"])
    return CarrierIdentity(_graph_domain(values["domain"]), ProjectId(_string(values["name"])))
end

function _physical_graph_node_node(node::GraphNode)
    return _format_mapping("identity" => _object_identity_node(node.identity),
        "domain" => _graph_domain_node(node.domain),
        "carriers" => _format_sequence(AIMORAFormats.FormatNode[_carrier_node(c) for c in node.carriers]),
        "nominal_level" => isnothing(node.nominal_level) ? _format_null() : _canonical_value_node(node.nominal_level),
        "provenance" => _provenance_node(node.provenance))
end

function _physical_graph_node(node::AIMORAFormats.FormatNode)
    values = _mapping(node, ["identity", "domain", "carriers", "nominal_level", "provenance"])
    return GraphNode(_object_identity(values["identity"]), _graph_domain(values["domain"]),
        CarrierIdentity[_carrier(c) for c in _sequence(values["carriers"])],
        _provenance(values["provenance"]);
        nominal_level = _optional(values["nominal_level"], _format_scalar_physical))
end

function _physical_port_node(port::SemanticPort)
    port.domain.family == PhysicalGraph && isnothing(port.signal_contract) ||
        _semantic_fail(:unsupported_project_port, "this profile serializes physical ports only")
    return _format_mapping("identity" => _object_identity_node(port.identity),
        "owner" => _format_string(port.owner.value), "domain" => _graph_domain_node(port.domain),
        "direction" => _format_string(_enum_string(port.direction)),
        "carriers" => _format_sequence(AIMORAFormats.FormatNode[_carrier_node(c) for c in port.carriers]),
        "nominal_level" => isnothing(port.nominal_level) ? _format_null() : _canonical_value_node(port.nominal_level),
        "provenance" => _provenance_node(port.provenance))
end

function _physical_port(node::AIMORAFormats.FormatNode)
    values = _mapping(node, ["identity", "owner", "domain", "direction", "carriers", "nominal_level", "provenance"])
    return SemanticPort(_object_identity(values["identity"]), ProjectId(_string(values["owner"])),
        _graph_domain(values["domain"]), _parse_enum(PortDirection, values["direction"]),
        CarrierIdentity[_carrier(c) for c in _sequence(values["carriers"])],
        _provenance(values["provenance"]);
        nominal_level = _optional(values["nominal_level"], _format_scalar_physical))
end

function _physical_connection_node(connection::PhysicalConnection)
    mappings = AIMORAFormats.FormatNode[_format_mapping(
        "port_carrier" => _carrier_node(mapping.port_carrier),
        "node_carrier" => _carrier_node(mapping.node_carrier)) for mapping in connection.mappings]
    return _format_mapping("identity" => _object_identity_node(connection.identity),
        "port" => _format_string(connection.port.value), "node" => _format_string(connection.node.value),
        "mappings" => _format_sequence(mappings), "provenance" => _provenance_node(connection.provenance))
end

function _physical_connection(node::AIMORAFormats.FormatNode)
    values = _mapping(node, ["identity", "port", "node", "mappings", "provenance"])
    mappings = CarrierMapping[]
    for item in _sequence(values["mappings"])
        mapping = _mapping(item, ["port_carrier", "node_carrier"])
        push!(mappings, CarrierMapping(_carrier(mapping["port_carrier"]), _carrier(mapping["node_carrier"])))
    end
    return PhysicalConnection(_object_identity(values["identity"]), ProjectId(_string(values["port"])),
        ProjectId(_string(values["node"])), mappings, _provenance(values["provenance"]))
end
