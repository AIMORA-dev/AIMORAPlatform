# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
export DxfLine, write_dxf_lines

"""An independent model-space line. Coordinates are Cartesian millimetres."""
struct DxfLine
    id::String
    layer_id::String
    layer::String
    start::NTuple{2,Float64}
    stop::NTuple{2,Float64}
end

function _dxf_identity(id::String)
    1 <= ncodeunits(id) <= 255 && occursin(r"\A[A-Za-z][A-Za-z0-9_.-]*\z", id) ||
        throw(ArgumentError("DXF identity must be a portable string of at most 255 bytes."))
    return id
end

"""Serialize a bounded ASCII AC1015 drawing with AIMORA XDATA. No filesystem access."""
function write_dxf_lines(lines::AbstractVector{DxfLine}, view::String, revision::String;
    max_bytes::Int = 4 * 1024 * 1024)
    _dxf_identity(view)
    occursin(r"\A[0-9a-f]{64}\z", revision) || throw(ArgumentError("Invalid DXF revision."))
    0 < length(lines) <= 65535 || throw(ArgumentError("Expected 1 to 65535 DXF lines."))
    layers = Dict{String,Tuple{String,String}}()
    ids = Set{String}()
    layer_names = Dict{String,String}()
    for line in lines
        _dxf_identity(line.id)
        _dxf_identity(line.layer_id)
        line.id in ids && throw(ArgumentError("Duplicate DXF entity identity."))
        push!(ids, line.id)
        name = line.layer
        1 <= ncodeunits(name) <= 255 && strip(name) == name &&
            occursin(r"\A[A-Za-z0-9_. -]+\z", name) && uppercase(name) != "DEFPOINTS" ||
            throw(ArgumentError("Unsupported DXF layer name."))
        entry = (line.layer_id, name)
        get!(layers, uppercase(name), entry) == entry &&
            get!(layer_names, line.layer_id, name) == name ||
            throw(ArgumentError("Ambiguous DXF layer name or identity."))
        all(isfinite, line.start) && all(isfinite, line.stop) && line.start != line.stop ||
            throw(ArgumentError("DXF line endpoints must be finite and distinct."))
    end

    io = IOBuffer()
    function pair(code, value)
        print(io, code, "\r\n", value, "\r\n")
        position(io) <= max_bytes || throw(ArgumentError("DXF output exceeds its byte limit."))
    end
    handle = Ref(16)
    function record(kind, subclass)
        pair(0, kind)
        pair(5, string(handle[], base = 16))
        handle[] += 1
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
    table("LAYER", length(layers))
    for (id, name) in sort!(collect(values(layers)))
        record("LAYER", "AcDbSymbolTableRecord")
        pair(100, "AcDbLayerTableRecord")
        pair(2, name)
        pair(70, 0)
        pair(62, 7)
        pair(6, "CONTINUOUS")
        pair(1001, "AIMORA")
        pair(1000, id)
    end
    pair(0, "ENDTAB")
    pair(0, "ENDSEC")
    pair(0, "SECTION")
    pair(2, "ENTITIES")
    for line in sort(collect(lines); by = item -> item.id)
        record("LINE", "AcDbEntity")
        pair(8, line.layer)
        pair(100, "AcDbLine")
        for (index, point) in enumerate((line.start, line.stop))
            pair(9 + index, point[1])
            pair(19 + index, point[2])
            pair(29 + index, 0.0)
        end
        pair(1001, "AIMORA")
        for value in (line.id, line.layer_id, view, revision)
            pair(1000, value)
        end
    end
    pair(0, "ENDSEC")
    pair(0, "EOF")
    return String(take!(io))
end
