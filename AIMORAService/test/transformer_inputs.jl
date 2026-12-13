# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
module TransformerInputTests
using AIMORAService, AIMORAProject, Test

@testset "Typed loading combinations preserve row identity and exact MVA" begin
    s = AIMORAService
    model = s._TRANSFORMER_MODELS["transformer.three_winding"]
    field = only(f for f in model["fields"] if f["field"] == "loading")
    props = Dict{String,AssetProperty}()
    set(rows) = s._loading_combinations!(props, rows, field, s._AUTHORING_PROVENANCE)
    getrows() = s._loading_rows(Dict(k => v.value for (k,v) in props), field)
    set(getrows())
    @test isempty(props)
    first = Dict("row_id" => "load-1", "primary" => "0.63", "secondary" => "0.5", "tertiary" => "0.13")
    second = Dict("row_id" => "load-2", "primary" => "0.4", "secondary" => "0.4", "tertiary" => "0")
    set([first,second])
    @test getrows() == [first,second]
    @test props["nameplate.loading.row00001.tertiary"].value.quantity.unit == UnitId("MVA")
    @test_throws ServiceError set([first,first])
    @test_throws ServiceError set([merge(first, Dict("primary" => "-1"))])
    @test_throws ServiceError set([merge(first, Dict("secondary" => ""))])
    set([second])
    @test getrows() == [second]
    set([])
    @test isempty(props)
end

@testset "Winding identity is independent of voltage, sequence and list order" begin
    s = AIMORAService
    model = s._TRANSFORMER_MODELS["transformer.three_winding"]
    pair = s._TRANSFORMER_MODELS["transformer.two_winding"]
    source = s._AUTHORING_PROVENANCE
    common = reverse(s._model_properties(model, source))
    s._check_transformer_associations(common, model)
    @test isnothing(s._transformer_association_issue(AssetProperty[], pair))
    for variant in values(s._TRANSFORMER_MODELS)
        valid = reverse(s._model_properties(variant, source))
        s._check_transformer_associations(valid, variant)
        fingerprint = findfirst(item -> string(item.path) == "model.definition_sha256", valid)
        damaged = copy(valid)
        deleteat!(damaged, fingerprint)
        @test_throws ServiceError s._check_transformer_associations(damaged, variant)
        push!(damaged, AssetProperty(FieldPath("model.definition_sha256"), repeat("0",64), source))
        @test_throws ServiceError s._check_transformer_associations(damaged, variant)
        for item in valid
            startswith(string(item.path), "terminal.") || continue
            missing = filter(other -> other.path != item.path, valid)
            @test_throws ServiceError s._check_transformer_associations(missing, variant)
            @test_throws ServiceError s._check_transformer_associations([valid; item], variant)
            bad = AssetProperty(item.path, item.value isa String ? "AC" : 42, source)
            @test_throws ServiceError s._check_transformer_associations([missing; bad], variant)
        end
    end
    pin(role, id) = DrawingTerminalBinding(ProjectId(id), model["symbol"], role)
    primary = pin("primary", "pin.low")
    secondary = pin("secondary", "pin.high")
    tertiary = pin("tertiary", "pin.aux")
    bindings = [secondary, tertiary, primary]
    roles = s._winding_bindings(bindings, model)
    @test roles == s._winding_bindings(reverse(bindings), model)
    @test_throws ServiceError s._winding_bindings([bindings; primary], model)
    @test_throws ServiceError s._winding_bindings([secondary, tertiary, pin("secondary","pin.low")], model)
    @test_throws ServiceError s._winding_bindings([secondary, tertiary, pin("primary","pin.high")], model)
    @test_throws ServiceError s._check_winding_removal(roles, pair, [(port=tertiary.terminal,)])
    @test isnothing(s._check_winding_removal(roles, pair, [(port=primary.terminal,)]))
    desired = Dict(string(item.path) => item for item in common)
    inputs = Dict("nameplate.primary.voltage"=>"0.4", "nameplate.secondary.voltage"=>"11",
        "nameplate.tertiary.voltage"=>"0.23", "nameplate.tertiary.rating"=>"0.1",
        "nameplate.primary.connection"=>"YN")
    s._transformer_inputs!(desired, inputs, model, model)
    @test desired["terminal.primary.end_number"].value == 1
    @test desired["terminal.secondary.sequence"].value == 1
    @test roles["primary"] == ProjectId("pin.low")
    @test !haskey(desired, "terminal.primary.ground")
end

@testset "Exchange end reference leaves step-up terminals and clocks reversible" begin
    s = AIMORAService
    primary = (role="primary", port="p", node="n1", sequence=2, phases="ABC", voltage=2//5, clock=0, override=nothing)
    secondary = (role="secondary", port="s", node="n2", sequence=1, phases="ABC", voltage=11//1, clock=11, override=nothing)
    tertiary = (role="tertiary", port="t", node="n3", sequence=3, phases="ABC", voltage=23//100, clock=1, override=nothing)
    original = [tertiary, primary, secondary]
    mapped = s._exchange_windings(original)
    @test getproperty.(mapped, :exchange_end) == [3,2,1]
    @test getproperty.(mapped, :clock) == [2,1,0]
    restored = s._reference_clocks(mapped,"primary")
    for (row, old) in zip(restored,original)
        @test all(key -> getproperty(row,key) == getproperty(old,key), keys(old))
    end
    @test s._exchange_windings(reverse(original)) == reverse(mapped)
    @test isnothing(s._exchange_windings([primary,merge(secondary,(voltage=nothing,))]))
    @test isnothing(s._exchange_windings([primary,merge(secondary,(voltage=2//5,))]))
    explicit = [merge(primary,(override=2,)),merge(secondary,(override=1,voltage=2//5))]
    @test getproperty.(s._exchange_windings(explicit),:clock) == [1,0]
    @test_throws ServiceError s._exchange_windings([merge(primary,(override=1,)),merge(secondary,(override=2,))])
    @test_throws ServiceError s._exchange_windings([merge(primary,(override=1,)),merge(secondary,(override=1,))])
    @test_throws ServiceError s._exchange_windings([primary,merge(secondary,(override=1,))])
    @test isnothing(s._exchange_windings([primary,merge(secondary,(clock=nothing,))]))
    @test isnothing(s._exchange_windings([explicit[1],merge(explicit[2],(voltage=nothing,))]))
    for invalid in (12, -1, 1.0, true, "11", big(2)^80)
        @test_throws ServiceError s._exchange_windings([primary, merge(secondary,(clock=invalid,))])
        @test_throws ServiceError s._exchange_windings([explicit[1],merge(explicit[2],(override=invalid,))])
    end
    model = s._TRANSFORMER_MODELS["transformer.two_winding"]
    props = Dict{String,Any}("nameplate.secondary.displacement" => big(12),
        "nameplate.primary.voltage"=>s._authoring_value("11", "kV"),
        "nameplate.secondary.voltage"=>s._authoring_value("0.4", "kV"))
    @test_throws ServiceError s._transformer_exchange(model, props)
    props["nameplate.secondary.displacement"] = big(11)
    @test only(r.clock for r in s._transformer_exchange(model, props) if r.role == "secondary") == 11
    @test only(r.clock for r in s._transformer_exchange(model, props) if r.role == "primary") == 0
    for extra in ("nameplate.primary.displacement", "nameplate.tertiary.displacement",
            "nameplate.auxiliary.exchange_end", "nameplate.loading.row00001.displacement")
        for value in (0, 12)
            @test_throws ServiceError s._transformer_exchange(model, merge(props, Dict(extra=>value)))
        end
    end
    props["nameplate.primary.voltage"] = "11"
    @test_throws ServiceError s._transformer_exchange(model, props)
end

@testset "Test impedance input and percent boundary" begin
    s = AIMORAService
    model = s._TRANSFORMER_MODELS["transformer.two_winding_tests"]
    field = only(f for f in model["fields"] if f["field"] == "test.impedance")
    input(text) = s._transformer_parameter(field, text, s._AUTHORING_PROVENANCE).value.quantity
    @test input("5%") == input("0.05")
    @test input("5%").unit == UnitId("1")
    @test convert_quantity(si_unit_registry(),input("0.05"),UnitId("%")).value == ExactRational(5)
    @test convert_quantity(si_unit_registry(),input("5%"),UnitId("%")).value == ExactRational(5)
end

@testset "Measured transformer tables and explicit test bases" begin
    s = AIMORAService
    model = s._TRANSFORMER_MODELS["transformer.three_winding"]
    field = only(f for f in model["fields"] if f["field"] == "tap_schedule")
    row = Dict("row_id" => "tap1", "position" => "-1", "signed_ratio" => "-0.99")
    schedule(rows) = s._loading_combinations!(Dict{String,AssetProperty}(), rows, field, s._AUTHORING_PROVENANCE)
    @test_throws ServiceError schedule([merge(row, Dict("position" => "1.5"))])
    @test_throws ServiceError schedule([merge(row, Dict("signed_ratio" => "0"))])
    @test_throws ServiceError schedule([row, merge(row, Dict("row_id" => "tap2"))])
    props = Dict{String,AssetProperty}()
    s._loading_combinations!(props, [row], field, s._AUTHORING_PROVENANCE)
    data = Dict{String,Any}(key => prop.value for (key,prop) in props)
    data["nameplate.control.winding"] = "tertiary"
    data["nameplate.tertiary.tap_min"] = -1
    @test isnothing(s._transformer_exchange(model, data))
    @test !haskey(data, "nameplate.tertiary.tap_neutral")
    neutral = merge(data, Dict("nameplate.tertiary.tap_neutral" => -1))
    @test_throws ServiceError s._transformer_exchange(model, neutral)
    for sign in ("1", "-1")
        neutral["nameplate.tap_schedule.row00001.signed_ratio"] = s._authoring_value(sign, "1")
        @test isnothing(s._transformer_exchange(model, neutral))
    end
    @test_throws ServiceError s._transformer_exchange(model, merge(data, Dict("nameplate.tertiary.tap_min" => 0)))
    @test_throws ServiceError s._transformer_exchange(model, merge(data, Dict("nameplate.excitation.loss" =>
        s._authoring_value("1", "kV"))))
    delete!(data, "nameplate.tap_schedule.row00001.row_id")
    @test_throws ServiceError s._transformer_exchange(model, data)
end

@testset "Corrected watts and excitation percent use independent bases" begin
    s = AIMORAService
    model = s._TRANSFORMER_MODELS["transformer.three_winding"]
    for group in ("test", "test_pt", "test_st")
        props = Dict{String,Any}()
        function set_measurement(key, value)
            field = only(f for f in model["fields"] if f["field"] == key)
            props["nameplate." * key] = s._transformer_parameter(field, value, s._AUTHORING_PROVENANCE).value
        end
        set_measurement(group * ".impedance", "5%")
        set_measurement(group * ".reference", "0.1")
        set_measurement(group * ".reactance_sign", "zero")
        set_measurement(group * ".load_loss", "5000")
        set_measurement("excitation.reference", "0.2")
        set_measurement("excitation.current", "0.1")
        set_measurement("excitation.loss", "200")
        @test isnothing(s._transformer_exchange(model, props))
        set_measurement("excitation.loss", "201")
        @test_throws ServiceError s._transformer_exchange(model, props)
        set_measurement("excitation.loss", "200")
        for watts in ("5001", "4999", "5")
            set_measurement(group * ".load_loss", watts)
            @test_throws ServiceError s._transformer_exchange(model, props)
        end
        set_measurement(group * ".reactance_sign", "inductive")
        @test isnothing(s._transformer_exchange(model, props))
        set_measurement(group * ".load_loss", "5001")
        @test_throws ServiceError s._transformer_exchange(model, props)
    end
end
end
