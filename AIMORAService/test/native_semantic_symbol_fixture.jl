# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
include("semantic_symbol_fixture.jl")

length(ARGS) == 1 || error("expected one isolated destination project path")
fixture = semantic_symbol_fixture()
saved = save_project(ARGS[1], fixture.project)
saved.value !== nothing && isfile(ARGS[1]) || error("semantic symbol project was not saved")
