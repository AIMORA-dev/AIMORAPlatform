# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

export SheetArtwork, sheet_frame_artwork

"""Paper-space rules and labelled cells, in millimetres from the upper left."""
struct SheetArtwork
    rules::Vector{NTuple{5,Float64}} # x1, y1, x2, y2, lineweight
    cells::Vector{Tuple{NTuple{4,Float64},String}} # x, y, width, height, text
    symbols::Vector{Tuple{NTuple{4,Float64},String}} # legend rectangle and registered symbol ID
end

SheetArtwork(rules, cells) = SheetArtwork(rules, cells, Tuple{NTuple{4,Float64},String}[])

function sheet_frame_artwork(width::Real, height::Real, margin::Real, columns::Int, rows::Int)
    w, h, m = Float64(width), Float64(height), Float64(margin)
    all(isfinite, (w, h, m)) && m > 0 && w > 2m && h > 2m ||
        throw(ArgumentError("The paper frame must fit inside the sheet."))
    1 <= columns <= 99 && 1 <= rows <= 26 || throw(ArgumentError("Invalid zone counts."))
    rules = NTuple{5,Float64}[]
    cells = Tuple{NTuple{4,Float64},String}[]
    right, bottom = w - m, h - m
    for y in (m, bottom)
        push!(rules, (m, y, right, y, 0.5))
    end
    for x in (m, right)
        push!(rules, (x, m, x, bottom, 0.5))
    end
    dx, dy = (w - 2m) / columns, (h - 2m) / rows
    for i in 1:columns
        x = m + (i - 1) * dx
        for y in (0.0, bottom)
            push!(cells, ((x, y, dx, m), string(i)))
            i > 1 && push!(rules, (x, y, x, y + m, 0.25))
        end
    end
    for j in 1:rows
        y = m + (j - 1) * dy
        for x in (0.0, right)
            push!(cells, ((x, y, m, dy), string('A' + (j - 1))))
            j > 1 && push!(rules, (x, y, x + m, y, 0.25))
        end
    end
    return SheetArtwork(rules, cells)
end

export SheetTitleBinding, sheet_title_artwork

"""A title block bound to a specific project, document order and paper sheet."""
struct SheetTitleBinding
    project_id::String
    sheet_id::String
    project_name::String
    sheet_name::String
    number::Int
    total::Int
    revisions::Vector{NTuple{4,String}}
end

function sheet_title_artwork(width::Real, height::Real, margin::Real, title::SheetTitleBinding; top_aligned::Bool = false)
    w, h, m = Float64(width), Float64(height), Float64(margin)
    all(isfinite, (w, h, m)) && m >= 0 && w - 2m >= 160 && h - 2m >= 24 + 7 * length(title.revisions) ||
        throw(ArgumentError("Allow 160 mm width and room for the title and revision rows."))
    1 <= title.number <= title.total && 1 <= length(title.revisions) <= 6 &&
        all(s -> !isempty(strip(s)), (title.project_id, title.sheet_id, title.project_name, title.sheet_name)) ||
        throw(ArgumentError("Unresolved project, sheet or revision binding."))
    rules = NTuple{5,Float64}[]
    cells = Tuple{NTuple{4,Float64},String}[]
    bottom = top_aligned ? m + 24 + 7 * length(title.revisions) : h - m
    left, top = w - m - 160, bottom - 24 - 7 * length(title.revisions)
    function row(y, depth, widths, labels)
        x = left
        push!(rules, (x, y, w - m, y, 0.35))
        for (extent, label) in zip(widths, labels)
            push!(rules, (x, y, x, y + depth, 0.25))
            push!(cells, ((x, y, extent, depth), label))
            x += extent
        end
    end
    row(top, 9.0, (160.0,), (title.project_name,))
    row(top + 9, 8.0, (120.0, 40.0), (title.sheet_name, "Sheet $(title.number) / $(title.total)"))
    widths = (20.0, 66.0, 37.0, 37.0)
    row(top + 17, 7.0, widths, ("Revision", "Description", "Drawn by", "Approved by"))
    for (index, (revision, description, author, approver)) in enumerate(title.revisions)
        row(top + 17 + 7 * index, 7.0, widths,
            (revision, description, author, isempty(approver) ? "Pending" : approver))
    end
    push!(rules, (left, bottom, w - m, bottom, 0.35), (w - m, top, w - m, bottom, 0.35))
    return SheetArtwork(rules, cells)
end

export SheetEquipmentBinding, sheet_index_artwork

"""A single project asset with its model, rating and projected sheet references."""
struct SheetEquipmentBinding
    id::String
    name::String
    model::String
    symbol::String
    rating::String
    pages::Vector{String}
end

function sheet_index_artwork(width::Real, height::Real, margin::Real, equipment::Bool,
    legend::Bool, notes::Vector{String}, assets::Vector{SheetEquipmentBinding})
    w, h, m = Float64(width), Float64(height), Float64(margin)
    all(isfinite, (w, h, m)) && m >= 0 && w - 2m >= 160 ||
        throw(ArgumentError("Allow 160 mm width for the sheet index."))
    allunique(a.id for a in assets) || throw(ArgumentError("Duplicate schedule owner."))
    rules = NTuple{5,Float64}[]
    cells = Tuple{NTuple{4,Float64},String}[]
    marks = Tuple{NTuple{4,Float64},String}[]
    y = m
    function row(widths, labels)
        y + 7 <= h - m || throw(ArgumentError("The sheet index needs a taller sheet or fewer rows."))
        x = m
        push!(rules, (m, y, m + 160, y, 0.35))
        for (extent, label) in zip(widths, labels)
            push!(rules, (x, y, x, y + 7, 0.25))
            push!(cells, ((x, y, extent, 7.0), label))
            x += extent
        end
        push!(rules, (x, y, x, y + 7, 0.25))
        y += 7
    end
    line(text) = row((160.0,), (text,))
    if equipment
        line("Equipment and cable schedule")
        sizes = (28.0, 40.0, 56.0, 36.0)
        row(sizes, ("Tag", "Model", "Values", "Sheet / zone"))
        isempty(assets) && line("No registered equipment")
        for a in sort(assets; by = a -> (lowercase(a.name), a.id))
            row(sizes, (a.name, a.model, isempty(a.rating) ? "—" : a.rating,
                isempty(a.pages) ? "Unplaced" : join(a.pages, ", ")))
        end
    end
    if legend
        line("Symbol legend")
        symbols = sort!(unique([(a.symbol, a.model) for a in assets if !isempty(a.symbol)]))
        isempty(symbols) && line("No registered symbols")
        for (symbol, model) in symbols
            push!(marks, ((m + 1, y + 0.5, 18.0, 6.0), symbol))
            row((20.0, 70.0, 70.0), ("", symbol, model))
        end
    end
    if !isempty(notes)
        line("General notes")
        for (index, note) in enumerate(notes)
            line(string(index, ". ", note))
        end
    end
    push!(rules, (m, y, m + 160, y, 0.35))
    return SheetArtwork(rules, cells, marks)
end

export model_window_placement

"""Place a model rectangle (left, top, right, bottom) on paper, without mutating a drawing."""
function model_window_placement(width::Float64, height::Float64, margin::Float64,
    window::NTuple{4,Float64}; scale::Union{Nothing,Float64} = nothing, center::Bool = true)
    all(isfinite, (width, height, margin, window...)) &&
        0 <= margin && 2margin < min(width, height) ||
        throw(ArgumentError("Choose positive paper dimensions and a margin that fits."))
    left, top, right, bottom = window
    w, h = right - left, bottom - top
    isfinite(w) && isfinite(h) && min(w, h) > 0 ||
        throw(ArgumentError("The bottom right corner must follow the top left corner."))
    usable_width, usable_height = width - 2margin, height - 2margin
    factor = isnothing(scale) ? min(usable_width / w, usable_height / h) : scale
    isfinite(factor) && factor > 0 || throw(ArgumentError("Choose a positive plot scale."))
    dx, dy = w * factor, h * factor
    dx <= usable_width + 8eps(width) && dy <= usable_height + 8eps(height) ||
        throw(ArgumentError("The model window would be clipped. Reduce the scale or choose Fit."))
    x = center ? (width - dx) / 2 : margin
    y = center ? (height - dy) / 2 : margin
    origin = (x - left * factor, y - top * factor)
    all(isfinite, origin) && min(dx, dy) > 0 || throw(ArgumentError("Window exceeds plot range."))
    return (; origin, clip = (x, y, dx, dy), scale = factor)
end
