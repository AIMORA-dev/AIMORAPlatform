# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module DraftingTextServiceTests
using AIMORAService
using AIMORAProject
using Test

@testset "paragraph width preserves canonical labels through history and persistence" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "paragraph.sock"), session_token = repeat("p", 64),
            allowed_roots = [root]))
        path = joinpath(root, "paragraph.aimora.yaml")
        created = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Paragraph")).result
        project_id = created["project_id"]
        revision = Ref(created["revision"])
        serial = Ref(0)
        function edit(operation, ids, points; attributes = Dict{String,Any}())
            serial[] += 1
            response = AIMORAService.dispatch_request!(state, "paragraph-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "paragraph-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        content = "Original engineering paragraph\nSecond line"
        drawn = edit("draw.text", String[], [[0.0, 0.0]]; attributes = Dict("text" => content))
        owner = only(drawn["changed_owner_ids"])
        @test only(drawn["drawing_scene"]["items"])["editable_text"] === true
        save() = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        save()
        before = open_project(path).value.project
        changed = edit("modify.appearance", [owner], Any[];
            attributes = Dict("paragraph_width" => "80.125"))
        @test only(changed["drawing_scene"]["items"])["paragraph_width"] == 80.125
        @test only(changed["drawing_scene"]["items"])["text"] == content
        undone = edit("edit.undo", String[], Any[])
        @test undone["drawing_scene"] == drawn["drawing_scene"]
        redone = edit("edit.redo", String[], Any[])
        @test redone["drawing_scene"] == changed["drawing_scene"]
        saved_revision = revision[]
        for invalid in ("-1", "1001", "NaN")
            @test_throws Exception edit("modify.appearance", [owner], Any[];
                attributes = Dict("paragraph_width" => invalid))
            @test revision[] == saved_revision
        end
        described = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => project_id)).result
        @test described["drawing_scene"] == changed["drawing_scene"]
        save()
        after = open_project(path).value.project
        label = drawing_record(after.drawings, ProjectId(owner))
        original = drawing_record(before.drawings, ProjectId(owner))
        @test label.identity == original.identity
        @test label.anchor == original.anchor && label.text == content
        @test project_physics_hash(after) == project_physics_hash(before)
        @test only(drawing_record(after.drawings, label.style).properties).value == parse_exact_decimal("80.125")
        fresh_state = AIMORAService.ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "fresh-paragraph.sock"), session_token = repeat("q", 64),
            allowed_roots = [root]))
        reopened = AIMORAService.dispatch_request!(fresh_state, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test reopened["drawing_scene"] == changed["drawing_scene"]
        unwrapped = edit("modify.appearance", [owner], Any[];
            attributes = Dict("paragraph_width" => "0"))
        @test only(unwrapped["drawing_scene"]["items"])["paragraph_width"] == 0
        dimension = edit("draw.dimension", String[], [[0.0, 0.0], [3.0, 0.0], [1.0, 2.0]])
        dimension_owner = only(dimension["changed_owner_ids"])
        dimension_label = only(item for item in dimension["drawing_scene"]["items"]
            if item["owner_id"] == dimension_owner && item["kind"] == "text")
        @test !haskey(dimension_label, "editable_text")
        save()
        published = open_project(path).value.project
        published_bytes = read(path)
        dimension_revision = revision[]
        dimension_record = drawing_record(published.drawings, ProjectId(dimension_owner))
        dimension_view = only(published.drawings.views).identity.id
        for selected in ([dimension_owner], [owner, dimension_owner], [dimension_owner, owner])
            for width in ("0", "80.125")
                @test_throws SemanticValidationError plan_drafting_appearance(published,
                    ProjectId("action.dimension.paragraph.rejection"), dimension_view, ProjectId.(selected);
                    paragraph_width = parse_exact_decimal(width))
                @test_throws ServiceError edit("modify.appearance", selected, Any[];
                    attributes = Dict("paragraph_width" => width))
                @test revision[] == dimension_revision
                unchanged = AIMORAService.dispatch_request!(state, "dimension-describe", "project.describe",
                    Dict("project_id" => project_id)).result
                @test unchanged["revision"] == dimension_revision
                @test unchanged["drawing_scene"] == dimension["drawing_scene"]
                @test read(path) == published_bytes
                @test drawing_record(published.drawings, ProjectId(dimension_owner)) == dimension_record
            end
        end
        dimension_undone = edit("edit.undo", String[], Any[])
        @test dimension_undone["drawing_scene"] == unwrapped["drawing_scene"]
        dimension_redone = edit("edit.redo", String[], Any[])
        @test dimension_redone["drawing_scene"] == dimension["drawing_scene"]
        save()
        restored = open_project(path).value.project
        @test restored.drawings == published.drawings
        @test project_physics_hash(restored) == project_physics_hash(published)
        dimension_fresh = AIMORAService.ServiceState(ServiceConfiguration(
            endpoint = joinpath(root, "dimension-reopen.sock"), session_token = repeat("d", 64),
            allowed_roots = [root]))
        dimension_reopened = AIMORAService.dispatch_request!(dimension_fresh, "open", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        @test dimension_reopened["drawing_scene"] == dimension["drawing_scene"]
    end
end

@testset "text replacement retains label identity and rejects mixed edits atomically" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(ServiceConfiguration(endpoint = joinpath(root, "text.sock"),
            session_token = repeat("b", 64), allowed_roots = [root]))
        path = joinpath(root, "labels.aimora.yaml")
        opened = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Label Editing")).result
        project_id = opened["project_id"]
        revision = Ref(opened["revision"])
        serial = Ref(0)
        function edit(operation, ids, points; attributes = Dict{String,Any}())
            serial[] += 1
            response = AIMORAService.dispatch_request!(state, "text-$(serial[])", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "text-$(serial[])", "operation" => operation,
                    "semantic_ids" => ids, "points" => points, "attributes" => attributes)).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end
        ids = String[]
        for (index, text) in enumerate(("Feeder A\nOriginal paragraph", "Feeder B"))
            created = edit("draw.text", String[], [[Float64(index), 3.0]];
                attributes = Dict("text" => text))
            push!(ids, only(created["changed_owner_ids"]))
        end
        line = edit("draw.line", String[], [[0.0, 0.0], [2.0, 2.0]])
        line_id = only(line["changed_owner_ids"])
        original_scene = line["drawing_scene"]
        save() = AIMORAService.dispatch_request!(state, "save", "project.save",
            Dict("project_id" => project_id, "base_revision" => revision[]))
        save()
        before = open_project(path).value.project
        @test "modify.text" in opened["edit_operations"]
        @test "cross_reference.update" in opened["edit_operations"]
        @test "cross_reference.detach" in opened["edit_operations"]
        reference_attributes = Dict("text" => "Feeder A", "bound_field" => "name")
        reference_revision = revision[]
        for selected_ids in (String[], ["owner.one", "owner.two"])
            @test_throws ServiceError edit("cross_reference.update", selected_ids, [[4.0, 5.0]];
                attributes = reference_attributes)
            @test revision[] == reference_revision
        end
        @test_throws ServiceError edit("cross_reference.update", ["owner.missing"], [[4.0, 5.0]];
            attributes = reference_attributes)
        @test revision[] == reference_revision
        for invalid in ("", "   ", "two\rlines", "null\0text")
            @test_throws ServiceError edit("modify.text", ids, Vector{Float64}[];
                attributes = Dict("text" => invalid))
        end
        @test_throws ServiceError edit("modify.text", [ids[1], line_id], Vector{Float64}[];
            attributes = Dict("text" => "Cannot partially apply"))
        unchanged = AIMORAService.dispatch_request!(state, "describe", "project.describe",
            Dict("project_id" => project_id)).result
        @test unchanged["drawing_scene"] == original_scene
        replacement = "Feeder \u03a9 / \u0645\u063a\u0630\u064a\nSecond paragraph\n\nFinal paragraph"
        edited = edit("modify.text", reverse(ids), Vector{Float64}[];
            attributes = Dict("text" => replacement))
        @test Set(edited["changed_owner_ids"]) == Set(ids)
        @test edited["modified"] && edited["can_undo"]
        save()
        after = open_project(path).value.project
        @test project_physics_hash(after) == project_physics_hash(before)
        for id in ProjectId.(ids)
            original = drawing_record(before.drawings, id)
            updated = drawing_record(after.drawings, id)
            @test updated.text == replacement
            @test updated.identity == original.identity
            @test updated.anchor == original.anchor
            @test updated.layer == original.layer && updated.style == original.style
        end
        @test drawing_record(after.drawings, ProjectId(line_id)) == drawing_record(before.drawings, ProjectId(line_id))
        @test_throws ServiceError edit("modify.text", ids, Vector{Float64}[];
            attributes = Dict("text" => replacement))
        undone = edit("edit.undo", String[], Vector{Float64}[])
        @test undone["drawing_scene"] == original_scene
        @test undone["modified"] && undone["can_redo"]
        redone = edit("edit.redo", String[], Vector{Float64}[])
        @test redone["drawing_scene"] == edited["drawing_scene"]
        @test !redone["modified"]
    end
end

@testset "associative annotation edits persist, update, and undo against semantic owners" begin
    mktempdir() do root
        state = AIMORAService.ServiceState(AIMORAService.ServiceConfiguration(
            endpoint = joinpath(root, "cross-reference.sock"),
            session_token = repeat("c", 64),
            allowed_roots = [root],
        ))
        path = joinpath(root, "cross-reference.aimora.yaml")
        created = AIMORAService.dispatch_request!(state, "create", "project.create",
            Dict("path" => path, "name" => "Associative Labels")).result
        project_id = created["project_id"]
        revision = Ref(created["revision"])
        function save_project()
            AIMORAService.dispatch_request!(state, "save", "project.save",
                Dict("project_id" => project_id, "base_revision" => revision[]))
        end
        save_project()
        AIMORAService.dispatch_request!(state, "close", "project.close",
            Dict("project_id" => project_id))

        base_project = AIMORAProject.open_project(path).value.project
        namespace = AIMORAProject.NamespaceRegistration(
            AIMORAProject.NamespaceId("aimora"),
            AIMORAProject.UUID("1867e578-e373-4a38-a813-9703fe6c30ba"),
            base_project.metadata.provenance.licence,
            base_project.metadata.provenance,
        )
        registry = AIMORAProject.register_namespace(base_project.registry, namespace)
        base_project = AIMORAProject.CanonicalProject(
            base_project.metadata,
            registry,
            base_project.units,
            collect(base_project.records),
            base_project.graphs,
            base_project.asset_library,
            base_project.hierarchy,
            base_project.control_system,
            base_project.event_scenarios,
            base_project.orchestration,
            base_project.drawings,
        )
        schema_identity = AIMORAProject.SemanticSchemaIdentity(
            AIMORAProject.UUID("a35007c1-5ba7-4e1f-a036-5a8c5d0326f1"),
            AIMORAProject.NamespaceId("aimora"),
            AIMORAProject.ProjectId("annotation_target"),
            v"1.0.0",
        )
        schema = AIMORAProject.SemanticSchema(
            schema_identity,
            [AIMORAProject.SchemaField("name", AIMORAProject.SchemaString)],
            base_project.metadata.provenance,
        )
        registry = AIMORAProject.register_schema(base_project.registry, schema)
        owner = AIMORAProject.CanonicalRecord(
            AIMORAProject.ObjectIdentity(AIMORAProject.ProjectId("node.annotation_target")),
            schema_identity,
            [AIMORAProject.CanonicalField("name", "Bus A")],
            base_project.metadata.provenance,
        )
        seeded_project = AIMORAProject.CanonicalProject(
            base_project.metadata,
            registry,
            base_project.units,
            [collect(base_project.records); owner],
            base_project.graphs,
            base_project.asset_library,
            base_project.hierarchy,
            base_project.control_system,
            base_project.event_scenarios,
            base_project.orchestration,
            base_project.drawings,
        )
        AIMORAProject.save_project(path, seeded_project; overwrite = true)

        opened = AIMORAService.dispatch_request!(state, "reopen", "project.open",
            Dict("path" => path, "mode" => "drafting")).result
        project_id = opened["project_id"]
        revision[] = opened["revision"]
        serial = Ref(0)
        function edit_reference(text, anchor)
            serial[] += 1
            response = AIMORAService.dispatch_request!(state, "reference-$(serial[])", "semantic.commit",
                Dict{String,Any}(
                    "project_id" => project_id,
                    "base_revision" => revision[],
                    "transaction_id" => "reference-$(serial[])",
                    "operation" => "cross_reference.update",
                    "semantic_ids" => [owner.identity.id.value],
                    "points" => [anchor],
                    "attributes" => Dict("text" => text, "bound_field" => "name"),
                )).result
            @test response["status"] == "accepted"
            revision[] = response["revision"]
            return response
        end

        physics_before = AIMORAProject.project_physics_hash(seeded_project)
        created_reference = edit_reference("Bus A", [4.0, 5.0])
        @test created_reference["modified"] && created_reference["can_undo"]
        save_project()
        first_project = AIMORAProject.open_project(path).value.project
        @test length(first_project.drawings.labels) == 1
        first_label = first(first_project.drawings.labels)
        @test first_label.text == "Bus A"
        @test first_label.bound_owner == owner.identity.id
        @test first_label.bound_field == "name"
        @test first_label.anchor == AIMORAProject.DrawingCoordinate(
            AIMORAProject.parse_exact_decimal("4"), AIMORAProject.parse_exact_decimal("5"))

        exchange = AIMORAService.dispatch_request!(state, "bound-label", "project.describe",
            Dict("project_id" => project_id, "base_revision" => revision[],
                "dxf_view" => first_label.view.value)).result
        @test exchange["unsupported"] == [first_label.identity.id.value]
        @test exchange["text_count"] == 0
        @test !haskey(exchange, "dxf")

        updated = edit_reference("Bus A - 11 kV", [6.0, 7.0])
        @test length(updated["drawing_scene"]["items"]) == 1
        save_project()
        updated_project = AIMORAProject.open_project(path).value.project
        @test length(updated_project.drawings.labels) == 1
        updated_label = first(updated_project.drawings.labels)
        @test updated_label.identity == first_label.identity
        @test updated_label.text == "Bus A - 11 kV"
        @test updated_label.bound_owner == owner.identity.id
        @test updated_label.bound_field == "name"
        @test AIMORAProject.project_physics_hash(updated_project) == physics_before

        undone = AIMORAService.dispatch_request!(state, "undo", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-undo",
                "operation" => "edit.undo",
                "semantic_ids" => String[],
                "points" => Any[],
                "attributes" => Dict{String,Any}(),
            )).result
        @test only(undone["drawing_scene"]["items"])["text"] == "Bus A"
        @test undone["can_redo"]
        revision[] = undone["revision"]
        redone = AIMORAService.dispatch_request!(state, "redo", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-redo",
                "operation" => "edit.redo",
                "semantic_ids" => String[],
                "points" => Any[],
                "attributes" => Dict{String,Any}(),
            )).result
        @test only(redone["drawing_scene"]["items"])["text"] == "Bus A - 11 kV"
        @test !redone["modified"]
        revision[] = redone["revision"]
        styled = AIMORAService.dispatch_request!(state, "style-reference", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-style",
                "operation" => "modify.appearance",
                "semantic_ids" => [first_label.identity.id.value],
                "points" => Any[],
                "attributes" => Dict("font_family" => "Noto Sans", "font_point_size" => "12.5",
                    "font_bold" => true),
            )).result
        styled_item = only(styled["drawing_scene"]["items"])
        @test !haskey(styled_item, "editable_text")
        @test styled_item["font_family"] == "Noto Sans"
        @test styled_item["font_point_size"] == 12.5
        @test styled_item["font_bold"] === true
        revision[] = styled["revision"]
        save_project()
        styled_project = AIMORAProject.open_project(path).value.project
        styled_label = only(styled_project.drawings.labels)
        @test styled_label.bound_owner == owner.identity.id
        @test styled_label.bound_field == "name"
        @test AIMORAProject.project_physics_hash(styled_project) == physics_before
        rejected_edits = [
            ("modify.appearance", [first_label.identity.id.value], Dict{String,Any}("stroke_width" => "0.5")),
            ("modify.text", [first_label.identity.id.value], Dict{String,Any}("text" => "Unbound replacement")),
            ("modify.appearance", [first_label.identity.id.value], Dict{String,Any}("font_point_size" => "0")),
            ("modify.appearance", [first_label.identity.id.value, owner.identity.id.value],
                Dict{String,Any}("font_bold" => false)),
        ]
        for (index, (operation, selected, attributes)) in enumerate(rejected_edits)
            @test_throws ServiceError AIMORAService.dispatch_request!(state, "bound-rejection-$index", "semantic.commit",
                Dict{String,Any}("project_id" => project_id, "base_revision" => revision[],
                    "transaction_id" => "bound-rejection-$index", "operation" => operation,
                    "semantic_ids" => selected, "points" => Any[], "attributes" => attributes))
            unchanged = AIMORAService.dispatch_request!(state, "bound-describe-$index", "project.describe",
                Dict("project_id" => project_id)).result
            @test unchanged["revision"] == styled["revision"]
            @test unchanged["drawing_scene"] == styled["drawing_scene"]
            save_project()
            @test AIMORAProject.open_project(path).value.project == styled_project
        end
        revision[] = styled["revision"]
        detached = AIMORAService.dispatch_request!(state, "detach", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-detach",
                "operation" => "cross_reference.detach",
                "semantic_ids" => [first_label.identity.id.value],
                "points" => Any[],
                "attributes" => Dict{String,Any}(),
            )).result
        @test only(detached["drawing_scene"]["items"])["text"] == "Bus A - 11 kV"
        @test only(detached["drawing_scene"]["items"])["editable_text"] === true
        revision[] = detached["revision"]
        save_project()
        detached_project = AIMORAProject.open_project(path).value.project
        detached_label = only(detached_project.drawings.labels)
        @test detached_label.identity == first_label.identity
        @test isnothing(detached_label.bound_owner)
        @test isnothing(detached_label.bound_field)
        @test detached_label.style == styled_label.style
        @test AIMORAProject.project_physics_hash(detached_project) == physics_before

        detached_undo = AIMORAService.dispatch_request!(state, "undo-detach", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-detach-undo",
                "operation" => "edit.undo",
                "semantic_ids" => String[],
                "points" => Any[],
                "attributes" => Dict{String,Any}(),
        )).result
        revision[] = detached_undo["revision"]
        save_project()
        restored_project = AIMORAProject.open_project(path).value.project
        restored_label = only(restored_project.drawings.labels)
        @test restored_label.bound_owner == owner.identity.id
        @test restored_label.bound_field == "name"
        @test AIMORAProject.project_physics_hash(restored_project) == physics_before
        detached_redo = AIMORAService.dispatch_request!(state, "redo-detach", "semantic.commit",
            Dict{String,Any}(
                "project_id" => project_id,
                "base_revision" => revision[],
                "transaction_id" => "reference-detach-redo",
                "operation" => "edit.redo",
                "semantic_ids" => String[],
                "points" => Any[],
                "attributes" => Dict{String,Any}(),
            )).result
        revision[] = detached_redo["revision"]
        save_project()
        @test isnothing(only(AIMORAProject.open_project(path).value.project.drawings.labels).bound_owner)
    end
end
end
