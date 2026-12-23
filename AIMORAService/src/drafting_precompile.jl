# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
function _precompile_drafting_transactions()
    mktempdir() do root
        configuration = ServiceConfiguration(endpoint = joinpath(root, "drafting-precompile.sock"),
            session_token = repeat("p", 64), allowed_roots = [root])
        state = ServiceState(configuration)
        path = joinpath(root, "drafting-precompile.aimora.yaml")
        opened = dispatch_request!(state, "create", "project.create",
            Dict{String,Any}("path" => path, "name" => "Drafting precompile sample")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        selected_ids = String[]
        function commit(operation, points, selection)
            serial[] += 1
            response = dispatch_request!(state, "drafting-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "drafting-$(serial[])", "operation" => operation,
                    "semantic_ids" => selection, "points" => points,
                    "attributes" => Dict{String,Any}())).result
            revision[] = response["revision"]
            response
        end
        for (operation, points) in (
            ("draw.circle", [[10.0, 20.0], [15.0, 20.0]]),
            ("draw.ellipse", [[30.0, 40.0], [50.0, 50.0]]),
            ("draw.line", [[0.0, 0.0], [10.0, 0.0]]))
            response = commit(operation, points, String[])
            append!(selected_ids, response["changed_owner_ids"])
            for (edit_operation, edit_points) in (
                ("modify.move", [[0.0, 0.0], [1.0, 0.0]]),
                ("edit.undo", Vector{Float64}[]),
                ("edit.redo", Vector{Float64}[]),
                ("modify.erase", Vector{Float64}[]),
                ("edit.undo", Vector{Float64}[]),
                ("edit.redo", Vector{Float64}[]),
                ("edit.undo", Vector{Float64}[]))
                selection = startswith(edit_operation, "modify.") ? selected_ids : String[]
                commit(edit_operation, edit_points, selection)
            end
        end
        dispatch_request!(state, "save", "project.save",
            Dict{String,Any}("project_id" => project_id, "base_revision" => revision[]))
        fresh = ServiceState(configuration)
        dispatch_request!(fresh, "reopen", "project.open",
            Dict{String,Any}("path" => path, "mode" => "drafting"))
        nothing
    end
end

function _precompile_electrical_feeder_open_and_validation()
    mktempdir() do root
        P = AIMORAProject
        C = AIMORACatalogs
        S = AIMORASymbols
        flow = AIMORA.PowerFlowStudy
        id(s) = P.ObjectIdentity(P.ProjectId(s))
        dec(x) = P.parse_exact_decimal(string(x))
        point(x, y) = P.DrawingCoordinate(dec(x), dec(y))
        licence = P.LicenceIdentity("PolyForm-Noncommercial-1.0.0", "PolyForm Noncommercial 1.0.0")
        src = P.ProvenanceSource(P.ProjectId("source.precompile"), "AIMORA service precompile sample",
            licence; source_version = "1.0.0")
        ns = P.NamespaceId("aimora")
        root_uuid = UUID("1867e578-e373-4a38-a813-9703fe6c30ba")
        registry = P.register_namespace(P.SemanticSchemaRegistry(),
            P.NamespaceRegistration(ns, root_uuid, licence, src))
        schema_id(kind) = P.SemanticSchemaIdentity(uuid5(root_uuid, kind), ns, P.ProjectId(kind), v"1.0.0")
        symbols = S.load_library(pkgdir(S)).symbols
        models = C.equipment_model_definitions()
        domain = P.electrical_ac_domain()
        carrier = P.CarrierIdentity(domain, P.ProjectId("carrier.three_phase"))
        units = P.balanced_feeder_units(; calculations = true)
        doc = P.ProjectId("drawing.precompile")
        layer = P.ProjectId("layer.power")
        layers = [P.DrawingLayer(P.ObjectIdentity(layer), doc, "Power", src)]
        styles = [
            P.DrawingStyle(id("style.tag"), doc, "tag", P.DrawingTextStyle,
                [P.DrawingStyleProperty(P.ProjectId("property.font_point_size"), dec(9))], src),
            P.DrawingStyle(id("style.bus"), doc, "bus", P.DrawingLineStyle,
                [P.DrawingStyleProperty(P.ProjectId("property.stroke_width_mm"), dec(1))], src),
        ]
        records = P.CanonicalRecord[]
        assets = P.CanonicalAsset[]
        nodes = P.GraphNode[]
        ports = P.SemanticPort[]
        wires = P.PhysicalConnection[]
        semantics = P.ViewProjection[]
        placements = P.DrawingProjection[]
        routes = P.DrawingRoute[]
        labels = P.DrawingLabel[]
        entities = P.DrawingEntity[]
        kinds = Set{String}()
        function add_record(owner, kind, name, roles = ())
            fields = [P.CanonicalField("id", owner.id.value), P.CanonicalField("name", name)]
            for role in roles
                push!(fields, P.CanonicalField("terminal_" * role, owner.id.value * "." * role))
            end
            if !(kind in kinds)
                registry = P.register_schema(registry, P.SemanticSchema(schema_id(kind),
                    [P.SchemaField(f.name, P.SchemaString; required = true) for f in fields], src))
                push!(kinds, kind)
            end
            push!(records, P.CanonicalRecord(owner, schema_id(kind), fields, src))
        end
        model_view = P.ProjectId("model.overview")
        sem_view = P.ProjectId("view.overview")
        paper_view = P.ProjectId("paper.overview")
        add_record(P.ObjectIdentity(sem_view), "view.schematic", "Precompile feeder")
        views = [
            P.DrawingView(P.ObjectIdentity(model_view), doc, "Precompile · model", P.DrawingModelSpace, src;
                semantic_view = sem_view),
            P.DrawingView(P.ObjectIdentity(paper_view), doc, "Sheet · Precompile", P.DrawingPaperSpace, src),
        ]
        sheets = [P.DrawingSheet(id("sheet.overview"), doc, paper_view, "Precompile", dec(841), dec(594), src;
            frame = P.DrawingSheetFrame(dec(12), 8, 6),
            title = P.DrawingTitleBlock([P.DrawingSheetRevision("A", "Precompile", "AIMORA", "")]))]
        viewports = [P.DrawingViewport(id("window.overview"), sheets[1].identity.id, model_view,
            point(0, 0), dec(809), dec(562), dec(1), dec(0), [layer], src)]
        push!(labels, P.DrawingLabel(id("label.title"), model_view, layer, point(30, 45),
            "Precompile feeder", src; style = P.ProjectId("style.tag")))
        push!(labels, P.DrawingLabel(id("label.operating"), model_view, layer, point(430, 45),
            "Choose Base or Peak and run", src; style = P.ProjectId("style.tag"),
            bound_owner = P.ProjectId("C-01.from"), bound_field = "operating_point"))
        push!(entities, P.DrawingEntity(id("entity.lv_bus"), model_view, layer, P.ProjectId("entity.line"),
            [point(130, 275), point(540, 275)], src; style = P.ProjectId("style.bus")))
        for (name, kv) in (("grid", 11), ("lv", 0.4), ("w01", 0.4), ("load", 0.4))
            level = P.PhysicalValue(P.ScalarQuantity(dec(kv), P.UnitId("kV"), P.OrientationScalar), src)
            push!(nodes, P.GraphNode(id("bus." * name), domain, [carrier], src; nominal_level = level))
        end
        function add_device(tag, model_id, endpoints, inputs; demand = nothing)
            definition = models[model_id]
            spec = only(sp for sp in C.THREE_PHASE_AUTHORING if sp.id == definition["catalog"])
            owner = id(tag)
            add_record(owner, spec.model, tag, spec.terminals)
            binding = P.CatalogBinding(P.ProjectReference(P.ReferenceCatalog, P.GlobalId(spec.id)), v"1.0.0",
                P.ContentDigest(bytes2hex(SHA.sha256(C.authoring_signature(spec)))), src)
            fp = bytes2hex(SHA.sha256(C.equipment_model_signature(definition)))
            props = P.AssetProperty[P.AssetProperty(P.FieldPath(k), v, src)
                for (k, v) in C.equipment_model_binding(definition, fp)]
            for (k, v) in inputs
                data = v isa Tuple ? P.PhysicalValue(P.ScalarQuantity(dec(first(v)),
                    P.UnitId(last(v)),
                    last(v) == "Cel" ? P.OrientationAbsoluteTemperature : P.OrientationScalar), src) : v
                push!(props, P.AssetProperty(P.FieldPath(k), data, src))
            end
            states = P.StudyRealization[]
            if !isnothing(demand)
                push!(states, P.balanced_load_realization(owner.id, dec.(demand.Base), dec.(demand.Peak), src))
            end
            push!(assets, P.CanonicalAsset(owner, P.SemanticTypeId(ns, P.ProjectId(spec.model), v"1.0.0"),
                props, states, src; catalog = binding))
            for (role, bus_name) in pairs(endpoints)
                term = id(tag * "." * string(role))
                push!(ports, P.SemanticPort(term, owner.id, domain, P.PortBidirectional, [carrier], src))
                push!(wires, P.PhysicalConnection(id("connection." * term.id.value), term.id,
                    P.ProjectId("bus." * bus_name), [P.CarrierMapping(carrier, carrier)], src))
            end
        end
        add_device("GRID01", "supply.nominal_grid", (terminal = "grid",), (
            "nameplate.voltage" => (11, "kV"), "nameplate.frequency" => (50, "Hz"),
            "flow.base" => (0.63, "MVA"), "flow.voltage_ratio" => (1, "1"),
            "flow.angle_degrees" => 0, "flow.sequence" => "ABC"))
        add_device("T01", "transformer.two_winding_tests", (primary = "grid", secondary = "lv"), (
            "nameplate.primary.voltage" => (11, "kV"), "nameplate.secondary.voltage" => (0.4, "kV"),
            "nameplate.primary.rating" => (0.63, "MVA"), "nameplate.secondary.rating" => (0.63, "MVA"),
            "nameplate.primary.connection" => "Y", "nameplate.secondary.connection" => "Y",
            "nameplate.frequency" => (50, "Hz"), "nameplate.secondary.displacement" => 0,
            "nameplate.test.pair" => "primary-secondary", "nameplate.test.reference" => (0.63, "MVA"),
            "nameplate.test.primary_tap" => 0, "nameplate.test.secondary_tap" => 0,
            "nameplate.test.impedance" => ("0.04609772228646444", "1"),
            "nameplate.test.reactance_sign" => "inductive", "nameplate.test.load_loss" => (6300, "W"),
            "nameplate.test.temperature" => (75, "Cel"), "nameplate.test.frequency" => (50, "Hz"),
            "flow.tap_side" => "primary", "flow.tap_ratio" => (1, "1"), "flow.model" => "series_only"))
        add_device("Q01", "breaker.rated_closed", (incoming = "lv", outgoing = "w01"), (
            "nameplate.voltage" => (0.4, "kV"), "nameplate.current" => (400, "A")))
        add_device("C-01", "cable.length", (from = "w01", to = "load"), (
            "electrical.length" => (85, "m"), "flow.voltage" => (0.4, "kV"),
            "flow.resistance" => (0.125, "ohm/km"), "flow.reactance" => (0.08, "ohm/km"),
            "flow.temperature" => (75, "Cel"), "flow.circuits" => 1,
            "flow.ampacity" => (350, "A"), "flow.model" => "series_only"))
        add_device("L01", "load.static", (supply = "load",), ();
            demand = (Base = (90, 30), Peak = (125, 45)))
        function place(tag, x, y, rot, ends)
            owner = P.ProjectId(tag)
            asset = only(a for a in assets if a.identity.id == owner)
            model_id = only(pr.value for pr in asset.common if string(pr.path) == "model.id")
            symbol = models[model_id]["symbol"]
            proj_id = id("projection.overview.$tag")
            push!(semantics, P.ViewProjection(proj_id, sem_view, owner, src))
            bindings = P.DrawingTerminalBinding[]
            for (role, stop) in pairs(ends)
                port = P.ProjectId(tag * "." * string(role))
                conn = only(c for c in wires if c.port == port)
                push!(bindings, P.DrawingTerminalBinding(port, symbol, string(role)))
                offset = S.symbol_terminal_anchor(symbols[symbol], string(role); rotation_degrees = rot).position
                ax, ay = x + Int(offset.x.value), y + Int(offset.y.value)
                push!(routes, P.DrawingRoute(id("wire.overview.$tag.$role"), model_view, layer,
                    [point(ax, ay), point(stop...)], src; semantic_connection = conn.identity.id))
            end
            push!(placements, P.DrawingProjection(id("drawing.overview.$tag"), model_view, proj_id.id,
                layer, point(x, y), dec(rot), dec(1), src; terminal_bindings = bindings))
        end
        junc = id("projection.overview.bus.lv.Q01")
        push!(semantics, P.ViewProjection(junc, sem_view, P.ProjectId("bus.lv"), src))
        push!(placements, P.DrawingProjection(id("drawing.overview.bus.lv.Q01"), model_view, junc.id,
            layer, point(350, 275), dec(0), dec(1), src))
        place("GRID01", 350, 105, 0, (terminal = (350, 155),))
        place("T01", 350, 200, 90, (primary = (350, 155), secondary = (350, 275)))
        place("Q01", 350, 330, 90, (incoming = (350, 275), outgoing = (350, 375)))
        place("C-01", 350, 419, 90, (from = (350, 375), to = (350, 470)))
        place("L01", 350, 520, 180, (supply = (350, 470),))
        document = P.DrawingDocument(P.ObjectIdentity(doc), "Precompile feeder",
            [v.identity.id for v in views], [sh.identity.id for sh in sheets], src)
        workspace = P.DrawingWorkspace(; documents = [document], views, sheets, viewports, layers,
            styles, projections = placements, routes, labels, entities)
        graphs = P.SemanticGraphs(; nodes, ports, physical_connections = wires, view_projections = semantics)
        metadata = P.ProjectMetadata(id("feeder.precompile.v1"), "Precompile feeder",
            ns, v"1.0.0", DateTime(2026, 12, 15), src)
        project = P.CanonicalProject(metadata, registry, units, records, graphs, P.AssetLibrary(; assets),
            P.HierarchyModel(), P.ControlSystem(), P.EventScenarioModel(), P.OrchestrationModel(), workspace)

        path = joinpath(root, "electrical-precompile.aimora.yaml")
        saved = P.save_project(path, project)
        isnothing(saved.value) && return nothing
        configuration = ServiceConfiguration(endpoint = joinpath(root, "electrical-precompile.sock"),
            session_token = repeat("e", 64), allowed_roots = [root])
        state = ServiceState(configuration)
        opened = dispatch_request!(state, "open-feeder", "project.open",
            Dict{String,Any}("path" => path, "mode" => "drafting")).result
        JSON3.write(opened)

        # Exercise post-solve balanced-feeder result, phasor, display, and scene presentation paths
        # using a pure-public typed OperatingPointResult fixture (no private solver dependency).
        rev = opened["revision"]
        case = _balanced_case(project, "Base", rev)
        isempty(flow.validate_case(case)) || return nothing
        cable = only(b for b in case.branches if b.id == "C-01")
        v_from_kv = 0.396
        v_to_kv = 0.392
        ang_from = -0.35
        ang_to = -0.45
        u = v_from_kv * 1000 / sqrt(3) * cispi(ang_from / 180)
        w = v_to_kv * 1000 / sqrt(3) * cispi(ang_to / 180)
        z_cable = AIMORA.PhysicalParameters.series_ohm(cable)
        i_cable = (u - w) / z_cable
        i_mag = abs(i_cable)
        s_from = 3 * u * conj(i_cable) / 1000
        s_to = 3 * w * conj(-i_cable) / 1000
        s_loss = s_from + s_to
        bus_rows = [
            flow.BusResult("bus.grid", "GRID01", 11.0, 0.0),
            flow.BusResult("bus.lv", "GRID01", v_from_kv, ang_from),
            flow.BusResult("bus.w01", "GRID01", v_from_kv, ang_from),
            flow.BusResult("bus.load", "GRID01", v_to_kv, ang_to),
        ]
        branch_rows = [
            flow.BranchResult("T01", "T01.primary", "T01.secondary", true, 0.25, 0.90, 16.0),
            flow.BranchResult("Q01", "Q01.incoming", "Q01.outgoing", true, 0.0, 0.0, 100 * i_mag / 400),
            flow.BranchResult("C-01", "C-01.from", "C-01.to", true, real(s_loss), imag(s_loss), 100 * i_mag / 350),
        ]
        terminal_rows = [
            flow.TerminalResult("GRID01.terminal", "bus.grid", i_mag * 0.4 / 11.0, -(real(s_from) + 0.25), -(imag(s_from) + 0.90)),
            flow.TerminalResult("T01.primary", "bus.grid", i_mag * 0.4 / 11.0, real(s_from) + 0.25, imag(s_from) + 0.90),
            flow.TerminalResult("T01.secondary", "bus.lv", i_mag, -real(s_from), -imag(s_from)),
            flow.TerminalResult("Q01.incoming", "bus.lv", i_mag, real(s_from), imag(s_from)),
            flow.TerminalResult("Q01.outgoing", "bus.w01", i_mag, -real(s_from), -imag(s_from)),
            flow.TerminalResult("C-01.from", "bus.w01", i_mag, real(s_from), imag(s_from)),
            flow.TerminalResult("C-01.to", "bus.load", i_mag, real(s_to), imag(s_to)),
            flow.TerminalResult("L01.supply", "bus.load", i_mag, -real(s_to), -imag(s_to)),
        ]
        op = flow.OperatingPointResult(case.revision, flow.signature(case), :converged,
            flow.Diagnostic[], 3, 1e-12, bus_rows, branch_rows, terminal_rows)
        response = _feeder_result(case, op)
        response["cable_phasors"] = _cable_phasors(case, op)
        response["terminal_owners"] = Dict(port.identity.id.value => port.owner.value
            for port in project.graphs.ports)
        response["scenario"] = "Base"
        response["revision"] = rev
        presentation = _feeder_display(case, op, "Base", rev)
        response["drawing_scene"] = _drafting_scene(project, model_view, configuration.limits;
            feeder = presentation, conventions = Dict{String,String}())
        JSON3.write(response)
        nothing
    end
end

@compile_workload begin
    _precompile_drafting_transactions()
    _precompile_electrical_feeder_open_and_validation()
end
