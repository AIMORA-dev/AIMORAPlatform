# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""Reject oversized or deeply nested clipboard JSON before invoking its parser."""
function _check_drafting_clipboard_json(text::AbstractString; max_bytes::Int = 1_048_576)
    0 < max_bytes <= 16 * 1024 * 1024 ||
        throw(ArgumentError("clipboard byte limit must be between 1 byte and 16 MiB"))
    0 < ncodeunits(text) <= max_bytes ||
        throw(ArgumentError("clipboard JSON is empty or exceeds its byte limit"))
    depth = 0
    quoted = false
    escaped = false
    for byte in codeunits(text)
        if quoted
            if escaped
                escaped = false
            elseif byte == UInt8('\\')
                escaped = true
            elseif byte == UInt8('"')
                quoted = false
            end
        elseif byte == UInt8('"')
            quoted = true
        elseif byte == UInt8('{') || byte == UInt8('[')
            depth += 1
            depth <= 32 || throw(ArgumentError("clipboard JSON exceeds nesting limit"))
        elseif byte == UInt8('}') || byte == UInt8(']')
            depth -= 1
            depth >= 0 || throw(ArgumentError("clipboard JSON has unmatched delimiters"))
        end
    end
    !quoted && depth == 0 || throw(ArgumentError("clipboard JSON is incomplete"))
    return nothing
end

function _encode_drafting_clipboard_json(clipboard::AIMORAProject.DraftingClipboard;
    max_bytes::Int = 1_048_576)
    payload = AIMORAProject.drafting_clipboard_payload(clipboard)
    text = JSON3.write(payload)
    _check_drafting_clipboard_json(text; max_bytes)
    return text
end

function _decode_drafting_clipboard_json(text::AbstractString; max_bytes::Int = 1_048_576)
    _check_drafting_clipboard_json(text; max_bytes)
    payload = JSON3.read(text, Dict{String,Any})
    return AIMORAProject.drafting_clipboard_from_payload(payload)
end
