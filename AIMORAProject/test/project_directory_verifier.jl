# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using AIMORAProject

length(ARGS) == 3 || error("Expected project directory, physical hash and view hash")
opened = open_project(ARGS[1])
isnothing(opened.value) && error("Directory verification failed: $(opened.diagnostics)")
project = opened.value.project
validate_project(project)
project_physics_hash(project).sha256 == ARGS[2] || error("Physical identity changed")
project_view_hash(project).sha256 == ARGS[3] || error("View identity changed")
port = only(project.graphs.ports)
node = only(project.graphs.nodes)
connection = only(project.graphs.physical_connections)
port.identity.id == ProjectId("terminal.source") || error("Terminal identity changed")
port.owner == ProjectId("component.source") || error("Terminal owner changed")
node.identity.id == ProjectId("node.bus") || error("Node identity changed")
connection.port == port.identity.id && connection.node == node.identity.id ||
    error("Terminal connectivity changed")
length(connection.mappings) == 2 || error("Carrier mapping was lost")
println("PROJECT_DIRECTORY_VERIFIED")
