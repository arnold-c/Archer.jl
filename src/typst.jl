## Typst documents
##
## Static dependency discovery for `.typ` files without invoking the `typst` CLI
## (`#include`, `#import`, and `@preview/archer` `read-target` / `target-path`
## calls), combined with compile-time `--deps` asset tracking and
## `DocumentFormat` output/input separation.

## Lexing: stripping comments and raw blocks

"""
    strip_typst_noncode(text)

Return a copy of Typst source `text` with line comments (`// ...`), nested block
comments (`/* ... /* ... */ ... */`), and raw code spans/blocks (`` `...` ``,
```` ```...``` ````) replaced by spaces (preserving newlines and string
literals). This prevents false matches in comments and code examples when
scanning for includes, imports, and `read-target` calls.
"""
function strip_typst_noncode(text::AbstractString)::String
    s = String(text)
    buf = IOBuffer()
    i = firstindex(s)
    n = lastindex(s)
    while i <= n
        c = s[i]
        # String literal: copy verbatim, respecting escapes
        if c == '"'
            write(buf, c)
            i = nextind(s, i)
            while i <= n
                ch = s[i]
                write(buf, ch)
                i = nextind(s, i)
                if ch == '\\' && i <= n
                    write(buf, s[i])
                    i = nextind(s, i)
                elseif ch == '"'
                    break
                end
            end
        # Line comment: // ...
        elseif c == '/' && nextind(s, i) <= n && s[nextind(s, i)] == '/'
            write(buf, "  ")
            i = nextind(s, nextind(s, i))
            while i <= n && s[i] != '\n'
                write(buf, ' ')
                i = nextind(s, i)
            end
        # Nested block comment: /* ... */
        elseif c == '/' && nextind(s, i) <= n && s[nextind(s, i)] == '*'
            write(buf, "  ")
            i = nextind(s, nextind(s, i))
            depth = 1
            while i <= n && depth > 0
                ch = s[i]
                ni = nextind(s, i)
                if ch == '/' && ni <= n && s[ni] == '*'
                    depth += 1
                    write(buf, "  ")
                    i = nextind(s, ni)
                elseif ch == '*' && ni <= n && s[ni] == '/'
                    depth -= 1
                    write(buf, "  ")
                    i = nextind(s, ni)
                elseif ch == '\n'
                    write(buf, '\n')
                    i = ni
                else
                    write(buf, ' ')
                    i = ni
                end
            end
        # Raw span or raw block: `...` or ```...```
        elseif c == '`'
            ticks = 0
            while i <= n && s[i] == '`'
                ticks += 1
                write(buf, ' ')
                i = nextind(s, i)
            end
            # `` is an empty raw span in Typst
            ticks == 2 && continue
            while i <= n
                if s[i] == '`'
                    run_ticks = 0
                    while i <= n && s[i] == '`'
                        run_ticks += 1
                        write(buf, ' ')
                        i = nextind(s, i)
                    end
                    run_ticks >= ticks && break
                elseif s[i] == '\n'
                    write(buf, '\n')
                    i = nextind(s, i)
                else
                    write(buf, ' ')
                    i = nextind(s, i)
                end
            end
        else
            write(buf, c)
            i = nextind(s, i)
        end
    end
    return String(take!(buf))
end

## Parsing helpers for Typst string literals, calls, and arguments

is_typst_ident_char(c::Char) = isletter(c) || isdigit(c) || c == '_' || c == '-'

"Skip ASCII/Unicode whitespace in `s` starting at `i`."
function skip_ws(s::String, i::Int)::Int
    n = lastindex(s)
    while i <= n && isspace(s[i])
        i = nextind(s, i)
    end
    return i
end

"Parse a Typst double-quoted string literal starting at `i` (`s[i] == '\"'`). Returns `(value, next_index)` or `nothing`."
function parse_typst_string(s::String, i::Int)
    n = lastindex(s)
    (i <= n && s[i] == '"') || return nothing
    i = nextind(s, i)
    buf = IOBuffer()
    while i <= n
        c = s[i]
        if c == '\\'
            ni = nextind(s, i)
            ni > n && return nothing
            esc = s[ni]
            if esc == 'n'
                write(buf, '\n')
            elseif esc == 'r'
                write(buf, '\r')
            elseif esc == 't'
                write(buf, '\t')
            elseif esc == '"' || esc == '\\'
                write(buf, esc)
            else
                write(buf, esc)
            end
            i = nextind(s, ni)
        elseif c == '"'
            return String(take!(buf)), nextind(s, i)
        else
            write(buf, c)
            i = nextind(s, i)
        end
    end
    return nothing
end

"Parse a balanced parenthesized call argument list starting at `s[i] == '('`. Returns `(inner_text, next_index)` or `nothing`."
function parse_paren_group(s::String, i::Int)
    n = lastindex(s)
    (i <= n && s[i] == '(') || return nothing
    start = nextind(s, i)
    i = start
    depth = 1
    while i <= n && depth > 0
        c = s[i]
        if c == '"'
            parsed = parse_typst_string(s, i)
            parsed === nothing && return nothing
            i = parsed[2]
        elseif c == '('
            depth += 1
            i = nextind(s, i)
        elseif c == ')'
            depth -= 1
            if depth == 0
                inner = start <= prevind(s, i) ? s[start:prevind(s, i)] : ""
                return inner, nextind(s, i)
            end
            i = nextind(s, i)
        else
            i = nextind(s, i)
        end
    end
    return nothing
end

"Split top-level comma-separated arguments inside `inner` (respecting strings and `()`, `[]`, `{}`)."
function split_typst_args(inner::AbstractString)::Vector{String}
    s = String(inner)
    args = String[]
    isempty(strip(s)) && return args
    i = firstindex(s)
    n = lastindex(s)
    seg_start = i
    pdepth = 0
    bdepth = 0
    cdepth = 0
    while i <= n
        c = s[i]
        if c == '"'
            parsed = parse_typst_string(s, i)
            if parsed === nothing
                i = nextind(s, i)
            else
                i = parsed[2]
            end
            continue
        elseif c == '('
            pdepth += 1
        elseif c == ')'
            pdepth = max(0, pdepth - 1)
        elseif c == '['
            bdepth += 1
        elseif c == ']'
            bdepth = max(0, bdepth - 1)
        elseif c == '{'
            cdepth += 1
        elseif c == '}'
            cdepth = max(0, cdepth - 1)
        elseif c == ',' && pdepth == 0 && bdepth == 0 && cdepth == 0
            seg = seg_start <= prevind(s, i) ? strip(s[seg_start:prevind(s, i)]) : ""
            isempty(seg) || push!(args, String(seg))
            seg_start = nextind(s, i)
        end
        i = nextind(s, i)
    end
    if seg_start <= n
        seg = strip(s[seg_start:n])
        isempty(seg) || push!(args, String(seg))
    end
    return args
end

"If `arg` is a Typst literal string (`\"...\"`), return its unescaped text, else `nothing`."
function literal_typst_string(arg::AbstractString)::Union{Nothing, String}
    s = String(strip(arg))
    parsed = parse_typst_string(s, firstindex(s))
    parsed === nothing && return nothing
    val, next_i = parsed
    return next_i > lastindex(s) ? val : nothing
end

"Split a Typst argument into `(key, value)` if it is a named arg `key: value`, else `(nothing, arg)`."
function split_named_arg(arg::AbstractString)
    m = match(r"^([A-Za-z_][A-Za-z0-9_\-]*)\s*:\s*(.*)$"s, strip(arg))
    m === nothing && return nothing, String(strip(arg))
    return String(capture(m, 1)), String(strip(capture(m, 2)))
end

## Static include/import and `read-target` discovery

const TYPST_INCLUDE_RE = r"(?<![A-Za-z0-9_\-.])(#)?(include|import)(?![A-Za-z0-9_\-])"

"""
    typst_includes(code) -> (paths, dynamic)

Extract local file paths from Typst `#include` / `#import` (and code-mode
`include "..."` / `import "..."`) statements in already-stripped `code`.
Package imports (`@preview/...`, `@local/...`) are skipped. Non-literal `#include`
/ `#import` expressions are returned in `dynamic`.
"""
function typst_includes(stripped::AbstractString)
    s = String(stripped)
    paths = String[]
    dynamic = String[]
    n = lastindex(s)
    for m in eachmatch(TYPST_INCLUDE_RE, s)
        has_hash = m.captures[1] !== nothing
        kw = String(capture(m, 2))
        after = skip_ws(s, nextind(s, m.offset + ncodeunits(m.match) - 1))
        after > n && continue
        # Optional parentheses: `#include("a.typ")` or `import("a.typ")`
        paren = s[after] == '('
        pos = paren ? skip_ws(s, nextind(s, after)) : after
        pos > n && continue
        parsed = parse_typst_string(s, pos)
        if parsed !== nothing
            val, end_pos = parsed
            if paren
                close_pos = skip_ws(s, end_pos)
                (close_pos <= n && s[close_pos] == ')') || continue
            end
            # Skip Typst package imports like `@preview/archer:0.1.0`
            startswith(val, "@") && continue
            push!(paths, val)
        elseif has_hash
            # `#include expr` / `#import expr` with a non-literal target.
            # Stop at line end or `:` for a readable warning snippet.
            eol = findnext(c -> c in ('\n', ':', ';'), s, after)
            snippet = eol === nothing ? s[after:n] : s[after:prevind(s, eol)]
            # Skip `#import mod: ...` when importing from an already-bound module variable
            if kw == "import" && eol !== nothing && s[eol] == ':' && occursin(r"^[A-Za-z_][A-Za-z0-9_\-]*$", strip(snippet))
                continue
            end
            push!(dynamic, "#$kw " * String(strip(snippet)))
        end
    end
    return unique!(paths), unique!(dynamic)
end

"Resolve a Typst path `inc` from `file` under `root` (`/` is relative to `root`, else `dirname(file)`)."
function resolve_typst_path(inc::AbstractString, file::AbstractString, root::AbstractString)::String
    if startswith(inc, "/")
        return normpath(joinpath(root, lstrip(inc, '/')))
    end
    return normpath(joinpath(dirname(file), inc))
end

"""
    typst_sources(path; root, dynamic = String[], stripped_cache = nothing)

Absolute paths of Typst document `path` and every local `.typ` file it
recursively `#include`s or `#import`s (skipping `@preview`/`@local` packages).
Paths starting with `/` resolve from `root`; relative paths resolve from the
including file's directory, matching Typst's own resolution rules.
"""
function typst_sources(
    path::AbstractString,
    found::Vector{String} = String[];
    root::AbstractString = dirname(normpath(abspath(path))),
    dynamic::Vector{String} = String[],
    stripped_cache::Union{Nothing, Dict{String, String}} = nothing,
)
    file = normpath(abspath(path))
    file in found && return found
    isfile(file) || error("Typst document `$file` does not exist")
    push!(found, file)
    stripped = strip_typst_noncode(read(file, String))
    stripped_cache === nothing || (stripped_cache[file] = stripped)
    linked, dyn = typst_includes(stripped)
    append!(dynamic, dyn)
    for inc in linked
        target = resolve_typst_path(inc, file, root)
        isfile(target) || error("`$file` includes `$inc`, which does not exist")
        typst_sources(target, found; root, dynamic, stripped_cache)
    end
    return found
end

# Detect bindings to `archer.connect` / `archer.connect-path` and `.with(pipeline: ...)`
const ARCHER_IMPORT_RE = r"#?import\s+\"@(?:preview|local)/archer:[^\"]+\"(?:\s+as\s+([A-Za-z_][A-Za-z0-9_\-]*))?(?:\s*:\s*([^\n;]+))?"
const LET_CONNECT_RE = r"#?let\s+([A-Za-z_][A-Za-z0-9_\-]*)\s*=\s*(?:([A-Za-z_][A-Za-z0-9_\-]*)\.)?([A-Za-z_][A-Za-z0-9_\-]*)\s*\("
const LET_WITH_RE = r"#?let\s+([A-Za-z_][A-Za-z0-9_\-]*)\s*=\s*([A-Za-z_][A-Za-z0-9_\-]*)\.with\s*\("

"Extract literal `pipeline: \"...\"` from Typst call arguments, or `(:dynamic, raw)` if non-literal, or `nothing`."
function extract_pipeline_arg(args::Vector{String})
    for a in args
        k, v = split_named_arg(a)
        k == "pipeline" || continue
        v == "none" && return nothing
        lit = literal_typst_string(v)
        return lit === nothing ? (:dynamic, v) : Symbol(lit)
    end
    return nothing
end

"Collect archer reader function names and their default pipelines from stripped Typst code."
function collect_archer_bindings!(
    readers::Dict{String, Union{Nothing, Symbol}},
    stripped::String,
    dynamic::Vector{String},
)
    mod_names = Set{String}(["archer"])
    connect_fns = Set{String}(["connect", "connect-path"])
    for m in eachmatch(ARCHER_IMPORT_RE, stripped)
        c1 = capture(m, 1)
        isempty(c1) || push!(mod_names, String(c1))
        c2 = capture(m, 2)
        if !isempty(c2)
            for part in split(c2, ',')
                p = strip(part)
                am = match(r"^([A-Za-z_][A-Za-z0-9_\-]*)\s+as\s+([A-Za-z_][A-Za-z0-9_\-]*)$", p)
                if am !== nothing && String(capture(am, 1)) in ("connect", "connect-path")
                    push!(connect_fns, String(capture(am, 2)))
                end
            end
        end
    end

    for m in eachmatch(LET_CONNECT_RE, stripped)
        bound = String(capture(m, 1))
        c2 = capture(m, 2)
        mod = isempty(c2) ? nothing : String(c2)
        fn = String(capture(m, 3))
        is_archer_connect = (mod === nothing && fn in connect_fns) ||
            (mod !== nothing && mod in mod_names && fn in ("connect", "connect-path"))
        is_archer_connect || continue
        lparen = m.offset + ncodeunits(m.match) - 1
        parsed = parse_paren_group(stripped, lparen)
        parsed === nothing && continue
        parg = extract_pipeline_arg(split_typst_args(parsed[1]))
        if parg isa Tuple
            push!(dynamic, "let $bound = $fn(... pipeline: $(parg[2]))")
            readers[bound] = nothing
        else
            readers[bound] = parg
        end
    end

    for m in eachmatch(LET_WITH_RE, stripped)
        bound = String(capture(m, 1))
        base_fn = String(capture(m, 2))
        haskey(readers, base_fn) || continue
        lparen = m.offset + ncodeunits(m.match) - 1
        parsed = parse_paren_group(stripped, lparen)
        parsed === nothing && continue
        parg = extract_pipeline_arg(split_typst_args(parsed[1]))
        if parg isa Tuple
            push!(dynamic, "let $bound = $base_fn.with(... pipeline: $(parg[2]))")
            readers[bound] = readers[base_fn]
        else
            readers[bound] = something(parg, readers[base_fn], Some(nothing))
        end
    end
    return readers
end

"Scan stripped Typst code for calls to any reader name in `readers`."
function scan_typst_calls!(
    found::Vector{Symbol},
    dynamic::Vector{String},
    imports::Vector{Tuple{Symbol, Symbol}},
    stripped::String,
    readers::Dict{String, Union{Nothing, Symbol}},
)
    isempty(readers) && return nothing
    escaped = sort!(collect(keys(readers)); by = length, rev = true)
    pattern = "(?<![A-Za-z0-9_\\-.])(" * join(map(s -> replace(s, "-" => "\\-"), escaped), "|") * ")\\s*\\("
    re = Regex(pattern)
    for m in eachmatch(re, stripped)
        fn = String(capture(m, 1))
        # Skip definitions like `#let read-target(name, ...) = ...`
        prefix_end = prevind(stripped, m.offset)
        if prefix_end >= firstindex(stripped)
            before = stripped[max(firstindex(stripped), prevind(stripped, prefix_end, 12)):prefix_end]
            occursin(r"#?let\s+$", before) && continue
        end
        lparen = m.offset + ncodeunits(m.match) - 1
        parsed = parse_paren_group(stripped, lparen)
        parsed === nothing && continue
        inner = parsed[1]
        args = split_typst_args(inner)
        pos_args = [v for (k, v) in map(split_named_arg, args) if k === nothing]
        name_str = isempty(pos_args) ? nothing : literal_typst_string(pos_args[1])
        parg = extract_pipeline_arg(args)
        if name_str === nothing || parg isa Tuple
            push!(dynamic, "$fn($inner)")
            continue
        end
        name_sym = Symbol(name_str)
        effective_pipeline = parg === nothing ? readers[fn] : parg
        if effective_pipeline === nothing
            push!(found, name_sym)
        else
            push!(imports, (effective_pipeline, name_sym))
        end
    end
    return nothing
end

"""
    typst_reads(path; root = ..., imports = []) -> (names, dynamic)

Find target dependencies read via `@preview/archer` (`read-target`,
`target-path`, or bindings created with `archer.connect` / `archer.connect-path`
and `.with(...)`) across Typst document `path` and all local files it
recursively `#include`s or `#import`s. Cross-pipeline reads (`pipeline: "..."`)
are pushed to `imports` as `(pipeline, name)`; dynamic reads or includes are
pushed to `dynamic`.
"""
function typst_reads(
    path::AbstractString;
    root::AbstractString = dirname(normpath(abspath(path))),
    imports::Vector{Tuple{Symbol, Symbol}} = Tuple{Symbol, Symbol}[],
    stripped_cache::Dict{String, String} = Dict{String, String}(),
)
    found = Symbol[]
    dynamic = String[]
    files = typst_sources(path; root, dynamic, stripped_cache)
    readers = Dict{String, Union{Nothing, Symbol}}(
        "read-target" => nothing,
        "target-path" => nothing,
    )
    for f in files
        collect_archer_bindings!(readers, get(stripped_cache, f, ""), dynamic)
    end
    for f in files
        scan_typst_calls!(found, dynamic, imports, get(stripped_cache, f, ""), readers)
    end
    unique!(imports)
    return unique!(found), unique!(dynamic)
end

## Output templates and multi-page handling

const TYPST_PAGE_PLACEHOLDER = r"\{(?:0*p|n|t)\}"

is_typst_page_template(path::AbstractString) = occursin(TYPST_PAGE_PLACEHOLDER, basename(path))

"Regex matching filenames produced by Typst page template `basename_template` (capturing the page number)."
function page_template_regex(basename_template::AbstractString)::Regex
    buf = IOBuffer()
    write(buf, '^')
    pos = firstindex(basename_template)
    n = lastindex(basename_template)
    for m in eachmatch(TYPST_PAGE_PLACEHOLDER, basename_template)
        if m.offset > pos
            write(buf, escape_regex(basename_template[pos:prevind(basename_template, m.offset)]))
        end
        write(buf, "(\\d+)")
        pos = m.offset + ncodeunits(m.match)
    end
    if pos <= n
        write(buf, escape_regex(basename_template[pos:n]))
    end
    write(buf, '$')
    return Regex(String(take!(buf)))
end

function escape_regex(s::AbstractString)::String
    buf = IOBuffer()
    for c in s
        if c in ('.', '+', '*', '?', '^', '$', '(', ')', '[', ']', '{', '}', '|', '\\')
            write(buf, '\\')
        end
        write(buf, c)
    end
    return String(take!(buf))
end

"Existing files matching Typst page template `template_path`, sorted numerically by page number."
function matching_page_files(template_path::AbstractString)::Vector{String}
    dir = dirname(template_path)
    isdir(dir) || return String[]
    re = page_template_regex(basename(template_path))
    matched = Tuple{Vector{Int}, String}[]
    for name in readdir(dir)
        m = match(re, name)
        m === nothing && continue
        full = normpath(joinpath(dir, name))
        isfile(full) || continue
        nums = Int[parse(Int, c) for c in m.captures if c !== nothing]
        push!(matched, (nums, full))
    end
    sort!(matched; by = first)
    return String[p for (_, p) in matched]
end

"Output extension implied by `--format` / `-f` in `typst_args`, defaulting to `\"pdf\"`."
function typst_requested_format(args::Vector{String})::String
    for (i, a) in enumerate(args)
        if startswith(a, "--format=")
            return lowercase(strip(a[10:end]))
        elseif (a == "--format" || a == "-f") && i < length(args)
            return lowercase(strip(args[i + 1]))
        end
    end
    return "pdf"
end

## Depfile parsing (`typst compile --deps <file> --deps-format zero`)

"Read NUL-delimited dependency paths written by `typst compile --deps ... --deps-format zero`."
function parse_typst_deps_zero(depfile::AbstractString, base_dir::AbstractString)::Vector{String}
    isfile(depfile) || return String[]
    raw = read(depfile, String)
    out = String[]
    for entry in split(raw, '\0'; keepempty = false)
        p = strip(entry)
        isempty(p) && continue
        full = isabspath(p) ? normpath(p) : normpath(joinpath(base_dir, p))
        isfile(full) && push!(out, full)
    end
    return unique!(out)
end

"Whether `path` lies inside `dir` (reusing `is_within_dir` from quarto.jl)."
function filter_typst_tracked_inputs(
    dep_paths::Vector{String},
    root_dir::AbstractString,
    stores_root::AbstractString,
    store_dir::AbstractString,
    outputs::Vector{String},
)::Vector{String}
    out_set = Set(normpath(abspath(p)) for p in outputs)
    kept = String[]
    for p in dep_paths
        full = normpath(abspath(p))
        full in out_set && continue
        # Skip store files (target blobs/meta/refs are tracked via dep_hashes / import_hashes)
        is_within_dir(full, store_dir) && continue
        is_within_dir(full, stores_root) && continue
        # Skip files outside project root (e.g. immutable @preview package cache)
        is_within_dir(full, root_dir) || continue
        push!(kept, full)
    end
    return unique!(kept)
end

## TypstReport target function

"""
    TypstReport

The callable of a [`typst_target`](@ref) target. Called during a build, it
compiles its `.typ` document with the `typst` CLI (passing `--root`,
`--input archer-store=...`, and `--deps`) and returns [`DocumentOutputs`](@ref)
separating produced outputs from tracked input files.
"""
struct TypstReport
    path::String
    base::String
    root::Union{Nothing, String}
    extra_files::Vector{String}
    output::String
    inputs::Vector{String}
    typst_args::Vector{String}
    typst::Union{String, Cmd}
    creation_timestamp::Union{Nothing, Int}
    quiet::Bool
    runner::Any
    uses_archer::Bool
    imports::Vector{Tuple{Symbol, Symbol}}
end

passes_values(::TypstReport) = false
report_imports(r::TypstReport) = r.imports
import_fields(r::TypstReport, root::AbstractString) = isempty(r.imports) ?
    (;) :
    (; import_hashes = import_hashes(r.imports, root))

typst_portable(r::TypstReport, path::AbstractString) = replace(
    relpath(path, r.base),
    '\\' => '/',
)

function closure_captures(r::TypstReport)
    captured = (
        path = typst_portable(r, r.path),
        root = r.root === nothing ? nothing : typst_portable(r, r.root),
        extra_files = [typst_portable(r, f) for f in r.extra_files],
        output = typst_portable(r, r.output),
        inputs = r.inputs,
        typst_args = r.typst_args,
        creation_timestamp = r.creation_timestamp,
    )
    isempty(r.imports) && return captured
    return merge(captured, (; imports = sort(r.imports)))
end

function typst_echo(r::TypstReport)
    (r.quiet || BUILD_JOBS[] > 1) && return devnull
    d = LIVE_DISPLAY[]
    d === nothing && return stdout
    return line -> show_line(d, line)
end

"Build the `typst compile` CLI argument vector for `r`."
function typst_cli_args(
    r::TypstReport,
    root_dir::AbstractString,
    depfile::AbstractString;
    archer_store::Union{Nothing, AbstractString} = nothing,
    archer_stores_dir::Union{Nothing, AbstractString} = nothing,
)
    args = String["compile", "--root", String(root_dir), "--deps", String(depfile), "--deps-format", "zero"]
    if archer_store !== nothing
        push!(args, "--input", "archer-store=" * String(archer_store))
    end
    if archer_stores_dir !== nothing
        push!(args, "--input", "archer-stores-dir=" * String(archer_stores_dir))
    end
    if r.creation_timestamp !== nothing
        push!(args, "--creation-timestamp", string(r.creation_timestamp))
    end
    for inp in r.inputs
        push!(args, "--input", inp)
    end
    append!(args, r.typst_args)
    push!(args, r.path, r.output)
    return args
end

"""
    run_typst(typst, args, dir; echo = devnull)

Run the Typst CLI (`typst`, a path/command name string or a `Cmd` such as
`Typst_jll.typst()`) with `args` in `dir`, copying combined stdout/stderr to
`echo` line by line.
"""
function run_typst(
    typst::Union{AbstractString, Cmd},
    args::Vector{String},
    dir::AbstractString;
    echo::Union{IO, Function} = devnull,
)
    cmd = if typst isa Cmd
        Cmd(`$typst $args`; dir)
    else
        exe = Sys.which(typst)
        exe === nothing &&
            error(
                "cannot find the Typst CLI `$typst`; install it from https://typst.app or " *
                    "pass its path or command as `typst = ...` (for example `Typst_jll.typst()`)",
            )
        Cmd(`$exe $args`; dir)
    end
    output = IOBuffer()
    pipe = Pipe()
    process = run(pipeline(cmd; stdout = pipe, stderr = pipe); wait = false)
    close(pipe.in)
    try
        for line in eachline(pipe; keep = true)
            write(output, line)
            if echo isa IO
                write(echo, line)
                flush(echo)
            else
                echo(chomp(line))
            end
        end
        wait(process)
    catch
        kill(process)
        rethrow()
    end
    success(process) || error("typst compile failed:\n" * last(String(take!(output)), 8000))
    return nothing
end

function typst_root_relative(path::AbstractString, root_dir::AbstractString)::Union{Nothing, String}
    is_within_dir(path, root_dir) || return nothing
    rel = replace(relpath(normpath(abspath(path)), normpath(abspath(root_dir))), '\\' => '/')
    return "/" * lstrip(rel, '/')
end

function (r::TypstReport)(_...)
    place = RUNNING_PLACE[]
    store = place === nothing ? abspath(default_store_path()) : abspath(place.store)
    build_root = place === nothing ? project_root() : abspath(place.root)
    root_dir = r.root === nothing ? build_root : r.root
    stores_root = stores_dir(build_root)

    missing_extra = filter(!ispath, r.extra_files)
    isempty(missing_extra) ||
        error("extra files of Typst target do not exist: $(join(missing_extra, ", "))")

    archer_store = typst_root_relative(store, root_dir)
    archer_stores_dir = typst_root_relative(stores_root, root_dir)
    if r.uses_archer && archer_store === nothing
        error(
            "Typst document `$(r.path)` reads Archer targets, but store `$store` is outside " *
                "Typst root `$root_dir`; Typst's sandbox cannot read files outside `--root`",
        )
    end

    static_sources = unique!(vcat(typst_sources(r.path; root = root_dir), r.extra_files))
    before = map(path_hash, static_sources)

    is_multi = is_typst_page_template(r.output)
    mkpath(dirname(r.output))
    if is_multi
        for stale in matching_page_files(r.output)
            rm(stale; force = true)
        end
    end

    dep_paths = mktempdir() do tmpdir
        depfile = joinpath(tmpdir, "deps.zero")
        args = typst_cli_args(
            r,
            root_dir,
            depfile;
            archer_store,
            archer_stores_dir,
        )
        if r.runner === nothing
            run_typst(r.typst, args, root_dir; echo = typst_echo(r))
        else
            r.runner(args, root_dir)
        end
        return parse_typst_deps_zero(depfile, root_dir)
    end

    map(path_hash, static_sources) == before ||
        error("`$(r.path)` or a file it uses changed while it was compiled; build again")

    outputs = if is_multi
        pages = matching_page_files(r.output)
        isempty(pages) &&
            error("Typst did not write any files matching `$(r.output)`")
        pages
    else
        ispath(r.output) ||
            error("Typst did not write `$(r.output)`; check `output` or `typst_args`")
        String[r.output]
    end

    tracked_deps = filter_typst_tracked_inputs(dep_paths, root_dir, stores_root, store, outputs)
    all_inputs = unique!(vcat(static_sources, tracked_deps))
    return DocumentOutputs(outputs, all_inputs; scalar = !is_multi)
end

## Formatting `inputs` (`--input key=value`)

function typst_input_args(name::Symbol, inputs)
    return sort!(
        String[string(k, "=", typst_input_value(name, k, v)) for (k, v) in pairs(inputs)],
    )
end

function typst_input_value(name::Symbol, key, value)
    k = string(key)
    isempty(k) && throw(ArgumentError("typst_target `$name`: input key cannot be empty"))
    occursin('=', k) &&
        throw(ArgumentError("typst_target `$name`: input key `$k` cannot contain `=`"))
    value isa Bool && return string(value)
    (value isa Integer || (value isa AbstractFloat && isfinite(value))) && return string(value)
    value isa Union{AbstractString, Symbol} && return string(value)
    throw(ArgumentError(
        "typst_target `$name`: input `$k` must be a number, boolean, string or symbol, " *
            "got `$(repr(value))`",
    ))
end

"A target name from a Typst document's file name: `reports/flowchart.typ` is `:flowchart`."
function typst_name(path::AbstractString)
    stem = splitext(basename(path))[1]
    Base.isidentifier(stem) ||
        throw(ArgumentError(
            "cannot name a target after `$path`; give a name, e.g. typst_target(:report, \"$path\")",
        ))
    return Symbol(stem)
end

"""
    typst_target([name,] path; deps = [], extra_files = [], output = nothing,
                 inputs = (;), typst_args = [], typst = "typst", root = nothing,
                 creation_timestamp = nothing, quiet = true, kwargs...)

A target that compiles the Typst document `path` (a `.typ` file) with the
`typst` CLI. `name` defaults to the file's stem (`reports/flowchart.typ` is
`:flowchart`). Relative paths are relative to the directory of the pipeline
script (`_targets.jl`).

Its dependencies are the targets read via the `@preview/archer` Typst package
(`read-target("name", reader)` or `target-path("name")`, including bindings
created with `archer.connect` / `archer.connect-path` and `.with(pipeline: ...)`),
found statically across `path` and any local `.typ` files it `#include`s or
`#import`s, plus explicit `deps`. Cross-pipeline reads (`pipeline: "prep"`) are
tracked automatically as report imports. Reads or includes whose names are not
string literals give a warning: list them in `deps` or `extra_files`.

Uses [`DocumentFormat`](@ref) (`format = :document`): `read_target(name)` and
downstream consumers receive only the compiled output path (a `String` for a
single output, or `Vector{String}` for multi-page `{p}`/`{0p}` templates), and
early cutoff triggers when source edits produce identical output bytes (set
`creation_timestamp = 0` for byte-deterministic PDFs). All local `.typ`,
bibliography, image, and data files read during compilation are tracked
automatically via `typst compile --deps` without triggering rebuilds on
immutable `@preview` packages.

`output` defaults to `path` with the format's extension (`pdf`, or from
`--format` / `-f` in `typst_args`). `inputs` (a `NamedTuple` or `Dict` of
numbers, booleans, strings, and symbols) passes `--input key=value` pairs to
Typst (`sys.inputs`). `typst` can be an executable name/path or a `Cmd` such as
`Typst_jll.typst()`. `root` overrides `--root` (default: project root). Other
keyword arguments go to [`target`](@ref) (`cue`, `error`, `retries`, ...).
"""
function typst_target(
    name::Symbol,
    path::AbstractString;
    deps = Symbol[],
    extra_files = String[],
    output::Union{Nothing, AbstractString} = nothing,
    inputs = (;),
    typst_args = String[],
    typst::Union{AbstractString, Cmd} = "typst",
    root::Union{Nothing, AbstractString} = nothing,
    creation_timestamp::Union{Nothing, Integer} = nothing,
    quiet::Bool = true,
    render = nothing,
    seed = nothing,
    kwargs...,
)
    for k in (:format, :pattern, :source)
        haskey(kwargs, k) &&
            throw(ArgumentError("typst_target `$name`: `$k` cannot be set for a Typst document"))
    end
    base = script_dir()
    file = only(as_paths(base, path))
    endswith(lowercase(file), ".typ") ||
        throw(ArgumentError("typst_target `$name`: `$path` is not a `.typ` file"))
    isfile(file) || throw(ArgumentError("typst_target `$name`: `$file` does not exist"))

    cli_args = collect(String, typst_args)
    root_path = root === nothing ? nothing : only(as_paths(base, root))
    scan_root = if root_path !== nothing
        root_path
    else
        proj = Base.active_project() === nothing ? nothing : project_root()
        (proj !== nothing && is_within_dir(file, proj)) ? proj : base
    end

    out_path = if output === nothing
        splitext(file)[1] * "." * typst_requested_format(cli_args)
    else
        only(as_paths(base, output))
    end

    imports = Tuple{Symbol, Symbol}[]
    reads, dynamic = typst_reads(file; root = scan_root, imports)
    isempty(dynamic) ||
        @warn "Typst target `$name` reads targets or includes files whose names are not " *
            "literals, so they are not tracked; list them in `deps` or `extra_files`" calls = dynamic

    report = TypstReport(
        file,
        base,
        root_path,
        as_paths(base, extra_files),
        out_path,
        typst_input_args(name, inputs),
        cli_args,
        typst isa Cmd ? typst : String(typst),
        creation_timestamp === nothing ? nothing : Int(creation_timestamp),
        quiet,
        render,
        !isempty(reads) || !isempty(imports),
        imports,
    )
    return target(
        name,
        report;
        deps = unique!(vcat(reads, collect(Symbol, deps))),
        format = :document,
        source = :(typst_target(1)),
        seed,
        kwargs...,
    )
end
typst_target(path::AbstractString; kwargs...) = typst_target(typst_name(path), path; kwargs...)

## Installing the bundled Typst package (`@local/archer`)

"System data directory where Typst looks for `typst/packages/<namespace>/<name>/<version>`."
function typst_data_dir()::String
    if Sys.isapple()
        return joinpath(homedir(), "Library", "Application Support")
    elseif Sys.iswindows()
        appdata = get(ENV, "APPDATA", "")
        return isempty(appdata) ? joinpath(homedir(), "AppData", "Roaming") : appdata
    else
        xdg = get(ENV, "XDG_DATA_HOME", "")
        return isempty(xdg) ? joinpath(homedir(), ".local", "share") : xdg
    end
end

"Path to Archer.jl's bundled Typst package source directory (`typst/archer/`)."
function typst_package_source_dir()::String
    root = pkgdir(@__MODULE__)
    root === nothing && error("cannot locate Archer package directory")
    src = joinpath(root, "typst", "archer")
    isdir(src) || error("bundled Typst package directory `$src` does not exist")
    return src
end

"Recursively copy files from `src` to `dest`, creating directories as needed."
function copy_package_tree!(src::AbstractString, dest::AbstractString)
    mkpath(dest)
    for (dir, _, files) in walkdir(src)
        rel = relpath(dir, src)
        target_dir = rel == "." ? dest : joinpath(dest, rel)
        mkpath(target_dir)
        for f in files
            src_file = joinpath(dir, f)
            dst_file = joinpath(target_dir, f)
            bytes = read(src_file)
            if !isfile(dst_file) || read(dst_file) != bytes
                write(dst_file, bytes)
            end
        end
    end
    return dest
end

"""
    install_typst_package(; force = true, data_dir = nothing, namespace = "local", quiet = false)

Install Archer's bundled Typst package (`typst/archer/`) into Typst's local
package directory (`<data_dir>/typst/packages/<namespace>/archer/<version>/`) so
documents can import `#import "@local/archer:0.1.0"` without cloning the
repository or passing `--package-path`.

By default `data_dir` uses Typst's standard OS data directory:
- macOS: `~/Library/Application Support`
- Linux: `\${XDG_DATA_HOME:-~/.local/share}`
- Windows: `%APPDATA%`

Useful for testing pre-release builds before `@preview/archer` is published to
Typst Universe, or on offline/airgapped servers that cannot download `@preview`
packages. Returns the installed package directory path. Set `force = false` to
error if that version is already installed.
"""
function install_typst_package(;
    force::Bool = true,
    data_dir::Union{Nothing, AbstractString} = nothing,
    namespace::AbstractString = "local",
    quiet::Bool = false,
)::String
    ns = String(namespace)
    (!isempty(ns) && all(c -> isletter(c) || isdigit(c) || c == '-', ns)) ||
        throw(ArgumentError("invalid Typst package namespace `$ns`"))
    src = typst_package_source_dir()
    manifest = TOML.parsefile(joinpath(src, "typst.toml"))
    pkg = get(manifest, "package", nothing)
    pkg isa AbstractDict || error("invalid `typst.toml`: missing `[package]` table")
    name = String(pkg["name"])
    version = String(pkg["version"])
    base = data_dir === nothing ? typst_data_dir() : normpath(abspath(String(data_dir)))
    dest = joinpath(base, "typst", "packages", ns, name, version)
    if isdir(dest)
        force || error(
            "Typst package `@$ns/$name:$version` is already installed at `$dest`; " *
                "pass `force = true` to overwrite",
        )
        rm(dest; recursive = true, force = true)
    end
    copy_package_tree!(src, dest)
    quiet || @info "Installed Typst package `@$ns/$name:$version` to `$dest`.\n" *
        "Import it in your `.typ` files with:\n" *
        "  #import \"@$ns/$name:$version\"\n" *
        "  #let read-target = archer.connect(p => read(p, encoding: none))"
    return dest
end

## Tests

@testitem "strip_typst_noncode strips line comments, nested block comments, and raw blocks" begin
    using Archer: strip_typst_noncode
    src = """
    // read-target("commented", csv)
    #let a = "keep // and /* inside */ string"
    /* outer /* nested read-target("nested", json) */ still comment */
    ```typst
    #let fake = read-target("in_raw_block", csv)
    ```
    `read-target("in_inline_raw", toml)`
    #let real = read-target("actual", csv)
    """
    stripped = strip_typst_noncode(src)
    @test occursin("\"keep // and /* inside */ string\"", stripped)
    @test occursin("read-target(\"actual\", csv)", stripped)
    @test !occursin("commented", stripped)
    @test !occursin("nested", stripped)
    @test !occursin("in_raw_block", stripped)
    @test !occursin("in_inline_raw", stripped)
end

@testitem "typst_reads discovers targets, aliases, recursive includes, and cross-pipeline imports" setup = [
    FileFixtures,
] begin
    using Archer: typst_reads
    mktempdir() do dir
        write_files(
            dir,
            "preamble.typ" => """
            #import "@preview/archer:0.1.0"
            #let rt = archer.connect(p => read(p, encoding: none))
            #let prep-rt = rt.with(pipeline: "prep")
            """,
            "chapters/methods.typ" => """
            #import "/preamble.typ": rt, prep-rt
            #let excl = rt("exclusions", csv)
            #let clean = prep-rt("clean_data", json)
            // rt("ignored_comment", csv)
            """,
            "paper.typ" => """
            #import "preamble.typ": rt
            #import "@preview/fletcher:0.5.3" as fletcher
            #let counts = rt("counts", toml)
            #let fig = read-target("fit_plot", image.with(width: 80%))
            #let ext = read-target("other", yaml, pipeline: "upstream")
            #include "chapters/methods.typ"
            """,
        )
        imports = Tuple{Symbol, Symbol}[]
        reads, dynamic = typst_reads(joinpath(dir, "paper.typ"); root = dir, imports)
        @test reads == [:counts, :fit_plot, :exclusions]
        @test imports == [(:upstream, :other), (:prep, :clean_data)]
        @test isempty(dynamic)
    end
end

@testitem "typst_reads warns on dynamic target names and non-literal includes" setup = [
    FileFixtures,
] begin
    using Archer: typst_reads
    mktempdir() do dir
        write_files(
            dir,
            "doc.typ" => """
            #let x = read-target(target_name, csv)
            #include chapter_path
            We include some plain English prose here.
            """,
        )
        reads, dynamic = typst_reads(joinpath(dir, "doc.typ"); root = dir)
        @test isempty(reads)
        @test length(dynamic) == 2
    end
end

@testitem "typst_target builds with DocumentFormat, --deps tracking, early cutoff, and multi-page cleanup" setup = [
    FileFixtures,
] begin
    mktempdir() do dir
        write_files(
            dir,
            "style.typ" => "#let accent = blue\n",
            "doc.typ" => """
            #import "@preview/archer:0.1.0"
            #let read-target = archer.connect(p => read(p, encoding: none))
            #import "style.typ": accent
            #let c = read-target("counts", toml)
            // header comment
            body
            """,
        )
        # Mock Typst runner that reads --deps path, writes depfile (including a fake
        # external @preview cache file to verify filtering), and writes output stripping // lines.
        seen_args = Vector{Vector{String}}()
        function fake_runner(args, run_dir)
            push!(seen_args, copy(args))
            dep_i = findfirst(==("--deps"), args)
            depfile = args[dep_i + 1]
            in_path = args[end - 1]
            out_path = args[end]
            ext_cache = joinpath(mktempdir(), "preview_pkg.typ")
            write(ext_cache, "// cached pkg")
            deps = [
                in_path,
                joinpath(run_dir, "style.typ"),
                joinpath(run_dir, "_targets", "meta", "counts.toml"),
                ext_cache,
            ]
            write(depfile, join(deps, '\0'))
            src = read(in_path, String) * "\n" * read(joinpath(run_dir, "style.typ"), String)
            rendered = join([l for l in split(src, '\n') if !startswith(strip(l), "//")], "\n")
            write(out_path, rendered)
        end

        store = joinpath(dir, "_targets")
        p = assemble_pipeline(
            target(:counts, () -> Dict("n" => 10); format = :toml),
            typst_target(
                :doc,
                joinpath(dir, "doc.typ");
                output = joinpath(dir, "out", "doc.pdf"),
                root = dir,
                inputs = (draft = false, label = "v1"),
                creation_timestamp = 0,
                render = fake_runner,
            ),
            target(:after, doc -> length(read(doc, String))),
        )
        build() = make_targets(p; store, root = dir, io = devnull)

        @test build().built == [:counts, :doc, :after]
        @test read_target(:doc; store) == "out/doc.pdf"
        @test isempty(build().built)

        # CLI args include --root, --deps, --deps-format zero, --creation-timestamp, archer-store, and inputs
        first_args = seen_args[1]
        @test "--root" in first_args
        @test "--deps-format" in first_args && "zero" in first_args
        @test "--creation-timestamp" in first_args && "0" in first_args
        @test "archer-store=/_targets" in first_args
        @test "draft=false" in first_args && "label=v1" in first_args

        # Tracked inputs include doc.typ and style.typ, NOT store files or external @preview cache
        rec = Archer.read_meta(Archer.open_store(store), :doc)
        @test rec.files == ["out/doc.pdf"]
        @test "doc.typ" in rec.input_files
        @test "style.typ" in rec.input_files
        @test all(f -> !startswith(f, "_targets/") && !isabspath(f), rec.input_files)

        # Comment-only edit rebuilds :doc, but early cutoff skips :after
        write_files(dir, "doc.typ" => replace(read(joinpath(dir, "doc.typ"), String), "// header comment" => "// edited comment"))
        s = build()
        @test s.built == [:doc]
        @test s.skipped == [:counts, :after]

        # Editing transitive imported style.typ rebuilds :doc and :after
        write_files(dir, "style.typ" => "#let accent = red\n")
        s = build()
        @test s.built == [:doc, :after]
        @test s.skipped == [:counts]
    end
end

@testitem "typst_target handles multi-page {p} templates and cleans stale pages" setup = [
    FileFixtures,
] begin
    mktempdir() do dir
        write_files(dir, "slides.typ" => "page1\npage2\npage3")
        page_count = Ref(3)
        function multi_runner(args, run_dir)
            depfile = args[findfirst(==("--deps"), args) + 1]
            out_tpl = args[end]
            write(depfile, args[end - 1])
            for k in 1:page_count[]
                write(replace(out_tpl, "{p}" => string(k)), "slide $k")
            end
        end
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(
            typst_target(
                :slides,
                joinpath(dir, "slides.typ");
                output = joinpath(dir, "out", "slide-{p}.png"),
                root = dir,
                render = multi_runner,
            ),
        )
        build() = make_targets(p; store, root = dir, io = devnull)
        @test build().built == [:slides]
        @test read_target(:slides; store) == ["out/slide-1.png", "out/slide-2.png", "out/slide-3.png"]

        # Shrink from 3 pages to 2: stale slide-3.png is removed
        page_count[] = 2
        write_files(dir, "slides.typ" => "page1\npage2")
        @test build().built == [:slides]
        @test read_target(:slides; store) == ["out/slide-1.png", "out/slide-2.png"]
        @test !isfile(joinpath(dir, "out", "slide-3.png"))
    end
end

@testitem "typst_target tracks cross-pipeline imports and validates options" setup = [
    FileFixtures,
] begin
    mktempdir() do dir
        write_files(
            dir,
            "report.typ" => """
            #import "@preview/archer:0.1.0"
            #let read-target = archer.connect(p => read(p, encoding: none))
            #let clean = read-target("clean", toml, pipeline: "prep")
            """,
        )
        # Build upstream :prep pipeline in _targets/prep
        prep_store = joinpath(dir, "_targets", "prep")
        main_store = joinpath(dir, "_targets", "default")
        val = Ref(1)
        prep_p = assemble_pipeline(
            target(:clean, () -> Dict("v" => val[]); format = :toml, cue = :always),
        )
        make_targets(prep_p; store = prep_store, root = dir, io = devnull)

        function stub_runner(args, run_dir)
            depfile = args[findfirst(==("--deps"), args) + 1]
            write(depfile, args[end - 1])
            write(args[end], "pdf v=$(val[])")
        end
        main_p = assemble_pipeline(
            typst_target(
                :report,
                joinpath(dir, "report.typ");
                output = joinpath(dir, "report.pdf"),
                root = dir,
                render = stub_runner,
            ),
        )
        build_main() = make_targets(main_p; store = main_store, root = dir, io = devnull)
        @test build_main().built == [:report]
        @test isempty(build_main().built)

        # Updating :clean in :prep invalidates :report with :import_changed
        val[] = 2
        make_targets(prep_p; store = prep_store, root = dir, io = devnull)
        @test outdated_targets(main_p; store = main_store, root = dir) ==
            [(name = :report, reason = :import_changed)]
        @test build_main().built == [:report]
        @test isempty(build_main().built)

        # Validation checks
        @test_throws "not a `.typ` file" typst_target(:bad, joinpath(dir, "x.txt"))
        @test_throws "does not exist" typst_target(:missing, joinpath(dir, "nope.typ"))
        @test_throws "cannot be set" typst_target(:bad, joinpath(dir, "report.typ"); format = :file)
        @test_throws "input `bad`" typst_target(:bad, joinpath(dir, "report.typ"); inputs = (bad = [1, 2],))

        # Store outside --root errors clearly when document uses @preview/archer
        outside_store = joinpath(mktempdir(), "_targets")
        @test_throws "outside Typst root" make_targets(
            main_p;
            store = outside_store,
            root = dir,
            io = devnull,
        )
    end
end

@testitem "real Typst CLI end-to-end with @local/archer package (skipped without Typst >= 0.13)" setup = [
    FileFixtures,
] begin
    using JSON, CSV, DataFrames
    typst_exe = Sys.which("typst")
    has_typst_013 = if typst_exe === nothing
        false
    else
        ver_str = try
            read(`$typst_exe --version`, String)
        catch
            ""
        end
        m = match(r"typst\s+(\d+)\.(\d+)", lowercase(ver_str))
        m !== nothing && (
            parse(Int, Archer.capture(m, 1)) > 0 ||
            parse(Int, Archer.capture(m, 2)) >= 13
        )
    end

    if !has_typst_013
        @test_skip "typst >= 0.13 is not installed" == ""
    else
        mktempdir() do dir
            # Mount the in-repo typst/archer package as @local/archer:0.1.0
            pkg_data = joinpath(dir, "pkg_data")
            install_typst_package(; data_dir = pkg_data, quiet = true)
            pkg_root = joinpath(pkg_data, "typst", "packages")

            # Prepare an upstream :prep pipeline target
            prep_store = joinpath(dir, "_targets", "prep")
            prep_p = assemble_pipeline(
                target(:prep_cfg, () -> Dict("tag" => "PREP_OK"); format = :toml),
            )
            make_targets(prep_p; store = prep_store, root = dir, io = devnull)

            write_files(
                dir,
                "report.typ" => """
                #import "@local/archer:0.1.0"
                #let read-target = archer.connect(p => read(p, encoding: none))

                #let j = read-target("j_data", json)
                #let t = read-target("t_data", toml)
                #let y = read-target("y_data", yaml)
                #let tbl = read-target("tbl", csv)
                #let semi = read-target("semi", csv)
                #let note = read-target("note_file", read)
                #let branches = read-target("branch_vals", json)
                #let prep = read-target("prep_cfg", toml, pipeline: "prep")

                // editable comment
                JSON=#j.n TOML=#t.label YAML=#y.items.len() CSV=#tbl.len() SEMI=#semi.len()
                NOTE=#note BRANCHES=#branches.map(b => str(b.x)).join(",") PREP=#prep.tag
                """,
                "bad_jld2.typ" => """
                #import "@local/archer:0.1.0"
                #let read-target = archer.connect(p => read(p, encoding: none))
                #let x = read-target("jld2_data", json)
                #x
                """,
                "bad_reader.typ" => """
                #import "@local/archer:0.1.0"
                #let read-target = archer.connect(p => read(p, encoding: none))
                #let x = read-target("t_data", csv)
                #x
                """,
            )

            store = joinpath(dir, "_targets", "default")
            pkg_args = ["--package-path", pkg_root]
            p = assemble_pipeline(
                target(:j_data, () -> Dict("n" => 42); format = :json),
                target(:t_data, () -> Dict("label" => "COHORT"); format = :toml),
                target(:y_data, () -> Dict("items" => [1, 2, 3]); format = :yaml),
                target(:tbl, () -> DataFrame(a = [1, 2], b = ["x", "y"]); format = :csv),
                target(:semi, () -> DataFrame(a = [1, 2], b = ["p", "q"]); format = CSVFormat(; delim = ';')),
                target(:note_file, () -> (write(joinpath(dir, "note.txt"), "HELLO_FILE"); "note.txt"); format = :file),
                target(:grid, () -> [10, 20]),
                target(:branch_vals, grid -> Dict("x" => grid); pattern = :grid, format = :json),
                target(:jld2_data, () -> Dict("bin" => 1)),
                typst_target(
                    :report,
                    joinpath(dir, "report.typ");
                    output = joinpath(dir, "out", "report.pdf"),
                    root = dir,
                    typst_args = pkg_args,
                    creation_timestamp = 0,
                ),
                target(:after_report, report -> filesize(report)),
            )
            build() = make_targets(p; store, root = dir, io = devnull)
            res = build()
            @test :report in res.built
            @test :after_report in res.built
            @test read_target(:report; store) == "out/report.pdf"
            @test isfile(joinpath(dir, "out", "report.pdf"))
            @test isempty(build().built)

            # Deterministic PDF + DocumentFormat: comment edit triggers early cutoff!
            write_files(
                dir,
                "report.typ" => replace(
                    read(joinpath(dir, "report.typ"), String),
                    "// editable comment" => "// changed comment only",
                ),
            )
            res2 = build()
            @test res2.built == [:report]
            @test :after_report in res2.skipped

            # Informative error on incompatible :jld2 format
            p_bad_jld2 = assemble_pipeline(
                target(:jld2_data, () -> Dict("bin" => 1)),
                typst_target(
                    :bad_jld2,
                    joinpath(dir, "bad_jld2.typ");
                    root = dir,
                    typst_args = pkg_args,
                ),
            )
            @test_throws "format ':jld2', which Typst cannot read directly" make_targets(
                p_bad_jld2;
                store,
                root = dir,
                io = devnull,
            )

            # Informative error on reader/format mismatch
            p_bad_reader = assemble_pipeline(
                target(:t_data, () -> Dict("label" => "COHORT"); format = :toml),
                typst_target(
                    :bad_reader,
                    joinpath(dir, "bad_reader.typ");
                    root = dir,
                    typst_args = pkg_args,
                ),
            )
            @test_throws "does not match the `csv` reader" make_targets(
                p_bad_reader;
                store,
                root = dir,
                io = devnull,
            )
        end
    end
end

@testitem "install_typst_package installs bundled archer Typst package" setup = [JETChecks] begin
    mktempdir() do data_dir
        dest = install_typst_package(; data_dir, quiet = true)
        @test dest == joinpath(data_dir, "typst", "packages", "local", "archer", "0.1.0")
        @test isfile(joinpath(dest, "typst.toml"))
        @test isfile(joinpath(dest, "lib.typ"))
        @test isfile(joinpath(dest, "src", "resolve.typ"))
        @test isfile(joinpath(dest, "LICENSE"))
        @test isfile(joinpath(dest, "README.md"))
        @test_throws "already installed" install_typst_package(; data_dir, force = false, quiet = true)
        @test install_typst_package(; data_dir, force = true, quiet = true) == dest
        @test_throws ArgumentError install_typst_package(; data_dir, namespace = "bad/ns", quiet = true)
        @test_call install_typst_package(; data_dir, force = true, quiet = true)
    end
end
