# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export DxfText, dxf_plain_text, DxfCircle, DxfArc, DxfEllipse, DxfEntity, DxfLine, DxfPolyline, write_dxf_lines, write_dxf_entities
export DxfLayerState, DxfStroke, DxfBlock, DxfInsert

struct DxfLayerState
    visible::Bool
    printable::Bool
end

# Simple linetypes in millimetres. Positive lengths draw, negative lengths skip.
const _DXF_PATTERNS = (
    solid = ("CONTINUOUS", ()),
    dash = ("AIMORA_DASH", (4, -2)),
    dot = ("AIMORA_DOT", (0, -2)),
    dash_dot = ("AIMORA_DASH_DOT", (4, -2, 0, -2)),
)

"""Model-space linetype and optional DXF group 370 lineweight in hundredths of a millimetre."""
struct DxfStroke
    pattern::Symbol
    weight::Union{Nothing,Int}
    function DxfStroke(pattern::Symbol, weight::Union{Nothing,Int} = nothing)
        haskey(_DXF_PATTERNS, pattern) || throw(ArgumentError("Unsupported DXF line pattern."))
        isnothing(weight) || weight in (5, 9, 13, 15, 18, 20, 25, 30, 35, 40, 50, 53,
            60, 70, 80, 90, 100, 106, 120, 140, 158, 200, 211) ||
            throw(ArgumentError("Choose a standard positive DXF lineweight."))
        return new(pattern, weight)
    end
end

"""An independent model-space line. Coordinates are Cartesian millimetres."""
struct DxfLine
    id::String
    layer_id::String
    layer::String
    start::NTuple{2,Float64}
    stop::NTuple{2,Float64}
end

"""A straight-segment path in Cartesian millimetres. Repeat the first vertex to close."""
struct DxfPolyline
    id::String
    layer_id::String
    layer::String
    points::Vector{NTuple{2,Float64}}
end

"""A Cartesian model-space circle, in millimetres."""
struct DxfCircle
    id::String
    layer_id::String
    layer::String
    center::NTuple{2,Float64}
    radius::Float64
end

"""A counterclockwise circular arc in millimetres with angles in degrees."""
struct DxfArc
    id::String
    layer_id::String
    layer::String
    center::NTuple{2,Float64}
    radius::Float64
    start_deg::Float64
    stop_deg::Float64
end

"""A complete ellipse with a relative major radius vector and minor/major ratio."""
struct DxfEllipse
    id::String
    layer_id::String
    layer::String
    center::NTuple{2,Float64}
    major::NTuple{2,Float64}
    ratio::Float64
end

"""Left-baseline model text. The reader chooses the STANDARD font."""
struct DxfText
    id::String
    layer_id::String
    layer::String
    anchor::NTuple{2,Float64}
    height_mm::Float64
    text::String
end

# Exclude DXF escapes, fields, caret controls and Studio inline math.
function dxf_plain_text(text::String)
    return 1 <= ncodeunits(text) <= 255 && isascii(text) && strip(text) == text &&
        !any(iscntrl, text) && !occursin(r"%%|%<|>%|[\\^]", text)
end

_dxf_kind(::DxfText) = "TEXT"

function _validate_dxf_geometry(label::DxfText)
    all(isfinite, label.anchor) && isfinite(label.height_mm) && label.height_mm > 0 &&
        dxf_plain_text(label.text) ||
        throw(ArgumentError("DXF TEXT requires a finite anchor, positive height and plain ASCII."))
end

function _dxf_geometry(pair, label::DxfText)
    pair(100, "AcDbText")
    pair(10, label.anchor[1])
    pair(20, label.anchor[2])
    pair(30, 0.0)
    pair(40, label.height_mm)
    pair(1, label.text)
    pair(7, "Standard")
    pair(100, "AcDbText")
end

const DxfMember = Union{DxfText,DxfLine,DxfPolyline,DxfCircle,DxfArc,DxfEllipse}

"""Reusable geometry in original drawing coordinates, relative to a named base point."""
struct DxfBlock
    id::String
    name::String
    base::NTuple{2,Float64}
    members::Vector{DxfMember}
end

"""Translation-only model placement of a shared definition."""
struct DxfInsert
    id::String
    layer_id::String
    layer::String
    block_id::String
    point::NTuple{2,Float64}
end

const DxfEntity = Union{DxfMember,DxfInsert}
_dxf_kind(::DxfInsert) = "INSERT"
_validate_dxf_geometry(item::DxfInsert) = all(isfinite, item.point) ||
    throw(ArgumentError("DXF insertion point must be finite."))

_dxf_kind(::DxfLine) = "LINE"
_dxf_kind(::DxfPolyline) = "LWPOLYLINE"
_dxf_kind(::DxfArc) = "ARC"
_dxf_kind(::DxfCircle) = "CIRCLE"
_dxf_kind(::DxfEllipse) = "ELLIPSE"

function _validate_dxf_extent(center, radius)
    isfinite(radius) && radius > 0 && all(value -> isfinite(abs(value) + radius), center) ||
        throw(ArgumentError("DXF curve needs a finite extent and positive radius."))
end

function _validate_dxf_geometry(curve::Union{DxfCircle,DxfArc})
    _validate_dxf_extent(curve.center, curve.radius)
    if curve isa DxfArc
        0 <= curve.start_deg < 360 && 0 <= curve.stop_deg < 360 &&
            curve.start_deg != curve.stop_deg ||
            throw(ArgumentError("DXF arc requires distinct angles in [0, 360) degrees."))
    end
end

function _validate_dxf_geometry(curve::DxfEllipse)
    _validate_dxf_extent(curve.center, hypot(curve.major...))
    1e-6 <= curve.ratio <= 1 ||
        throw(ArgumentError("DXF ellipse axis ratio must be between 0.000001 and 1."))
end

function _dxf_geometry(pair, curve::Union{DxfCircle,DxfArc,DxfEllipse})
    pair(100, curve isa DxfEllipse ? "AcDbEllipse" : "AcDbCircle")
    pair(10, curve.center[1])
    pair(20, curve.center[2])
    pair(30, 0.0)
    if curve isa DxfEllipse
        pair(11, curve.major[1])
        pair(21, curve.major[2])
        pair(31, 0.0)
        pair(40, curve.ratio)
        pair(41, 0.0)
        pair(42, 2pi)
    else
        pair(40, curve.radius)
        if curve isa DxfArc
            pair(100, "AcDbArc")
            pair(50, curve.start_deg)
            pair(51, curve.stop_deg)
        end
    end
end

function _validate_dxf_geometry(line::DxfLine)
    all(isfinite, line.start) && all(isfinite, line.stop) && line.start != line.stop ||
        throw(ArgumentError("DXF line endpoints must be finite and distinct."))
end

function _validate_dxf_geometry(path::DxfPolyline)
    points = path.points
    2 <= length(points) <= 65535 || throw(ArgumentError("Invalid DXF polyline vertex count."))
    all(point -> all(isfinite, point), points) &&
        all(i -> points[i] != points[i - 1], 2:length(points)) ||
        throw(ArgumentError("DXF polyline segments must be finite and nonzero."))
    if first(points) == last(points)
        any(point -> point != points[1] && point != points[2], points) ||
            throw(ArgumentError("Closed DXF polylines need three distinct vertices."))
    end
end

function _dxf_geometry(pair, line::DxfLine)
    pair(100, "AcDbLine")
    for (index, point) in enumerate((line.start, line.stop))
        pair(9 + index, point[1])
        pair(19 + index, point[2])
        pair(29 + index, 0.0)
    end
end

function _dxf_geometry(pair, path::DxfPolyline)
    closed = first(path.points) == last(path.points)
    vertices = length(path.points) - Int(closed)
    pair(100, "AcDbPolyline")
    pair(90, vertices)
    pair(70, Int(closed))
    for index in 1:vertices
        x, y = path.points[index]
        pair(10, x)
        pair(20, y)
    end
end

function _dxf_identity(id::String)
    1 <= ncodeunits(id) <= 255 && occursin(r"\A[A-Za-z][A-Za-z0-9_.-]*\z", id) ||
        throw(ArgumentError("DXF identity must be a portable string of at most 255 bytes."))
    return id
end

write_dxf_lines(lines::AbstractVector{DxfLine}, view::String, revision::String; kwargs...) =
    write_dxf_entities(lines, view, revision; kwargs...)

"""Serialize a bounded ASCII AC1015 drawing with AIMORA XDATA. No filesystem access."""
function write_dxf_entities(entities::AbstractVector{<:DxfEntity}, view::String, revision::String;
    layer_states::AbstractDict{String,DxfLayerState} = Dict{String,DxfLayerState}(),
    strokes::AbstractDict{String,DxfStroke} = Dict{String,DxfStroke}(),
    blocks::AbstractVector{DxfBlock} = DxfBlock[],
    max_bytes::Int = 4 * 1024 * 1024)
    _dxf_identity(view)
    occursin(r"\A[0-9a-f]{64}\z", revision) || throw(ArgumentError("Invalid DXF revision."))
    0 < length(entities) <= 65535 || throw(ArgumentError("Expected 1 to 65535 DXF entities."))
    layers = Dict{String,Tuple{String,String}}()
    ids = Set{String}()
    layer_names = Dict{String,String}()
    definitions = Dict{String,String}()
    names = Set{String}()
    total = length(entities)
    for block in blocks
        total += 1 + length(block.members)
        total <= 65535 || throw(ArgumentError("Too many DXF block records."))
        _dxf_identity(block.id)
        !haskey(definitions, block.id) && !(uppercase(block.name) in names) &&
            1 <= ncodeunits(block.name) <= 255 && strip(block.name) == block.name &&
            occursin(r"\A[A-Za-z0-9_. -]+\z", block.name) ||
            throw(ArgumentError("Invalid or ambiguous DXF block name or identity."))
        !isempty(block.members) && all(isfinite, block.base) ||
            throw(ArgumentError("DXF blocks require members and a finite base point."))
        # Layer 0 would inherit the insertion layer instead of the member's own flags.
        any(member -> member.layer == "0", block.members) &&
            throw(ArgumentError("Rename block member layer 0 before export."))
        definitions[block.id] = block.name
        push!(names, uppercase(block.name))
    end
    Set(item.block_id for item in entities if item isa DxfInsert) == keys(definitions) ||
        throw(ArgumentError("DXF block references and definitions must match."))
    for entity in Iterators.flatten((entities, (member for block in blocks for member in block.members)))
        _dxf_identity(entity.id)
        _dxf_identity(entity.layer_id)
        (entity.id in ids || haskey(definitions, entity.id)) && throw(ArgumentError("Duplicate DXF entity identity."))
        push!(ids, entity.id)
        name = entity.layer
        1 <= ncodeunits(name) <= 255 && strip(name) == name &&
            occursin(r"\A[A-Za-z0-9_. -]+\z", name) && uppercase(name) != "DEFPOINTS" ||
            throw(ArgumentError("Unsupported DXF layer name."))
        entry = (entity.layer_id, name)
        get!(layers, uppercase(name), entry) == entry &&
            get!(layer_names, entity.layer_id, name) == name ||
            throw(ArgumentError("Ambiguous DXF layer name or identity."))
        entity isa Union{DxfInsert,DxfText} && haskey(strokes, entity.id) &&
            throw(ArgumentError("Stroke overrides require geometry."))
        _validate_dxf_geometry(entity)
    end
    all(id -> haskey(layer_names, id), keys(layer_states)) ||
        throw(ArgumentError("DXF layer settings must identify a used layer."))
    all(id -> id in ids, keys(strokes)) ||
        throw(ArgumentError("DXF strokes must identify exported geometry."))

    io = IOBuffer()
    function pair(code, value)
        print(io, code, "\r\n", value, "\r\n")
        position(io) <= max_bytes || throw(ArgumentError("DXF output exceeds its byte limit."))
    end
    handle = Ref(16)
    function record(kind, subclass, owner = nothing)
        pair(0, kind)
        pair(5, string(handle[], base = 16))
        handle[] += 1
        isnothing(owner) || pair(330, owner)
        pair(100, subclass)
    end
    function table(name, count)
        pair(0, "TABLE")
        pair(2, name)
        pair(5, string(handle[], base = 16))
        handle[] += 1
        pair(100, "AcDbSymbolTable")
        pair(70, count)
    end
    pair(0, "SECTION")
    pair(2, "HEADER")
    pair(9, "\$ACADVER")
    pair(1, "AC1015")
    pair(9, "\$INSUNITS")
    pair(70, 4)
    pair(0, "ENDSEC")
    pair(0, "SECTION")
    pair(2, "TABLES")
    table("APPID", 1)
    record("APPID", "AcDbSymbolTableRecord")
    pair(100, "AcDbRegAppTableRecord")
    pair(2, "AIMORA")
    pair(70, 0)
    pair(0, "ENDTAB")
    if !isempty(strokes)
        used = Set(stroke.pattern for stroke in values(strokes))
        push!(used, :solid)
        table("LTYPE", length(used))
        for key in keys(_DXF_PATTERNS)
            key in used || continue
            name, lengths = _DXF_PATTERNS[key]
            record("LTYPE", "AcDbSymbolTableRecord")
            pair(100, "AcDbLinetypeTableRecord")
            pair(2, name)
            pair(70, 0)
            pair(3, name)
            pair(72, 65)
            pair(73, length(lengths))
            pair(40, sum(abs, lengths; init = 0))
            for segment in lengths
                pair(49, segment)
                pair(74, 0)
            end
        end
        pair(0, "ENDTAB")
    end
    table("LAYER", length(layers))
    for (id, name) in sort!(collect(values(layers)))
        record("LAYER", "AcDbSymbolTableRecord")
        pair(100, "AcDbLayerTableRecord")
        pair(2, name)
        pair(70, 0)
        state = get(layer_states, id, DxfLayerState(true, true))
        pair(62, state.visible ? 7 : -7)
        pair(6, "CONTINUOUS")
        state.printable || pair(290, 0)
        pair(1001, "AIMORA")
        pair(1000, id)
    end
    pair(0, "ENDTAB")
    ordered = sort(collect(blocks); by = block -> block.id)
    owners = Dict{String,String}()
    if !isempty(ordered)
        table("BLOCK_RECORD", length(ordered))
        for block in ordered
            owners[block.id] = string(handle[], base = 16)
            record("BLOCK_RECORD", "AcDbSymbolTableRecord")
            pair(100, "AcDbBlockTableRecord")
            pair(2, block.name)
        end
        pair(0, "ENDTAB")
    end
    pair(0, "ENDSEC")
    function metadata(values)
        pair(1001, "AIMORA")
        for value in values
            pair(1000, value)
        end
    end
    function emit(entity, owner = nothing)
        record(_dxf_kind(entity), "AcDbEntity", owner)
        pair(8, entity.layer)
        if haskey(strokes, entity.id)
            stroke = strokes[entity.id]
            pair(6, first(_DXF_PATTERNS[stroke.pattern]))
            isnothing(stroke.weight) || pair(370, stroke.weight)
        end
        if entity isa DxfInsert
            pair(100, "AcDbBlockReference")
            pair(2, definitions[entity.block_id])
            pair(10, entity.point[1])
            pair(20, entity.point[2])
        else
            _dxf_geometry(pair, entity)
        end
        metadata((entity.id, entity.layer_id, view, revision))
        entity isa DxfInsert && pair(1000, entity.block_id)
    end
    if !isempty(ordered)
        pair(0, "SECTION")
        pair(2, "BLOCKS")
        for block in ordered
            owner = owners[block.id]
            record("BLOCK", "AcDbEntity", owner)
            pair(8, "0")
            pair(100, "AcDbBlockBegin")
            pair(2, block.name)
            pair(70, 0)
            pair(10, block.base[1])
            pair(20, block.base[2])
            pair(3, block.name)
            pair(1, "")
            metadata((block.id, view, revision))
            for member in sort(block.members; by = item -> item.id)
                emit(member, owner)
            end
            record("ENDBLK", "AcDbEntity", owner)
            pair(8, "0")
            pair(100, "AcDbBlockEnd")
        end
        pair(0, "ENDSEC")
    end
    pair(0, "SECTION")
    pair(2, "ENTITIES")
    for entity in sort(collect(entities); by = item -> item.id)
        emit(entity)
    end
    pair(0, "ENDSEC")
    pair(0, "EOF")
    return String(take!(io))
end
