## Interactive stacktrace picker and error report formatting
##
## Built on the terminal fuzzy finder in `fuzzy.jl`: lets the user browse failed
## targets one at a time after a `keep_going = true` / `error = :continue` run
## (or any time from the REPL via `pick_errors()`), inspect stacktraces in full
## screen or split view, and optionally print or log all stacktraces on exit.

"Internal test switch to allow running the interactive picker on non-TTY buffers."
const ERROR_VIEWER_NON_TTY = ScopedValue{Bool}(false)

"A failed target (or branch) ready to browse or write to a report."
struct ErrorEntry
    key::String
    error::String
    traceback::Vector{String}
    built_at::String
end

"One wrapped logical line in the stacktrace viewer."
struct ViewerLine
    kind::Symbol # :error_head, :error_body, :heading, :frame, :dim, :blank
    text::String
end

"""
    collect_error_entries(s::Store; keys = nothing) -> Vector{ErrorEntry}

Load errored targets from `s`. When `keys` is given, only those keys are loaded
in the given order; otherwise every record with a non-empty `error` field is
returned.
"""
function collect_error_entries(s::Store; keys = nothing)
    entries = ErrorEntry[]
    if keys === nothing
        for k in meta_keys(s)
            r = read_meta(s, k)
            r === nothing && continue
            isempty(r.error) && continue
            push!(entries, ErrorEntry(k, r.error, r.traceback, r.built_at))
        end
    else
        for k in keys
            ks = string(k)
            r = read_meta(s, ks)
            if r === nothing
                push!(entries, ErrorEntry(ks, "", String[], ""))
            else
                push!(entries, ErrorEntry(ks, r.error, r.traceback, r.built_at))
            end
        end
    end
    return entries
end

## Plain / styled multi-target error report (stdout and .targets.log)

const REPORT_RULE = repeat('=', 80)

function entry_timestamp(entry::ErrorEntry)
    isempty(entry.built_at) || return entry.built_at
    return Dates.format(Dates.now(Dates.UTC), Dates.ISODateTimeFormat)
end

"""
    write_error_report(io::IO, entries::Vector{ErrorEntry}; styled = false)

Write every error and its stacktrace to `io`, separated by clear target headers
and blank lines. With `styled = false`, plain UTF-8 text is emitted (suitable
for `.targets.log` and editors with log tree-sitter grammars).
"""
function write_error_report(
    io::IO,
    entries::AbstractVector{ErrorEntry};
    styled::Bool = false,
)
    use_color = styled && get(io, :color, false)::Bool
    for (idx, entry) in enumerate(entries)
        idx > 1 && print(io, "\n\n\n")
        ts = entry_timestamp(entry)
        header = "$ts ERROR target=$(entry.key)"
        if use_color
            printstyled(io, REPORT_RULE, "\n"; color = :light_black)
            printstyled(io, header, "\n"; color = :red, bold = true)
            printstyled(io, REPORT_RULE, "\n\n"; color = :light_black)
        else
            print(io, REPORT_RULE, "\n", header, "\n", REPORT_RULE, "\n\n")
        end
        msg = isempty(entry.error) ? "(no error message recorded)" : entry.error
        print(io, msg, "\n")
        if !isempty(entry.traceback)
            if use_color
                printstyled(io, "\nStacktrace:\n"; color = :cyan, bold = true)
                for (i, frame) in enumerate(entry.traceback)
                    print_colored_frame(io, "  [$i] $frame")
                    print(io, "\n")
                end
            else
                print(io, "\nStacktrace:\n")
                for (i, frame) in enumerate(entry.traceback)
                    print(io, "  [", i, "] ", frame, "\n")
                end
            end
        else
            if use_color
                printstyled(io, "\n(no stacktrace recorded)\n"; color = :light_black)
            else
                print(io, "\n(no stacktrace recorded)\n")
            end
        end
    end
    return nothing
end

"""
    log_error_report(path::AbstractString, entries::Vector{ErrorEntry}) -> String

Write all error stacktraces in `entries` to `path` as plain log text, creating
parent directories as needed. Returns `String(path)`.
"""
function log_error_report(path::AbstractString, entries::AbstractVector{ErrorEntry})
    dest = String(path)
    mkpath(dirname(abspath(dest)))
    atomic_write(dest) do tmp
        open(tmp, "w") do f
            write_error_report(f, entries; styled = false)
        end
    end
    return dest
end

function apply_error_exit_action(
    action::Symbol,
    entries::AbstractVector{ErrorEntry};
    log_path::AbstractString,
    io::IO,
)
    isempty(entries) && return action
    if action === :print || action === :both
        write_error_report(io, entries; styled = true)
    end
    if action === :log || action === :both
        written = log_error_report(log_path, entries)
        println(io, "Logged $(plural(length(entries), "error")) to $written")
    end
    return action
end

## Key decoding for the error viewer

const VIEWER_CONTROL_KEYS = Dict(
    '\r' => :enter,
    '\n' => :enter,
    '\x7f' => :backspace,
    '\b' => :backspace,
    '\x03' => :cancel,          # ctrl-c
    '\x04' => :half_page_down,  # ctrl-d (vim)
    '\x15' => :half_page_up,    # ctrl-u (vim)
    '\x05' => :scroll_down,     # ctrl-e (vim)
    '\x19' => :scroll_up,       # ctrl-y (vim)
    '\x10' => :up,              # ctrl-p
    '\x0e' => :down,            # ctrl-n
    '\x17' => :clear_query,     # ctrl-w
)

const VIEWER_ESCAPE_KEYS = Dict(
    "A" => :up,
    "B" => :down,
    "5~" => :pageup,
    "6~" => :pagedown,
)

function read_viewer_key(io::IO)
    eof(io) && return :eof
    c = read(io, Char)
    c == '\e' && return read_viewer_escape(io)
    haskey(VIEWER_CONTROL_KEYS, c) && return VIEWER_CONTROL_KEYS[c]
    return isprint(c) ? c : :none
end

function read_viewer_escape(io::IO)
    bytesavailable(io) == 0 && return :escape
    # Only consume '[' or 'O' escape intros so scripted inputs like "\eq"
    # keep 'q' intact as the next key after Esc.
    next_byte = peek(io, UInt8)
    (next_byte == UInt8('[') || next_byte == UInt8('O')) || return :escape
    read(io, UInt8)
    sequence = Char[]
    while !eof(io)
        c = read(io, Char)
        push!(sequence, c)
        '@' <= c <= '~' && break
    end
    return get(VIEWER_ESCAPE_KEYS, String(sequence), :none)
end

## Text wrapping and padding helpers

function wrap_single_line(
    line::AbstractString,
    width::Int;
    first_prefix::AbstractString = "",
    cont_prefix::AbstractString = "",
)
    w = max(width, 1)
    out = String[]
    prefix = String(first_prefix)
    pw = textwidth(prefix)
    buf = IOBuffer()
    print(buf, prefix)
    col = pw
    if isempty(line)
        push!(out, prefix)
        return out
    end
    for c in line
        cw = textwidth(c)
        if col > pw && col + cw > w
            push!(out, String(take!(buf)))
            prefix = String(cont_prefix)
            pw = min(textwidth(prefix), max(w - 1, 0))
            if textwidth(prefix) > pw
                prefix = String(clip(collect(prefix), pw))
            end
            print(buf, prefix)
            col = textwidth(prefix)
        end
        print(buf, c)
        col += cw
    end
    push!(out, String(take!(buf)))
    return out
end

function build_detail_lines(entry::ErrorEntry, width::Int)
    lines = ViewerLine[]
    w = max(width, 1)
    msg = isempty(entry.error) ? "(no error message recorded)" : entry.error
    for (idx, raw) in enumerate(split(msg, '\n'))
        kind = idx == 1 ? :error_head : :error_body
        for wrapped in wrap_single_line(raw, w)
            push!(lines, ViewerLine(kind, wrapped))
        end
    end
    push!(lines, ViewerLine(:blank, ""))
    if isempty(entry.traceback)
        push!(lines, ViewerLine(:dim, "(no stacktrace recorded)"))
    else
        push!(lines, ViewerLine(:heading, "Stacktrace:"))
        for (i, frame) in enumerate(entry.traceback)
            prefix = "  [$i] "
            cont = repeat(' ', textwidth(prefix))
            for raw in split(frame, '\n')
                for wrapped in wrap_single_line(
                    raw,
                    w;
                    first_prefix = prefix,
                    cont_prefix = cont,
                )
                    push!(lines, ViewerLine(:frame, wrapped))
                end
                prefix = cont
            end
        end
    end
    return lines
end

function pad_to_width(s::AbstractString, width::Int)
    clipped = String(clip(collect(String(s)), width))
    rem = width - textwidth(clipped)
    return rem > 0 ? clipped * repeat(' ', rem) : clipped
end

function first_line_preview(s::AbstractString)
    nl = findfirst('\n', s)
    head = nl === nothing ? s : SubString(s, 1, prevind(s, nl))
    return strip(replace(head, '\r' => ' '))
end

function error_list_label(entry::ErrorEntry)
    msg = first_line_preview(entry.error)
    return isempty(msg) ? entry.key : "$(entry.key)  $msg"
end

## Interactive viewer state and rendering

mutable struct ErrorViewer
    const entries::Vector{ErrorEntry}
    const finder::Finder
    const layout::Symbol
    const split::Float64
    mode::Symbol       # :list or :detail
    scroll::Int        # 0-based line offset in stacktrace view/preview
    last_entry::Int    # index into entries for scroll tracking
    last_key::String   # human-readable badge of the last navigation/action key
end

function ErrorViewer(
    entries::Vector{ErrorEntry};
    layout::Symbol = :fullscreen,
    split::Float64 = DEFAULT_ERROR_VIEWER_SPLIT,
    list_height::Int = max(length(entries), 1),
)
    labels = [error_list_label(e) for e in entries]
    finder = Finder(labels; multiple = false, height = max(list_height, 1))
    first_idx = isempty(entries) ? 0 : 1
    return ErrorViewer(entries, finder, layout, split, :list, 0, first_idx, "")
end

function viewer_key_badge(key::Union{Char, Symbol}, outcome::Symbol, mode::Symbol)
    outcome === :debug && return "[d: debug (break_on(:error))]"
    outcome === :step_debug && return "[s: step (failing_frame)]"
    outcome === :rerun && return "[r: rerun]"
    outcome === :exit && return (key === :escape ? "[Esc: exit]" : "[q: exit]")
    key === :enter && return "[Enter]"
    key === :escape && return "[Esc]"
    key === :half_page_down && return "[Ctrl-D]"
    key === :half_page_up && return "[Ctrl-U]"
    key === :scroll_down && return "[Ctrl-E]"
    key === :scroll_up && return "[Ctrl-Y]"
    key === :pagedown && return "[PgDn]"
    key === :pageup && return "[PgUp]"
    key === :up && return "[↑]"
    key === :down && return "[↓]"
    key === :clear_query && return "[Ctrl-W]"
    if mode === :detail && key isa Char && key in ('j', 'k', 'g', 'G')
        return "[$key]"
    end
    return ""
end

function picker_key_flash_seconds()
    raw = get(ENV, "ARCHER_PICKER_KEY_FLASH", "")
    isempty(raw) && return 0.0
    val = tryparse(Float64, raw)
    return (val !== nothing && isfinite(val) && val > 0) ? val : 0.0
end

function sync_selected_entry!(v::ErrorViewer)
    idx = current(v.finder)
    new_idx = idx === nothing ? 0 : idx
    if new_idx != v.last_entry
        v.last_entry = new_idx
        v.scroll = 0
    end
    return new_idx
end

avail_rows(rows::Int, full_screen::Bool) = full_screen ? max(rows, 6) : max(rows - 1, 6)

function detail_body_height(v::ErrorViewer, rows::Int; full_screen::Bool = false)
    avail = avail_rows(rows, full_screen)
    if v.mode === :detail || v.layout === :vertical
        return max(avail - 3, 1)
    elseif v.layout === :horizontal
        list_total = clamp(round(Int, (avail - 2) * v.split), 3, max(3, avail - 5))
        preview_total = max(avail - 2 - list_total, 2)
        return max(preview_total - 1, 1)
    end
    return max(avail - 3, 1)
end

function detail_width(v::ErrorViewer, cols::Int)
    w = max(cols - 1, 10)
    if v.mode === :detail || v.layout !== :vertical
        return w
    end
    left_w = clamp(round(Int, (w - 3) * v.split), 14, max(14, w - 16))
    return max(w - left_w - 3, 10)
end

function list_pane_height(v::ErrorViewer, rows::Int; full_screen::Bool = false)
    avail = avail_rows(rows, full_screen)
    if v.layout === :horizontal && v.mode === :list
        list_total = clamp(round(Int, (avail - 2) * v.split), 3, max(3, avail - 5))
        return max(list_total - 2, 1)
    end
    return max(avail - 3, 1)
end

function scroll_detail!(
    v::ErrorViewer,
    delta::Int,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    idx = current(v.finder)
    idx === nothing && return nothing
    body_h = detail_body_height(v, rows; full_screen)
    total = length(build_detail_lines(v.entries[idx], detail_width(v, cols)))
    max_scroll = max(total - body_h, 0)
    v.scroll = clamp(v.scroll + delta, 0, max_scroll)
    return nothing
end

function scroll_to_bottom!(
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    idx = current(v.finder)
    idx === nothing && return nothing
    body_h = detail_body_height(v, rows; full_screen)
    total = length(build_detail_lines(v.entries[idx], detail_width(v, cols)))
    v.scroll = max(total - body_h, 0)
    return nothing
end

function move_list!(v::ErrorViewer, delta::Int, rows::Int; full_screen::Bool = false)
    f = v.finder
    isempty(f.matches) && return nothing
    h = list_pane_height(v, rows; full_screen)
    f.cursor = clamp(f.cursor + delta, 1, length(f.matches))
    f.offset = clamp(f.offset, f.cursor - h, f.cursor - 1)
    sync_selected_entry!(v)
    return nothing
end

function handle_viewer_key!(
    v::ErrorViewer,
    key::Union{Char, Symbol},
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    key === :cancel && return :cancel
    key === :eof && return :cancel
    if v.mode === :detail
        body_h = detail_body_height(v, rows; full_screen)
        half = max(1, body_h ÷ 2)
        if key === :escape
            v.mode = :list
        elseif key === 'q' || key === 'Q'
            return :exit
        elseif key === 'd' || key === 'D'
            return :debug
        elseif key === 's' || key === 'S'
            return :step_debug
        elseif key === 'r' || key === 'R'
            return :rerun
        elseif key === :half_page_down
            scroll_detail!(v, half, rows, cols; full_screen)
        elseif key === :half_page_up
            scroll_detail!(v, -half, rows, cols; full_screen)
        elseif key === :pagedown
            scroll_detail!(v, body_h, rows, cols; full_screen)
        elseif key === :pageup
            scroll_detail!(v, -body_h, rows, cols; full_screen)
        elseif key === :scroll_down || key === :down || key === 'j'
            scroll_detail!(v, 1, rows, cols; full_screen)
        elseif key === :scroll_up || key === :up || key === 'k'
            scroll_detail!(v, -1, rows, cols; full_screen)
        elseif key === 'g'
            v.scroll = 0
        elseif key === 'G'
            scroll_to_bottom!(v, rows, cols; full_screen)
        end
        return :continue
    end

    # mode === :list
    in_split = v.layout === :horizontal || v.layout === :vertical
    if key === :escape
        return :exit
    elseif key === :enter
        if current(v.finder) !== nothing
            v.mode = :detail
            in_split || (v.scroll = 0)
        end
    elseif key isa Char
        set_query!(v.finder, v.finder.query * key)
        sync_selected_entry!(v)
    elseif key === :backspace
        isempty(v.finder.query) || set_query!(v.finder, chop(v.finder.query))
        sync_selected_entry!(v)
    elseif key === :clear_query
        set_query!(v.finder, "")
        sync_selected_entry!(v)
    elseif key === :up
        move_list!(v, -1, rows; full_screen)
    elseif key === :down
        move_list!(v, 1, rows; full_screen)
    elseif in_split && key === :half_page_down
        body_h = detail_body_height(v, rows; full_screen)
        scroll_detail!(v, max(1, body_h ÷ 2), rows, cols; full_screen)
    elseif in_split && key === :half_page_up
        body_h = detail_body_height(v, rows; full_screen)
        scroll_detail!(v, -max(1, body_h ÷ 2), rows, cols; full_screen)
    elseif in_split && key === :scroll_down
        scroll_detail!(v, 1, rows, cols; full_screen)
    elseif in_split && key === :scroll_up
        scroll_detail!(v, -1, rows, cols; full_screen)
    elseif key === :pageup
        if in_split
            scroll_detail!(v, -detail_body_height(v, rows; full_screen), rows, cols; full_screen)
        else
            move_list!(v, -list_pane_height(v, rows; full_screen), rows; full_screen)
        end
    elseif key === :pagedown
        if in_split
            scroll_detail!(v, detail_body_height(v, rows; full_screen), rows, cols; full_screen)
        else
            move_list!(v, list_pane_height(v, rows; full_screen), rows; full_screen)
        end
    end
    return :continue
end

function print_viewer_line(io::IO, vl::ViewerLine, width::Int)
    text = String(clip(collect(vl.text), width))
    if vl.kind === :error_head
        printstyled(io, text; color = :red, bold = true)
    elseif vl.kind === :error_body
        printstyled(io, text; color = :red)
    elseif vl.kind === :heading
        printstyled(io, text; color = :cyan, bold = true)
    elseif vl.kind === :dim
        printstyled(io, text; color = :light_black)
    elseif vl.kind === :frame
        print_colored_frame(io, text)
    end
    return nothing
end

function scroll_badge(scroll::Int, body_h::Int, total::Int)
    total == 0 && return ""
    total <= body_h && return "all $total lines"
    first_ln = scroll + 1
    last_ln = min(scroll + body_h, total)
    pct = round(Int, 100 * last_ln / total)
    arrows = (scroll > 0 ? "↑" : "") * (last_ln < total ? "↓" : "")
    suffix = isempty(arrows) ? "" : " $arrows"
    return "lines $first_ln-$last_ln/$total ($pct%)$suffix"
end

function print_status_bar(io::IO, left::AbstractString, right::AbstractString, width::Int)
    l = String(left)
    r = String(right)
    gap = width - textwidth(l) - textwidth(r)
    bar = if gap >= 2 && !isempty(r)
        l * repeat(' ', gap) * r
    else
        pad_to_width(l, width)
    end
    printstyled(io, bar; reverse = true)
    return nothing
end

function render_detail_fullscreen(
    io::IO,
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    w = max(cols - 1, 10)
    idx = current(v.finder)
    idx === nothing && return 1
    entry = v.entries[idx]
    body_h = detail_body_height(v, rows; full_screen)
    lines = build_detail_lines(entry, w)
    v.scroll = clamp(v.scroll, 0, max(length(lines) - body_h, 0))

    badge = scroll_badge(v.scroll, body_h, length(lines))
    ts = isempty(entry.built_at) ? "" : " ($(entry.built_at))"
    left = "✖ $(entry.key)$ts"
    gap = w - textwidth(left) - textwidth(badge)
    if gap >= 2 && !isempty(badge)
        printstyled(io, left; color = :red, bold = true)
        print(io, repeat(' ', gap))
        printstyled(io, badge; color = :light_black)
    else
        printstyled(io, String(clip(collect(left), w)); color = :red, bold = true)
    end
    print(io, "\n")
    hint = "  esc: back · d: debug · s: step · r: rerun · q: exit · ctrl-u/d: page · ctrl-e/y: scroll"
    printstyled(io, String(clip(collect(hint), w)); color = :light_black)

    for row in 1:body_h
        print(io, "\n")
        i = v.scroll + row
        i <= length(lines) && print_viewer_line(io, lines[i], w)
    end
    print(io, "\n")
    status_left = isempty(v.last_key) ? " $(entry.key)" : " $(entry.key) │ $(v.last_key)"
    print_status_bar(io, status_left, "$(badge) ", w)
    return 3 + body_h
end

function render_list_fullscreen(
    io::IO,
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    w = max(cols - 1, 10)
    f = v.finder
    prompt = "Errors> "
    printstyled(io, prompt; bold = true)
    print(io, String(clip(collect(f.query), max(w - textwidth(prompt), 0))), "\n")
    count = "$(length(f.matches))/$(length(f.items))"
    hint = "  $count  enter: inspect · esc: exit"
    printstyled(io, String(clip(collect(hint), w)); color = :light_black)
    h = list_pane_height(v, rows; full_screen)
    for row in 1:h
        print(io, "\n")
        k = f.offset + row
        k <= length(f.matches) && render_row(io, f, k, cols)
    end
    print(io, "\n")
    status_left = isempty(v.last_key) ?
        " $count failed targets" :
        " $count failed targets │ $(v.last_key)"
    print_status_bar(
        io,
        status_left,
        "enter: inspect · esc: exit ",
        w,
    )
    return 3 + h
end

function render_split_horizontal(
    io::IO,
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    w = max(cols - 1, 10)
    avail = avail_rows(rows, full_screen)
    list_total = clamp(round(Int, (avail - 2) * v.split), 3, max(3, avail - 5))
    list_h = max(list_total - 2, 1)
    preview_total = max(avail - 2 - list_total, 2)
    preview_body_h = max(preview_total - 1, 1)

    f = v.finder
    prompt = "Errors> "
    printstyled(io, prompt; bold = true)
    print(io, String(clip(collect(f.query), max(w - textwidth(prompt), 0))), "\n")
    count = "$(length(f.matches))/$(length(f.items))"
    hint = "  $count  enter: fullscreen · ctrl-u/d: page · ctrl-e/y: scroll · esc: exit"
    printstyled(io, String(clip(collect(hint), w)); color = :light_black)
    n_printed = 2
    for row in 1:list_h
        print(io, "\n")
        k = f.offset + row
        k <= length(f.matches) && render_row(io, f, k, cols)
        n_printed += 1
    end

    # Divider
    print(io, "\n")
    printstyled(io, repeat('─', w); color = :light_black)
    n_printed += 1

    idx = current(f)
    badge = ""
    if idx === nothing
        print(io, "\n")
        printstyled(io, "(no matching target)"; color = :light_black)
        n_printed += 1
        for _ in 1:preview_body_h
            print(io, "\n")
            n_printed += 1
        end
    else
        entry = v.entries[idx]
        lines = build_detail_lines(entry, w)
        v.scroll = clamp(v.scroll, 0, max(length(lines) - preview_body_h, 0))
        badge = scroll_badge(v.scroll, preview_body_h, length(lines))
        head = "✖ $(entry.key)"
        gap = w - textwidth(head) - textwidth(badge)
        print(io, "\n")
        if gap >= 2 && !isempty(badge)
            printstyled(io, head; color = :red, bold = true)
            print(io, repeat(' ', gap))
            printstyled(io, badge; color = :light_black)
        else
            printstyled(io, String(clip(collect(head), w)); color = :red, bold = true)
        end
        n_printed += 1

        for row in 1:preview_body_h
            print(io, "\n")
            i = v.scroll + row
            i <= length(lines) && print_viewer_line(io, lines[i], w)
            n_printed += 1
        end
    end
    print(io, "\n")
    status_left = isempty(v.last_key) ?
        " $count failed targets (horizontal split)" :
        " $count failed targets (horizontal split) │ $(v.last_key)"
    print_status_bar(io, status_left, "$(badge) ", w)
    return n_printed + 1
end

function render_row_clipped(io::IO, f::Finder, k::Int, width::Int)
    i, positions = f.matches[k]
    here = k == f.cursor
    printstyled(io, here ? "> " : "  "; color = :magenta, bold = true)
    room = max(width - 2, 0)
    shown_chars = clip(collect(f.items[i]), room)
    used = 2
    for (j, c) in enumerate(shown_chars)
        matched = j in positions
        printstyled(io, c; bold = here || matched, color = matched ? :yellow : :normal)
        used += textwidth(c)
    end
    used < width && print(io, repeat(' ', width - used))
    return nothing
end

function render_split_vertical(
    io::IO,
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    w = max(cols - 1, 10)
    avail = avail_rows(rows, full_screen)
    left_w = clamp(round(Int, (w - 3) * v.split), 14, max(14, w - 16))
    right_w = max(w - left_w - 3, 10)
    body_h = max(avail - 3, 1)

    f = v.finder
    idx = current(f)
    detail_lines = idx === nothing ? ViewerLine[] : build_detail_lines(v.entries[idx], right_w)
    v.scroll = clamp(v.scroll, 0, max(length(detail_lines) - body_h, 0))
    badge = idx === nothing ? "" : scroll_badge(v.scroll, body_h, length(detail_lines))

    # Row 1: prompt on left | target header on right
    prompt = "Errors> "
    q_clip = String(clip(collect(f.query), max(left_w - textwidth(prompt), 0)))
    printstyled(io, prompt; bold = true)
    print(io, q_clip)
    lpad1 = left_w - textwidth(prompt) - textwidth(q_clip)
    lpad1 > 0 && print(io, repeat(' ', lpad1))
    printstyled(io, " │ "; color = :light_black)
    if idx === nothing
        printstyled(io, "(no matching target)"; color = :light_black)
    else
        entry = v.entries[idx]
        head = "✖ $(entry.key)"
        gap = right_w - textwidth(head) - textwidth(badge)
        if gap >= 2 && !isempty(badge)
            printstyled(io, head; color = :red, bold = true)
            print(io, repeat(' ', gap))
            printstyled(io, badge; color = :light_black)
        else
            printstyled(io, String(clip(collect(head), right_w)); color = :red, bold = true)
        end
    end

    # Row 2: counts on left | key hint on right
    print(io, "\n")
    count = "$(length(f.matches))/$(length(f.items))"
    left_hint = pad_to_width("  $count  enter: zoom · esc: exit", left_w)
    printstyled(io, left_hint; color = :light_black)
    printstyled(io, " │ "; color = :light_black)
    right_hint = String(clip(collect("ctrl-u/d: page · ctrl-e/y: scroll"), right_w))
    printstyled(io, right_hint; color = :light_black)

    # Body rows
    for row in 1:body_h
        print(io, "\n")
        k = f.offset + row
        if k <= length(f.matches)
            render_row_clipped(io, f, k, left_w)
        else
            print(io, repeat(' ', left_w))
        end
        printstyled(io, " │ "; color = :light_black)
        di = v.scroll + row
        di <= length(detail_lines) && print_viewer_line(io, detail_lines[di], right_w)
    end
    print(io, "\n")
    status_left = isempty(v.last_key) ?
        " $count failed targets (vertical split)" :
        " $count failed targets (vertical split) │ $(v.last_key)"
    print_status_bar(io, status_left, "$(badge) ", w)
    return 3 + body_h
end

function with_alt_screen(f, io::IO)
    is_terminal(io) || return f()
    print(io, "\e[?1049h\e[H")
    flush(io)
    try
        return f()
    finally
        print(io, "\e[?25h\e[?1049l")
        flush(io)
    end
end

function draw_viewer(
    io::IO,
    v::ErrorViewer,
    rows::Int,
    cols::Int;
    full_screen::Bool = false,
)
    buffer = IOBuffer()
    out = IOContext(buffer, io)
    print(out, full_screen ? "\e[H\e[J" : "\r\e[J")
    lines = if v.mode === :detail
        render_detail_fullscreen(out, v, rows, cols; full_screen)
    elseif v.layout === :horizontal
        render_split_horizontal(out, v, rows, cols; full_screen)
    elseif v.layout === :vertical
        render_split_vertical(out, v, rows, cols; full_screen)
    else
        render_list_fullscreen(out, v, rows, cols; full_screen)
    end
    if full_screen
        if v.mode === :list
            prompt = "Errors> "
            max_col = v.layout === :vertical ?
                clamp(round(Int, (max(cols - 1, 10) - 3) * v.split), 14, max(14, cols - 17)) :
                max(cols - 1, 10)
            column = min(textwidth(prompt) + textwidth(v.finder.query), max_col)
            print(out, "\e[H")
            column > 0 && print(out, "\e[", column, "C")
            print(out, "\e[?25h")
        else
            print(out, "\e[?25l")
        end
    else
        lines > 1 && print(out, "\e[", lines - 1, "A\r")
        if v.mode === :list
            prompt = "Errors> "
            max_col = v.layout === :vertical ?
                clamp(round(Int, (max(cols - 1, 10) - 3) * v.split), 14, max(14, cols - 17)) :
                max(cols - 1, 10)
            column = min(textwidth(prompt) + textwidth(v.finder.query), max_col)
            column > 0 && print(out, "\e[", column, "C")
        end
    end
    write(io, take!(buffer))
    flush(io)
    return nothing
end

function prompt_error_exit_action(input::IO, io::IO)
    print(io, "\r\e[J")
    printstyled(io, "On exit: "; bold = true)
    printstyled(
        io,
        "[p] print all · [l] log all · [b] both · [q/Enter] done > ";
        color = :light_black,
    )
    flush(io)
    action = :none
    chosen_label = ""
    while true
        key = read_viewer_key(input)
        if key === 'p' || key === 'P'
            action = :print
            chosen_label = "p"
            break
        elseif key === 'l' || key === 'L'
            action = :log
            chosen_label = "l"
            break
        elseif key === 'b' || key === 'B'
            action = :both
            chosen_label = "b"
            break
        elseif key === 'q' || key === 'Q' || key === :enter || key === :escape ||
               key === :cancel || key === :eof
            action = :none
            chosen_label = key === 'q' || key === 'Q' ? "q" : ""
            break
        end
    end
    flash = picker_key_flash_seconds()
    if flash > 0 && !isempty(chosen_label)
        printstyled(io, chosen_label; color = :yellow, bold = true)
        flush(io)
        sleep(flash)
    end
    print(io, "\r\e[J")
    flush(io)
    return action
end

struct PickerTargetContext
    pipeline_obj::Union{Nothing, Pipeline}
    pipeline::Union{Nothing, Symbol}
    script::Union{Nothing, String}
    store::Store
    root::Union{Nothing, String}
end

function run_picker_target_action(
    action::Symbol,
    key::String,
    ctx::PickerTargetContext,
    input::IO,
    io::IO,
)
    try
        if action === :debug || action === :step_debug
            stop_arg = action === :step_debug ? :failing_frame : :error
            if ctx.pipeline_obj !== nothing
                debug_target(
                    ctx.pipeline_obj,
                    key;
                    store = ctx.store,
                    root = ctx.root,
                    stop = stop_arg,
                )
            else
                debug_target(
                    key;
                    pipeline = ctx.pipeline,
                    script = ctx.script,
                    store = ctx.store,
                    root = ctx.root,
                    stop = stop_arg,
                )
            end
        elseif action === :rerun
            println(io, "Rerunning target `$key`...")
            val = if ctx.pipeline_obj !== nothing
                rerun_target(ctx.pipeline_obj, key; store = ctx.store, root = ctx.root)
            else
                rerun_target(
                    key;
                    pipeline = ctx.pipeline,
                    script = ctx.script,
                    store = ctx.store,
                    root = ctx.root,
                )
            end
            println(io, "Target `$key` succeeded: ", repr(val))
        end
    catch e
        e isa InterruptException && rethrow()
        printstyled(io, "\n"; color = :normal)
        showerror(io, e)
        println(io)
    end
    printstyled(io, "\nPress any key to return to error picker... "; color = :light_black)
    flush(io)
    if input isa Base.TTY
        with_raw_mode(input) do
            read_viewer_key(input)
        end
    elseif !eof(input)
        read_viewer_key(input)
    end
    println(io)
    return nothing
end

function run_error_picker(
    entries::Vector{ErrorEntry};
    layout::Symbol,
    split::Float64,
    on_exit::Symbol,
    log_path::AbstractString,
    target_ctx::Union{Nothing, PickerTargetContext} = nothing,
    input::IO,
    io::IO,
)
    input === stdin &&
        !(input isa Base.TTY) &&
        !ERROR_VIEWER_NON_TTY[] &&
        error("picking errors needs an interactive terminal, but stdin is not one")
    full_screen = is_terminal(io)
    flash = picker_key_flash_seconds()
    rows, cols = displaysize(io)
    v = ErrorViewer(entries; layout, split, list_height = max(rows - 3, 1))
    outcome = :cancel
    while true
        outcome = with_alt_screen(io) do
            with_raw_mode(input) do
                try
                    while true
                        rows, cols = displaysize(io)
                        draw_viewer(io, v, rows, cols; full_screen)
                        key = read_viewer_key(input)
                        prev_mode = v.mode
                        res = handle_viewer_key!(v, key, rows, cols; full_screen)
                        badge = viewer_key_badge(key, res, prev_mode)
                        isempty(badge) || (v.last_key = badge)
                        if res !== :continue && res !== :cancel && flash > 0
                            draw_viewer(io, v, rows, cols; full_screen)
                            sleep(flash)
                        end
                        res === :continue && continue
                        return res
                    end
                finally
                    full_screen || (print(io, "\r\e[J"); flush(io))
                end
            end
        end
        if outcome === :debug || outcome === :step_debug || outcome === :rerun
            idx = current(v.finder)
            if idx !== nothing && target_ctx !== nothing
                run_picker_target_action(outcome, v.entries[idx].key, target_ctx, input, io)
            end
            !(input isa Base.TTY) && eof(input) && return :cancel
            continue
        end
        break
    end
    outcome === :cancel && return :cancel
    action = if on_exit === :ask
        with_raw_mode(input) do
            prompt_error_exit_action(input, io)
        end
    else
        on_exit
    end
    return apply_error_exit_action(action, entries; log_path, io)
end

## Public API and build hook

"""
    pick_errors(;
        pipeline = nothing,
        store = nothing,
        root = nothing,
        keys = nothing,
        layout = nothing,
        split = nothing,
        on_exit = nothing,
        log_path = nothing,
        input = stdin,
        io = stdout,
    )

Interactively browse failed targets and inspect their stacktraces one at a time
in the terminal.

In the default `:fullscreen` layout, type to fuzzy-filter the list of errored
targets, use `↑`/`↓` (or `ctrl-p`/`ctrl-n`) to move, and press `Enter` to
refresh the page with that target's full error and stacktrace. Inside the
stacktrace view:

- `Esc` returns to the list of broken targets;
- `d` suspends the picker and launches [`debug_target`](@ref) on the target
  (using `Debugger.jl` if loaded), returning to the picker when you exit the
  debugger;
- `s` suspends the picker and launches `debug_target(...; stop = :failing_frame)`
  so you pause at entry to the failing function *before* it throws and can step
  with `n`/`s`/`c`;
- `r` suspends the picker and calls [`rerun_target`](@ref) in this session
  (useful after editing code with Revise);
- `q` exits the stacktrace viewer;
- `ctrl-u` / `ctrl-d` jump half a page up / down (and `PageUp` / `PageDown` a full page);
- `ctrl-e` / `ctrl-y` (or `j` / `k` / `↓` / `↑`) scroll down / up one line;
- `g` / `G` jump to the top / bottom.

Pass `layout = :horizontal` or `layout = :vertical` (with `split` between `0.1`
and `0.9`, default `0.4`) to show a live split preview alongside the list;
`ctrl-u`/`ctrl-d` and `ctrl-e`/`ctrl-y` scroll the preview directly, and `Enter`
zooms it to full screen.

When exiting the viewer, `on_exit = :ask` (the default) offers to print all
stacktraces to `io` (`p`), write them to `log_path` (`l`, default
`./.targets.log`), do both (`b`), or exit (`q`/`Enter`). Set `on_exit` to
`:none`, `:print`, `:log`, or `:both` to skip the prompt.

Defaults for `layout`, `split`, `on_exit`, and `log_path` can be set in
`LocalPreferences.toml` under `[Archer]`:

```toml
[Archer]
error_viewer = "picker"
error_viewer_layout = "fullscreen"   # or "horizontal", "vertical"
error_viewer_split = 0.4
error_viewer_on_exit = "ask"         # or "none", "print", "log", "both"
error_log = ".targets.log"
```
"""
function pick_errors(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    keys = nothing,
    layout::Union{Nothing, Symbol} = nothing,
    split::Union{Nothing, Real} = nothing,
    on_exit::Union{Nothing, Symbol} = nothing,
    log_path::Union{Nothing, AbstractString} = nothing,
    input::IO = stdin,
    io::IO = stdout,
    pipeline_obj::Union{Nothing, Pipeline} = nothing,
)
    s = as_store(store === nothing ? store_of(pipeline) : store)
    entries = collect_error_entries(s; keys)
    if isempty(entries)
        println(io, "No errored targets.")
        return :none
    end
    chosen_layout = layout === nothing ?
        error_viewer_layout_preference() :
        check_error_viewer_layout(layout)
    chosen_split = split === nothing ?
        error_viewer_split_preference() :
        check_error_viewer_split(split)
    chosen_on_exit = on_exit === nothing ?
        error_viewer_on_exit_preference() :
        check_error_viewer_on_exit(on_exit)
    chosen_log = log_path === nothing ?
        error_log_preference(root) :
        resolve_error_log_path(log_path, root)
    target_ctx = PickerTargetContext(
        pipeline_obj,
        pipeline,
        script === nothing ? nothing : String(script),
        s,
        root === nothing ? nothing : String(root),
    )
    return run_error_picker(
        entries;
        layout = chosen_layout,
        split = chosen_split,
        on_exit = chosen_on_exit,
        log_path = chosen_log,
        target_ctx,
        input,
        io,
    )
end

"Handle failed targets at the end of a `make_targets` run according to `error_viewer`."
function handle_build_errors(
    ctx::BuildContext,
    sm::BuildSummary;
    error_viewer::Symbol,
    error_log::Union{Nothing, AbstractString},
    input::IO = stdin,
    io::IO = stdout,
)
    error_viewer === :none && return nothing
    isempty(sm.errors) && return nothing
    position = Dict(name => i for (i, name) in enumerate(ctx.pipeline.order))
    keys_in_order = sort!(collect(keys(sm.errors)); by = k -> (position[target_of(k)], k))
    entries = collect_error_entries(ctx.store; keys = keys_in_order)
    isempty(entries) && return nothing
    log_dest = error_log === nothing ?
        error_log_preference(ctx.root) :
        resolve_error_log_path(error_log, ctx.root)
    if error_viewer in (:print, :log, :both)
        apply_error_exit_action(error_viewer, entries; log_path = log_dest, io)
        return nothing
    end
    # error_viewer === :picker
    interactive = (is_terminal(io) && input isa Base.TTY) ||
        (ERROR_VIEWER_NON_TTY[] && io !== devnull)
    if interactive
        target_ctx = PickerTargetContext(ctx.pipeline, nothing, nothing, ctx.store, ctx.root)
        run_error_picker(
            entries;
            layout = error_viewer_layout_preference(),
            split = error_viewer_split_preference(),
            on_exit = error_viewer_on_exit_preference(),
            log_path = log_dest,
            target_ctx,
            input,
            io,
        )
    else
        fallback = error_viewer_on_exit_preference()
        fallback in (:print, :log, :both) &&
            apply_error_exit_action(fallback, entries; log_path = log_dest, io)
    end
    return nothing
end

@testitem "error viewer preferences load from LocalPreferences.toml and validate inputs" setup = [
    JETChecks,
] begin
    using Archer:
        error_viewer_preference,
        error_viewer_layout_preference,
        error_viewer_split_preference,
        error_viewer_on_exit_preference,
        error_log_preference,
        check_error_viewer,
        check_error_viewer_layout,
        check_error_viewer_split,
        check_error_viewer_on_exit

    @test error_viewer_preference() === :none
    @test error_viewer_layout_preference() === :fullscreen
    @test error_viewer_split_preference() == 0.4
    @test error_viewer_on_exit_preference() === :ask
    @test endswith(error_log_preference("/tmp/myproj"), joinpath("myproj", ".targets.log"))

    @test_throws ArgumentError check_error_viewer(:bogus)
    @test_throws ArgumentError check_error_viewer_layout(:sideways)
    @test_throws ArgumentError check_error_viewer_split(0.05)
    @test_throws ArgumentError check_error_viewer_split(0.95)
    @test_throws ArgumentError check_error_viewer_split(true)
    @test_throws ArgumentError check_error_viewer_on_exit(:nope)

    @test_call error_viewer_preference()
    @test_call error_viewer_layout_preference()
    @test_call error_viewer_split_preference()
    @test_call error_viewer_on_exit_preference()
    @test_call error_log_preference("/tmp/myproj")

    mktempdir() do dir
        function with_prefs(f, body)
            mktempdir(dir) do pref_dir
                write(
                    joinpath(pref_dir, "Project.toml"),
                    "name = \"P\"\n[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
                )
                write(joinpath(pref_dir, "LocalPreferences.toml"), "[Archer]\n" * body)
                saved = Base.active_project()
                Base.set_active_project(joinpath(pref_dir, "Project.toml"))
                try
                    return f(pref_dir)
                finally
                    Base.set_active_project(saved)
                end
            end
        end

        with_prefs(
            """
            error_viewer = "picker"
            error_viewer_layout = "vertical"
            error_viewer_split = 0.35
            error_viewer_on_exit = "log"
            error_log = "logs/errors.log"
            """,
        ) do pref_dir
            @test error_viewer_preference() === :picker
            @test error_viewer_layout_preference() === :vertical
            @test error_viewer_split_preference() ≈ 0.35
            @test error_viewer_on_exit_preference() === :log
            @test error_log_preference(pref_dir) == normpath(joinpath(pref_dir, "logs", "errors.log"))
        end

        with_prefs("error_viewer = \"invalid\"\n") do _
            @test_throws ArgumentError error_viewer_preference()
        end
        with_prefs("error_viewer_layout = \"grid\"\n") do _
            @test_throws ArgumentError error_viewer_layout_preference()
        end
        with_prefs("error_viewer_split = 1.5\n") do _
            @test_throws ArgumentError error_viewer_split_preference()
        end
        with_prefs("error_viewer_on_exit = \"crash\"\n") do _
            @test_throws ArgumentError error_viewer_on_exit_preference()
        end
        with_prefs("error_log = \"\"\n") do _
            @test_throws ArgumentError error_log_preference()
        end
    end
end

@testitem "pick_errors browses targets fullscreen, scrolls with vim keys, and handles p/l/b on exit" setup = [
    JETChecks,
] begin
    deep_a(n) = n <= 0 ? error("alpha failed\nsecond detail line") : deep_a(n - 1)
    deep_b() = throw(DomainError(-4.0, "beta domain error"))

    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(
            target(:alpha, () -> deep_a(12); error = :continue),
            target(:beta, () -> deep_b(); error = :continue),
            target(:good, () -> 42),
        )
        sm = make_targets(p; store, root = dir, io = devnull)
        @test Set(sm.errored) == Set([:alpha, :beta])

        function run_picker(keys_str; kwargs...)
            buf = IOBuffer()
            ctx_io = IOContext(buf, :displaysize => (12, 80))
            res = pick_errors(;
                store,
                root = dir,
                input = IOBuffer(keys_str),
                io = ctx_io,
                kwargs...,
            )
            return res, String(take!(buf))
        end

        # Fullscreen: filter to alpha, enter -> stacktrace, ctrl-d/ctrl-u/ctrl-e/ctrl-y,
        # Esc -> back to list, clear query (ctrl-w), filter to beta, enter, q -> exit, p -> print all
        res, out = run_picker("alp\r\x04\x05\x19\x15\e\x17bet\rqp")
        @test res === :print
        @test occursin("deep_a", out)
        @test occursin("deep_b", out)
        @test occursin("↓", out) && occursin("↑", out)
        @test occursin("failed targets", out)
        @test occursin("ERROR target=alpha", out)
        @test occursin("ERROR target=beta", out)
        @test occursin("\n\n\n", out) # generous line breaks between targets

        # Exit with 'l' writes plain log to default ./.targets.log (no ANSI escapes)
        res, out = run_picker("\rq" * "l")
        @test res === :log
        default_log = joinpath(dir, ".targets.log")
        @test isfile(default_log)
        @test occursin("Logged 2 errors", out)
        log_text = read(default_log, String)
        @test occursin("ERROR target=alpha", log_text)
        @test occursin("ERROR target=beta", log_text)
        @test occursin("Stacktrace:", log_text)
        @test occursin("deep_a", log_text)
        @test occursin("deep_b", log_text)
        @test !occursin("\e[", log_text) # plain text for treesitter log editors

        # Exit with 'b' prints AND logs to custom path
        custom_log = joinpath(dir, "custom", "my.log")
        res, out = run_picker("\eb"; log_path = custom_log)
        @test res === :both
        @test isfile(custom_log)
        @test occursin("ERROR target=alpha", out)
        @test occursin("Logged 2 errors to $custom_log", out)

        # Exit with 'q' at prompt does nothing
        rm(default_log; force = true)
        res, out = run_picker("\rq" * "q")
        @test res === :none
        @test !isfile(default_log)
        @test !occursin("ERROR target=", out)

        # Ctrl-C cancels immediately without exit prompt
        res, out = run_picker("\r\x03")
        @test res === :cancel
        @test !occursin("On exit:", out)

        # on_exit = :log skips the prompt
        res, out = run_picker("\rq"; on_exit = :log)
        @test res === :log
        @test isfile(default_log)
        @test !occursin("On exit:", out)

        # Horizontal and vertical splits with custom proportions
        res_h, out_h = run_picker("\x04\x05\x19\x15\rq" * "q"; layout = :horizontal, split = 0.35)
        @test res_h === :none
        @test occursin("─", out_h)
        @test occursin("Stacktrace:", out_h)

        res_v, out_v = run_picker("\e[B\x04\x05\r\e\eq"; layout = :vertical, split = 0.45)
        @test res_v === :none
        @test occursin("│", out_v)
        @test occursin("Stacktrace:", out_v)

        # Direct state-machine verification of Enter / Esc / q and vim scrolling
        entries = Archer.collect_error_entries(Archer.open_store(store))
        v = Archer.ErrorViewer(entries; layout = :fullscreen, split = 0.4, list_height = 6)
        rows, cols = 10, 80 # detail body_h = 7, half = 3
        @test v.mode === :list
        @test Archer.handle_viewer_key!(v, :enter, rows, cols) === :continue
        @test v.mode === :detail && v.scroll == 0
        @test Archer.handle_viewer_key!(v, :half_page_down, rows, cols) === :continue
        @test v.scroll == 3
        @test Archer.handle_viewer_key!(v, :scroll_down, rows, cols) === :continue
        @test v.scroll == 4
        @test Archer.handle_viewer_key!(v, :scroll_up, rows, cols) === :continue
        @test v.scroll == 3
        @test Archer.handle_viewer_key!(v, :half_page_up, rows, cols) === :continue
        @test v.scroll == 0
        @test Archer.handle_viewer_key!(v, :escape, rows, cols) === :continue
        @test v.mode === :list
        @test Archer.handle_viewer_key!(v, :enter, rows, cols) === :continue
        @test Archer.handle_viewer_key!(v, 'd', rows, cols) === :debug
        @test Archer.handle_viewer_key!(v, 's', rows, cols) === :step_debug
        @test Archer.handle_viewer_key!(v, 'r', rows, cols) === :rerun
        @test Archer.handle_viewer_key!(v, 'q', rows, cols) === :exit

        # Colored frame output emits ANSI escapes when :color => true and stays plain otherwise
        sample_frame = "  [2] scale_element(idx::Int64, val::Vector{Float64}) at errors.jl:51 [inlined]"
        plain_frame = sprint(Archer.print_colored_frame, sample_frame)
        @test plain_frame == sample_frame
        colored_frame = sprint(Archer.print_colored_frame, sample_frame; context = :color => true)
        @test occursin("\e[", colored_frame)
        @test occursin("scale_element", colored_frame)
        @test occursin("errors.jl", colored_frame)
        @test occursin(":51", colored_frame)
        @test occursin("[inlined]", colored_frame)

        # Pressing 'r' reruns the target and returns to the picker; 'd' shows the hint when unloaded
        res_r, out_r = run_picker("bet\rr q" * "q"; pipeline_obj = p)
        @test res_r === :none
        @test occursin("Rerunning target `beta`", out_r)
        @test occursin("beta domain error", out_r)

        res_d, out_d = run_picker("bet\rd q" * "q"; pipeline_obj = p)
        @test res_d === :none
        @test occursin("Debugger.jl is not loaded", out_d)

        @test_call pick_errors(;
            store,
            root = dir,
            input = IOBuffer("\eq"),
            io = IOBuffer(),
        )
    end
end

@testitem "make_targets integrates error_viewer modes and error_log path" begin
    boom1() = error("first boom")
    boom2() = error("second boom")
    mktempdir() do dir
        p = assemble_pipeline(
            target(:t1, () -> boom1()),
            target(:t2, () -> boom2()),
            target(:ok, () -> 1),
        )

        # :print mode writes full stacktraces to io
        store1 = joinpath(dir, "_s1")
        buf = IOBuffer()
        sm = make_targets(
            p;
            store = store1,
            root = dir,
            io = buf,
            keep_going = true,
            error_viewer = :print,
        )
        @test Set(sm.errored) == Set([:t1, :t2])
        out = String(take!(buf))
        @test occursin("ERROR target=t1", out)
        @test occursin("ERROR target=t2", out)
        @test occursin("boom1", out)
        @test occursin("boom2", out)

        # :log mode writes to ./.targets.log by default, or custom error_log
        store2 = joinpath(dir, "_s2")
        custom = joinpath(dir, "out", "build_errors.log")
        buf = IOBuffer()
        make_targets(
            p;
            store = store2,
            root = dir,
            io = buf,
            keep_going = true,
            error_viewer = :log,
            error_log = custom,
        )
        @test isfile(custom)
        log_text = read(custom, String)
        @test occursin("ERROR target=t1", log_text)
        @test occursin("ERROR target=t2", log_text)
        @test occursin("boom1", log_text)
        @test occursin("Logged 2 errors to $custom", String(take!(buf)))

        # :picker mode skips gracefully on non-TTY io without blocking
        store3 = joinpath(dir, "_s3")
        sm3 = make_targets(
            p;
            store = store3,
            root = dir,
            io = IOBuffer(),
            keep_going = true,
            error_viewer = :picker,
        )
        @test Set(sm3.errored) == Set([:t1, :t2])

        # :picker mode when interactive runs the viewer on the run's errors
        store4 = joinpath(dir, "_s4")
        buf = IOBuffer()
        Archer.with(Archer.ERROR_VIEWER_NON_TTY => true) do
            make_targets(
                p;
                store = store4,
                root = dir,
                io = IOContext(buf, :displaysize => (14, 80)),
                keep_going = true,
                error_viewer = :picker,
                error_log = joinpath(dir, "picked.log"),
                input = IOBuffer("\rql"),
            )
        end
        @test isfile(joinpath(dir, "picked.log"))
        @test occursin("boom1", read(joinpath(dir, "picked.log"), String))
    end
end
