## Quarto documents
##
## Reading a `.qmd` without Quarto: its executable Julia code, the files it
## includes, its front matter's output formats, and the targets its code reads
## with `read_target` / `@load_targets`. This is what lets a report's dependencies be
## known when the pipeline is built, with no Quarto call.

const FENCE = r"^\s*(`{3,}|~{3,})\s*(.*?)\s*$"
const JULIA_CELL = r"^\{julia(?:[\s,}]|$)"
const INLINE_JULIA = r"`\{julia\}\s+([^`]+)`"
const INCLUDE_SHORTCODE = r"\{\{<\s*include\s+(\"[^\"]+\"|'[^']+'|[^\s>]+)\s*>\}\}"
const EVAL_FALSE = r"^\s*#\|\s*eval\s*:\s*false\s*$"

# Untyped `m`: packages such as StringViews return their own match types.
"Capture group `i` of regex match `m`, or an empty string if it did not participate."
capture(m, i::Integer) = something(m.captures[i], "")

"""
    QuartoText(cells, inline, prose)

The parts of a Quarto document: the code of its executable Julia cells, its
inline Julia expressions, and the lines outside code blocks.
"""
struct QuartoText
    cells::Vector{String}
    inline::Vector{String}
    prose::Vector{String}
end

"Whether a fence line `closing` ends the block opened by `fence`."
closes(fence::AbstractString, closing) = isempty(capture(closing, 2)) &&
    capture(closing, 1)[1] == fence[1] &&
    length(capture(closing, 1)) >= length(fence)

"""
    quarto_text(text)

Split a Quarto document into its executable Julia cells (those not marked
`#| eval: false`), inline `` `{julia} ...` `` expressions and the remaining
lines. Code in other blocks (including non-executable ```` ```julia ````
blocks) is left out of all three.
"""
function quarto_text(text::AbstractString)
    cells, inline, prose = String[], String[], String[]
    fence = nothing # the opening fence of the block we are in
    cell = nothing  # lines of the Julia cell we are in
    for line in eachsplit(text, '\n')
        m = match(FENCE, line)
        if fence === nothing
            if m === nothing
                push!(prose, line)
                append!(
                    inline,
                    (strip(capture(c, 1)) for c in eachmatch(INLINE_JULIA, line))
                )
            else
                fence = capture(m, 1)
                cell = occursin(JULIA_CELL, capture(m, 2)) ? String[] : nothing
            end
        elseif m !== nothing && closes(fence, m)
            cell === nothing ||
                any(l -> occursin(EVAL_FALSE, l), cell) ||
                push!(cells, join(cell, '\n'))
            fence, cell = nothing, nothing
        elseif cell !== nothing
            push!(cell, line)
        end
    end
    return QuartoText(cells, inline, prose)
end

"Paths of the files `prose` includes with `{{< include ... >}}`, as written."
function quarto_includes(prose::Vector{String})
    return String[
        strip(capture(m, 1), ['"', '\''])
        for line in prose
        for m in eachmatch(INCLUDE_SHORTCODE, line)
    ]
end

is_julia_file(file::AbstractString) = endswith(lowercase(file), ".jl")

"""
    source_code(file)

The executable Julia code of a source file: all of a `.jl` file, or the
executable cells and inline code of a document.
"""
function source_code(file::AbstractString)
    text = read(file, String)
    is_julia_file(file) && return [text]
    parts = quarto_text(text)
    return vcat(parts.cells, parts.inline)
end

"""
    quarto_sources(path; dynamic = String[], project_dir = nothing)

The absolute paths of a document and of every file it uses, recursively, in
the order they are first reached: documents it includes with
`{{< include >}}`, and Julia files its code (or theirs) loads with
`include("...")` or `includet("...")`. As in Quarto, paths in a document,
included documents too, are relative to the directory of the top document
(`root`), except paths starting with `/` which resolve from `project_dir` when
the document belongs to a Quarto project; paths in a Julia file are relative to
that file. An include that does not exist is an error. Includes whose path is
not a literal are pushed to `dynamic`, as text.
"""
function quarto_sources(
    path::AbstractString,
    found = String[];
    dynamic::Vector{String} = String[],
    root::AbstractString = dirname(normpath(abspath(path))),
    project_dir::Union{Nothing, AbstractString} = nothing,
    code_cache::Union{Nothing, Dict{String, Vector{String}}} = nothing,
)
    file = normpath(abspath(path))
    file in found && return found
    isfile(file) || error("Quarto document `$file` does not exist")
    push!(found, file)
    text = read(file, String)
    if is_julia_file(file)
        linked = String[]
        codes = [text]
    else
        parts = quarto_text(text)
        linked = quarto_includes(parts.prose)
        codes = vcat(parts.cells, parts.inline)
    end
    code_cache === nothing || (code_cache[file] = codes)
    for code in codes
        paths, dyn = code_includes(code; file)
        append!(linked, paths)
        append!(dynamic, dyn)
    end
    base = is_julia_file(file) ? dirname(file) : root
    for inc in linked
        target = if !is_julia_file(file) && startswith(inc, "/") && project_dir !== nothing
            normpath(joinpath(project_dir, lstrip(inc, '/')))
        else
            normpath(joinpath(base, inc))
        end
        isfile(target) || error("`$file` includes `$inc`, which does not exist")
        quarto_sources(target, found; dynamic, root, project_dir, code_cache)
    end
    return found
end

## Dependencies

# `name`, `Mod.name` or a `GlobalRef` to `name`.
function is_named(ex, name::Symbol)
    ex === name && return true
    ex isa GlobalRef && return ex.name === name
    return Meta.isexpr(ex, :.) && length(ex.args) == 2 && ex.args[2] == QuoteNode(name)
end

positional_args(call::Expr) = [
    a
    for a in call.args[2:end]
    if !Meta.isexpr(a, (:parameters, :kw))
]

"The value of keyword argument `key` in call `ex` (`f(x; key = v)` or `f(x, key = v)`), or `nothing`."
function keyword_value(ex::Expr, key::Symbol)
    for a in ex.args[2:end]
        if Meta.isexpr(a, :parameters)
            for p in a.args
                Meta.isexpr(p, :kw) && p.args[1] === key && return p.args[2]
            end
        elseif Meta.isexpr(a, :kw) && a.args[1] === key
            return a.args[2]
        end
    end
    return nothing
end

literal_symbol(x) = (x isa QuoteNode && x.value isa Symbol) ? x.value : nothing

"""
    read_targets!(found, dynamic, ex, imports = [])

Collect into `found` the target names `ex` reads with `read_target(:name, ...)`
or `@load_targets name...` (plain or qualified), into `imports` the reads of
another pipeline's targets (`read_target(:name; pipeline = :other)`, `@load_targets
pipeline = :other name`) as `(pipeline, name)`, and into `dynamic` the reads
whose names, or pipelines, are not literals.
"""
function read_targets!(
    found::Vector{Symbol},
    dynamic::Vector{String},
    ex,
    imports::Vector{Tuple{Symbol, Symbol}} = Tuple{Symbol, Symbol}[],
)
    ex isa Expr || return nothing
    Meta.isexpr(ex, :quote) && return nothing
    if Meta.isexpr(ex, :call) &&
            (is_named(ex.args[1], :read_target) || is_named(ex.args[1], :tar_read))
        args = positional_args(ex)
        name = literal_symbol(isempty(args) ? nothing : args[1])
        pipeline = keyword_value(ex, :pipeline)
        if name === nothing ||
                (pipeline !== nothing && literal_symbol(pipeline) === nothing)
            push!(dynamic, string(ex))
        elseif pipeline === nothing
            push!(found, name)
        else
            push!(imports, (literal_symbol(pipeline)::Symbol, name))
        end
    elseif Meta.isexpr(ex, :macrocall) && (
            is_named(ex.args[1], Symbol("@load_targets")) ||
                is_named(ex.args[1], Symbol("@tar_load"))
        )
        options = filter(a -> Meta.isexpr(a, :(=)), ex.args[3:end])
        option = findfirst(o -> o.args[1] === :pipeline, options)
        pipeline = option === nothing ? nothing : literal_symbol(options[option].args[2])
        for a in ex.args[3:end]
            (a isa LineNumberNode || Meta.isexpr(a, :(=))) && continue # options
            if !(a isa Symbol) || (option !== nothing && pipeline === nothing)
                push!(dynamic, string(ex))
            elseif pipeline === nothing
                push!(found, a)
            else
                push!(imports, (pipeline, a))
            end
        end
        return nothing
    end
    foreach(a -> read_targets!(found, dynamic, a, imports), ex.args)
    return nothing
end

const INCLUDE_CALLS = (:include, :includet)

# A path written as a literal: `"a.jl"`, or `joinpath(@__DIR__, "a", "b.jl")`
# (relative to the including file either way). `nothing` otherwise.
literal_path(p::AbstractString) = String(p)
function literal_path(p::Expr)
    (Meta.isexpr(p, :call) && is_named(p.args[1], :joinpath)) || return nothing
    parts = p.args[2:end]
    (
        !isempty(parts) &&
            Meta.isexpr(parts[1], :macrocall) &&
            parts[1].args[1] === Symbol("@__DIR__") &&
            all(x -> x isa AbstractString, parts[2:end])
    ) || return nothing
    return joinpath(String.(parts[2:end])...)
end
literal_path(_) = nothing

"""
    include_paths!(paths, dynamic, ex)

Collect into `paths` the files `ex` loads with `include("...")`,
`Base.include(mod, "...")` or `includet("...")`, and into `dynamic` the
includes (as text) whose path is not a literal.
"""
function include_paths!(paths::Vector{String}, dynamic::Vector{String}, ex)
    ex isa Expr || return nothing
    Meta.isexpr(ex, :quote) && return nothing
    if Meta.isexpr(ex, :call) && any(n -> is_named(ex.args[1], n), INCLUDE_CALLS)
        args = positional_args(ex)
        path = isempty(args) ? nothing : literal_path(args[end])
        path === nothing ? push!(dynamic, string(ex)) : push!(paths, path)
        return nothing
    end
    foreach(a -> include_paths!(paths, dynamic, a), ex.args)
    return nothing
end

"`(paths, dynamic)`: the files Julia `code` includes (see [`include_paths!`](@ref))."
function code_includes(code::AbstractString; file::AbstractString = "none")
    paths, dynamic = String[], String[]
    include_paths!(paths, dynamic, Meta.parseall(code; filename = file))
    return unique!(paths), unique!(dynamic)
end

"""
    code_reads(code; file = "none", imports = [])

`(names, dynamic)`: the targets Julia `code` reads, in order of first use, and
the reads (as text) whose target name is not a literal. Reads of another
pipeline's targets go to `imports` instead (see [`read_targets!`](@ref)). Code
that does not parse contributes what parses.
"""
function code_reads(
    code::AbstractString;
    file::AbstractString = "none",
    imports::Vector{Tuple{Symbol, Symbol}} = Tuple{Symbol, Symbol}[],
)
    found, dynamic = Symbol[], String[]
    read_targets!(found, dynamic, Meta.parseall(code; filename = file), imports)
    unique!(imports)
    return unique!(found), unique!(dynamic)
end

"""
    quarto_reads(path; imports = [])

`(names, dynamic)` for a document and the files it uses (see
[`code_reads`](@ref) and [`quarto_sources`](@ref)); `dynamic` also holds the
includes whose path is not a literal, and `imports` gets the reads of other
pipelines' targets.
"""
function quarto_reads(
    path::AbstractString;
    imports::Vector{Tuple{Symbol, Symbol}} = Tuple{Symbol, Symbol}[],
    project_dir::Union{Nothing, AbstractString} = nothing,
    code_cache::Dict{String, Vector{String}} = Dict{String, Vector{String}}(),
)
    found, dynamic = Symbol[], String[]
    for file in quarto_sources(path; dynamic, project_dir, code_cache)
        for code in get(code_cache, file, String[])
            names, dyn = code_reads(code; file, imports)
            append!(found, names)
            append!(dynamic, dyn)
        end
    end
    unique!(imports)
    return unique!(found), unique!(dynamic)
end

## Front matter, Quarto configs and outputs

"""
    OrderedYAMLMap

An insertion-ordered `AbstractDict{String, Any}` passed to `YAML.load` as
`dicttype`, keeping YAML key order (e.g. multiple output formats) deterministic
and normalizing keys to `String`.
"""
struct OrderedYAMLMap <: AbstractDict{String, Any}
    entries::Vector{Pair{String, Any}}
end
OrderedYAMLMap() = OrderedYAMLMap(Pair{String, Any}[])
OrderedYAMLMap(pairs::AbstractVector{<:Pair}) = OrderedYAMLMap(
    Pair{String, Any}[string(k) => v for (k, v) in pairs],
)
Base.length(m::OrderedYAMLMap) = length(m.entries)
Base.iterate(m::OrderedYAMLMap, state...) = iterate(m.entries, state...)
function Base.setindex!(m::OrderedYAMLMap, v, k)
    ks = string(k)
    for i in eachindex(m.entries)
        if m.entries[i].first == ks
            m.entries[i] = ks => v
            return m
        end
    end
    push!(m.entries, ks => v)
    return m
end
function Base.get(m::OrderedYAMLMap, k, default)
    ks = string(k)
    for (ek, ev) in m.entries
        ek == ks && return ev
    end
    return default
end
Base.haskey(m::OrderedYAMLMap, k) = any(p -> p.first == string(k), m.entries)

"Parse YAML text as an [`OrderedYAMLMap`](@ref) (empty if blank or comment-only)."
function parse_yaml_map(
    text::AbstractString;
    file::Union{Nothing, AbstractString} = nothing,
)::OrderedYAMLMap
    isempty(strip(text)) && return OrderedYAMLMap()
    parsed = try
        YAML.load(String(text); dicttype = OrderedYAMLMap)
    catch e
        where = file === nothing ? "YAML front matter" : "`$file`"
        error("cannot parse $where: $(sprint(showerror, e))")
    end
    parsed === nothing && return OrderedYAMLMap()
    parsed isa OrderedYAMLMap && return parsed
    where = file === nothing ? "YAML front matter" : "`$file`"
    error("$where must be a YAML mapping")
end

"The lines of a document's YAML front matter (empty if it has none)."
function front_matter(text::AbstractString)::Vector{String}
    lines = split(text, '\n')
    (isempty(lines) || rstrip(lines[1]) != "---") && return String[]
    stop = findnext(l -> rstrip(l) in ("---", "..."), lines, 2)
    stop === nothing && return String[]
    return String[String(l) for l in lines[2:(stop - 1)]]
end

"Parse a document's YAML front matter into an [`OrderedYAMLMap`](@ref)."
function front_matter_yaml(
    text::AbstractString;
    file::Union{Nothing, AbstractString} = nothing,
)::OrderedYAMLMap
    lines = front_matter(text)
    isempty(lines) && return OrderedYAMLMap()
    return parse_yaml_map(join(lines, '\n'); file)
end

"The value of a top-level key of the front matter, or `nothing`."
function front_matter_value(lines::Vector{String}, key::AbstractString)
    isempty(lines) && return nothing
    v = get(parse_yaml_map(join(lines, '\n')), key, nothing)
    return v === nothing ? nothing : string(v)
end

"The format names declared under `format` in YAML mapping `cfg`, or `nothing` if unset."
function yaml_formats(cfg::AbstractDict)::Union{Nothing, Vector{String}}
    fmt = get(cfg, "format", nothing)
    fmt === nothing && return nothing
    if fmt isa AbstractString
        s = strip(String(fmt))
        return isempty(s) ? nothing : [s]
    elseif fmt isa AbstractDict
        names = String[String(k) for k in keys(fmt)]
        return isempty(names) ? nothing : names
    elseif fmt isa AbstractVector
        names = String[strip(String(x)) for x in fmt if x isa AbstractString && !isempty(strip(x))]
        return isempty(names) ? nothing : names
    end
    return nothing
end

"""
    front_matter_formats(lines)

The output formats named by the front matter's `format` key: its value
(`format: pdf`), or the keys nested under it; `["html"]`, Quarto's default,
without one.
"""
function front_matter_formats(lines::Vector{String})
    isempty(lines) && return ["html"]
    return something(yaml_formats(parse_yaml_map(join(lines, '\n'))), ["html"])
end

const QUARTO_CONFIG_NAMES = ("_quarto.yml", "_quarto.yaml")
const METADATA_CONFIG_NAMES = ("_metadata.yml", "_metadata.yaml")

const PROJECT_DEFAULT_OUTPUT_DIRS = Dict(
    "website" => "_site",
    "book" => "_book",
    "manuscript" => "_manuscript",
)

function find_named_file(dir::AbstractString, names)
    for name in names
        candidate = joinpath(dir, name)
        isfile(candidate) && return normpath(candidate)
    end
    return nothing
end

"Path to `_quarto.yml` / `_quarto.yaml` directly in `dir`, or `nothing`."
find_quarto_config(dir::AbstractString) = find_named_file(dir, QUARTO_CONFIG_NAMES)

"Path to `_metadata.yml` / `_metadata.yaml` directly in `dir`, or `nothing`."
find_metadata_config(dir::AbstractString) = find_named_file(dir, METADATA_CONFIG_NAMES)

function is_within_dir(path::AbstractString, root::AbstractString)
    p = normpath(abspath(path))
    r = normpath(abspath(root))
    p == r && return true
    prefix = rstrip(r, ['/', '\\']) * Base.Filesystem.path_separator
    return startswith(p, prefix)
end

"""
    find_quarto_project(path; stop_at = nothing)

Walk upward from `path` (a file or directory) for `_quarto.yml` / `_quarto.yaml`.
Returns `(dir, config)` or `nothing`. If `stop_at` is given and `path` lies
within it, the search stops at `stop_at`.
"""
function find_quarto_project(
    path::AbstractString;
    stop_at::Union{Nothing, AbstractString} = nothing,
)
    full = normpath(abspath(path))
    dir = isdir(full) ? full : dirname(full)
    boundary = (stop_at !== nothing && is_within_dir(dir, stop_at)) ?
        normpath(abspath(stop_at)) : nothing
    while true
        cfg = find_quarto_config(dir)
        cfg !== nothing && return (dir = dir, config = cfg)
        boundary !== nothing && dir == boundary && return nothing
        parent = dirname(dir)
        parent == dir && return nothing
        dir = parent
    end
end

"The profiles chosen with `--profile` in `args` or `QUARTO_PROFILE` in `env`."
function requested_profiles(args::Vector{String}; env = ENV)::Vector{String}
    raw = nothing
    for (i, a) in enumerate(args)
        if startswith(a, "--profile=")
            raw = a[11:end]
        elseif a == "--profile" && i < length(args)
            raw = args[i + 1]
        end
    end
    if raw === nothing
        raw = get(env, "QUARTO_PROFILE", "")
    end
    return String[strip(s) for s in split(String(raw), ',') if !isempty(strip(s))]
end

"Paths of `_quarto-<profile>.yml` / `.yaml` files in `project_dir` for active profiles."
function profile_configs(
    project_dir::AbstractString,
    args::Vector{String};
    env = ENV,
)::Vector{String}
    configs = String[]
    for profile in requested_profiles(args; env)
        cfg = find_named_file(
            project_dir,
            ("_quarto-$(profile).yml", "_quarto-$(profile).yaml"),
        )
        cfg !== nothing && push!(configs, cfg)
    end
    return configs
end

"The output directory chosen with `--output-dir` in `args`, or `nothing`."
function requested_output_dir(args::Vector{String})::Union{Nothing, String}
    raw = nothing
    for (i, a) in enumerate(args)
        if startswith(a, "--output-dir=")
            raw = a[14:end]
        elseif a == "--output-dir" && i < length(args)
            raw = args[i + 1]
        end
    end
    return (raw === nothing || isempty(strip(raw))) ? nothing : String(strip(raw))
end

"""
    metadata_chain(doc_path, project_dir = nothing)

Paths of `_metadata.yml` / `_metadata.yaml` files applying to `doc_path`, from
outermost (`project_dir`) to innermost (`dirname(doc_path)`).
"""
function metadata_chain(
    doc_path::AbstractString,
    project_dir::Union{Nothing, AbstractString} = nothing,
)::Vector{String}
    doc_dir = dirname(normpath(abspath(doc_path)))
    if project_dir === nothing || !is_within_dir(doc_dir, project_dir)
        cfg = find_metadata_config(doc_dir)
        return cfg === nothing ? String[] : [cfg]
    end
    root = normpath(abspath(project_dir))
    dirs = String[doc_dir]
    cur = doc_dir
    while cur != root
        parent = dirname(cur)
        parent == cur && break
        cur = parent
        push!(dirs, cur)
    end
    reverse!(dirs)
    configs = String[]
    for d in dirs
        cfg = find_metadata_config(d)
        cfg !== nothing && push!(configs, cfg)
    end
    return configs
end

"Normalize a `format:` YAML value into an `OrderedYAMLMap` mapping format name => options dict."
function normalize_format_map(fmt)::OrderedYAMLMap
    out = OrderedYAMLMap()
    if fmt isa AbstractString
        s = strip(String(fmt))
        isempty(s) || (out[s] = OrderedYAMLMap())
    elseif fmt isa AbstractVector
        for item in fmt
            item isa AbstractString || continue
            s = strip(String(item))
            isempty(s) || (out[s] = OrderedYAMLMap())
        end
    elseif fmt isa AbstractDict
        for (k, v) in fmt
            out[String(k)] = v isa AbstractDict ? deep_copy_yaml(v) : v
        end
    end
    return out
end

function deep_copy_yaml(x)
    x isa AbstractDict || return x
    out = OrderedYAMLMap()
    for (k, v) in x
        out[String(k)] = deep_copy_yaml(v)
    end
    return out
end

function deep_merge_yaml(base::AbstractDict, over::AbstractDict)::OrderedYAMLMap
    out = deep_copy_yaml(base)
    for (k, v) in over
        ks = String(k)
        prev = get(out, ks, nothing)
        if prev isa AbstractDict && v isa AbstractDict
            out[ks] = deep_merge_yaml(prev, v)
        else
            out[ks] = deep_copy_yaml(v)
        end
    end
    return out
end

"""
    merge_quarto_yaml(layers)

Merge Quarto YAML config mappings from lowest to highest precedence
(`_quarto.yml` → `_quarto-<profile>.yml` → `_metadata.yml` → document front
matter). Nested mappings deep-merge, except `format`: a more specific layer
that sets `format` replaces the active format list while inheriting per-format
options for formats that appear in both layers.
"""
function merge_quarto_yaml(layers::AbstractVector{<:AbstractDict})::OrderedYAMLMap
    merged = OrderedYAMLMap()
    for layer in layers
        for (k, v) in layer
            ks = String(k)
            if ks == "format" && v !== nothing
                over_fmts = normalize_format_map(v)
                if !isempty(over_fmts)
                    base_fmts = haskey(merged, "format") ?
                        normalize_format_map(merged["format"]) : OrderedYAMLMap()
                    next_fmts = OrderedYAMLMap()
                    for (fname, fopts) in over_fmts
                        prev_opts = get(base_fmts, fname, nothing)
                        if prev_opts isa AbstractDict && fopts isa AbstractDict
                            next_fmts[fname] = deep_merge_yaml(prev_opts, fopts)
                        elseif prev_opts isa AbstractDict && (fopts === nothing || fopts == "default")
                            next_fmts[fname] = deep_copy_yaml(prev_opts)
                        else
                            next_fmts[fname] = deep_copy_yaml(fopts)
                        end
                    end
                    merged["format"] = next_fmts
                end
            else
                prev = get(merged, ks, nothing)
                if prev isa AbstractDict && v isa AbstractDict
                    merged[ks] = deep_merge_yaml(prev, v)
                else
                    merged[ks] = deep_copy_yaml(v)
                end
            end
        end
    end
    return merged
end

"The Quarto project type from merged config (`\"default\"` when unset)."
function quarto_project_type(cfg::AbstractDict)::String
    proj = get(cfg, "project", nothing)
    proj isa AbstractDict || return "default"
    t = get(proj, "type", nothing)
    return (t isa AbstractString && !isempty(strip(t))) ? lowercase(strip(String(t))) : "default"
end

"The Quarto project output directory (relative string) from CLI args or config, or `nothing` for in-place."
function quarto_output_dir(
    cfg::AbstractDict,
    quarto_args::Vector{String} = String[],
)::Union{Nothing, String}
    cli = requested_output_dir(quarto_args)
    raw = if cli !== nothing
        cli
    else
        proj = get(cfg, "project", nothing)
        cfg_dir = proj isa AbstractDict ? get(proj, "output-dir", nothing) : nothing
        if cfg_dir isa AbstractString && !isempty(strip(cfg_dir))
            String(strip(cfg_dir))
        else
            get(PROJECT_DEFAULT_OUTPUT_DIRS, quarto_project_type(cfg), nothing)
        end
    end
    raw === nothing && return nothing
    cleaned = normpath(raw)
    return (cleaned == "." || isempty(cleaned)) ? nothing : cleaned
end

"The active output formats for a merged config and CLI `quarto_args`."
function quarto_formats(
    cfg::AbstractDict,
    quarto_args::Vector{String} = String[],
)::Vector{String}
    return something(requested_formats(quarto_args), yaml_formats(cfg), ["html"])
end

"Per-format YAML options dict for `fmt` in `cfg`, or an empty map."
function format_options(cfg::AbstractDict, fmt::AbstractString)::OrderedYAMLMap
    fmts = get(cfg, "format", nothing)
    fmts isa AbstractDict || return OrderedYAMLMap()
    opts = get(fmts, fmt, nothing)
    return opts isa AbstractDict ? deep_copy_yaml(opts) : OrderedYAMLMap()
end

"Whether `cfg` sets `output-file` at top level or under any active format in `formats`."
function quarto_has_output_file(cfg::AbstractDict, formats::Vector{String})::Bool
    top = get(cfg, "output-file", nothing)
    (top isa AbstractString && !isempty(strip(top))) && return true
    for fmt in formats
        v = get(format_options(cfg, fmt), "output-file", nothing)
        (v isa AbstractString && !isempty(strip(v))) && return true
    end
    return false
end

"Output extension for `fmt`, honoring `output-ext` in `cfg` before falling back to [`output_extension`](@ref)."
function quarto_format_extension(cfg::AbstractDict, fmt::AbstractString)::String
    for source in (format_options(cfg, fmt), cfg)
        v = get(source, "output-ext", nothing)
        if v isa AbstractString && !isempty(strip(v))
            return lstrip(strip(String(v)), '.')
        end
    end
    return output_extension(fmt)
end

"Whether `cfg` enables Quarto execution freeze (`execute.freeze` is `true` or `\"auto\"`)."
function quarto_freeze_enabled(cfg::AbstractDict)::Bool
    exec = get(cfg, "execute", nothing)
    val = exec isa AbstractDict ? get(exec, "freeze", nothing) : nothing
    val === nothing && (val = get(cfg, "freeze", nothing))
    val === true && return true
    val isa AbstractString && lowercase(strip(val)) in ("true", "auto") && return true
    return false
end

const BUILTIN_QUARTO_FILTERS = Set(["quarto", "citeproc"])

const YAML_ASSET_KEYS = (
    "css",
    "bibliography",
    "csl",
    "template",
    "include-in-header",
    "include-before-body",
    "include-after-body",
    "header-includes",
    "reference-doc",
    "brand",
    "theme",
    "scss",
    "metadata-files",
)

function is_url_like(s::AbstractString)
    return occursin(r"^[A-Za-z][A-Za-z0-9+.\-]*://", s)
end

function resolve_yaml_path(
    raw::AbstractString,
    layer_dir::AbstractString,
    project_dir::Union{Nothing, AbstractString},
)::Union{Nothing, String}
    s = strip(String(raw))
    (isempty(s) || is_url_like(s)) && return nothing
    if startswith(s, "/")
        project_dir === nothing && return normpath(s)
        return normpath(joinpath(project_dir, lstrip(s, '/')))
    end
    return normpath(joinpath(layer_dir, s))
end

"Collect string path candidates from a YAML value (string, vector, or `{path/file/light/dark}` dict)."
function collect_yaml_strings!(out::Vector{String}, val; dict_keys = ("path", "file", "light", "dark"))
    if val isa AbstractString
        push!(out, String(val))
    elseif val isa AbstractVector
        for item in val
            collect_yaml_strings!(out, item; dict_keys)
        end
    elseif val isa AbstractDict
        for k in dict_keys
            haskey(val, k) && collect_yaml_strings!(out, val[k]; dict_keys)
        end
    end
    return out
end

"If `name` matches an extension listed under `filters:` in `_extensions/`, return its manifest and contributed filter files."
function extension_filter_files(
    name::AbstractString,
    search_dirs::Vector{String},
)::Vector{String}
    found = String[]
    for base in search_dirs
        ext_root = joinpath(base, "_extensions")
        isdir(ext_root) || continue
        candidates = String[]
        direct = joinpath(ext_root, name)
        isdir(direct) && push!(candidates, direct)
        if !occursin('/', name) && !occursin('\\', name)
            for org in readdir(ext_root; join = true)
                isdir(org) || continue
                scoped = joinpath(org, name)
                isdir(scoped) && push!(candidates, scoped)
            end
        end
        for ext_dir in candidates
            manifest = find_named_file(ext_dir, ("_extension.yml", "_extension.yaml"))
            manifest === nothing && continue
            push!(found, manifest)
            ext_cfg = parse_yaml_map(read(manifest, String); file = manifest)
            contributes = get(ext_cfg, "contributes", nothing)
            contributes isa AbstractDict || continue
            raw_filters = String[]
            collect_yaml_strings!(raw_filters, get(contributes, "filters", nothing); dict_keys = ("path",))
            for f in raw_filters
                fp = normpath(joinpath(ext_dir, f))
                isfile(fp) && push!(found, fp)
            end
            return found
        end
    end
    return found
end

function collect_filter_files!(
    found::Vector{String},
    val,
    layer_dir::AbstractString,
    project_dir::Union{Nothing, AbstractString},
)
    raw = String[]
    collect_yaml_strings!(raw, val; dict_keys = ("path",))
    search_dirs = project_dir === nothing ? [layer_dir] : unique([project_dir, layer_dir])
    for entry in raw
        s = strip(entry)
        (isempty(s) || s in BUILTIN_QUARTO_FILTERS) && continue
        p = resolve_yaml_path(s, layer_dir, project_dir)
        if p !== nothing && isfile(p)
            push!(found, p)
        else
            append!(found, extension_filter_files(s, search_dirs))
        end
    end
    return found
end

function collect_asset_files!(
    found::Vector{String},
    mapping::AbstractDict,
    layer_dir::AbstractString,
    project_dir::Union{Nothing, AbstractString},
)
    for key in ("filters", "lua-filters")
        haskey(mapping, key) && collect_filter_files!(found, mapping[key], layer_dir, project_dir)
    end
    for key in YAML_ASSET_KEYS
        haskey(mapping, key) || continue
        raw = String[]
        collect_yaml_strings!(raw, mapping[key])
        for entry in raw
            p = resolve_yaml_path(entry, layer_dir, project_dir)
            p !== nothing && isfile(p) && push!(found, p)
        end
    end
    return found
end

"""
    yaml_referenced_files(cfg, layer_dir; project_dir = nothing, formats = nothing)

Existing local files referenced by `cfg` (standalone Lua/JSON `filters:`,
named filter extensions' scripts, and local assets such as `.scss` themes,
`css`, `bibliography`, `csl`, `template`, `include-*`, `pre-render`,
`post-render`). Relative paths resolve from `layer_dir`; leading `/` paths
resolve from `project_dir`.
"""
function yaml_referenced_files(
    cfg::AbstractDict,
    layer_dir::AbstractString;
    project_dir::Union{Nothing, AbstractString} = nothing,
    formats::Union{Nothing, Vector{String}} = nothing,
)::Vector{String}
    found = String[]
    collect_asset_files!(found, cfg, layer_dir, project_dir)
    fmts = get(cfg, "format", nothing)
    if fmts isa AbstractDict
        selected = formats === nothing ? collect(keys(fmts)) : formats
        for fname in selected
            fopts = get(fmts, fname, nothing)
            fopts isa AbstractDict && collect_asset_files!(found, fopts, layer_dir, project_dir)
        end
    end
    proj = get(cfg, "project", nothing)
    if proj isa AbstractDict
        for key in ("pre-render", "post-render")
            haskey(proj, key) || continue
            raw = String[]
            collect_yaml_strings!(raw, proj[key])
            for entry in raw
                p = resolve_yaml_path(entry, layer_dir, project_dir)
                p !== nothing && isfile(p) && push!(found, p)
            end
        end
    end
    return unique!(found)
end

"""
    QuartoDocConfig(project_dir, config_files, merged, formats, output_dir, assets)

Resolved Quarto configuration for a document: enclosing project directory (if
any), every `_quarto*.yml` and `_metadata.yml` file consulted, the merged YAML
mapping, active output formats, resolved `output-dir` (or `nothing`), and
referenced local filter/asset files.
"""
struct QuartoDocConfig
    project_dir::Union{Nothing, String}
    config_files::Vector{String}
    merged::OrderedYAMLMap
    formats::Vector{String}
    output_dir::Union{Nothing, String}
    assets::Vector{String}
end

"Load and merge Quarto config layers (`_quarto*.yml`, `_metadata.yml`, and document front matter) for `doc_path`."
function resolve_doc_config(
    doc_path::AbstractString,
    quarto_args::Vector{String} = String[];
    stop_at::Union{Nothing, AbstractString} = nothing,
    env = ENV,
)::QuartoDocConfig
    file = normpath(abspath(doc_path))
    proj = find_quarto_project(file; stop_at)
    project_dir = proj === nothing ? nothing : proj.dir
    config_files = String[]
    layers = Tuple{OrderedYAMLMap, String}[]
    if proj !== nothing
        push!(config_files, proj.config)
        push!(layers, (parse_yaml_map(read(proj.config, String); file = proj.config), proj.dir))
        for pcfg in profile_configs(proj.dir, quarto_args; env)
            push!(config_files, pcfg)
            push!(layers, (parse_yaml_map(read(pcfg, String); file = pcfg), proj.dir))
        end
    end
    for mcfg in metadata_chain(file, project_dir)
        push!(config_files, mcfg)
        push!(layers, (parse_yaml_map(read(mcfg, String); file = mcfg), dirname(mcfg)))
    end
    doc_yaml = front_matter_yaml(read(file, String); file)
    push!(layers, (doc_yaml, dirname(file)))

    merged = merge_quarto_yaml([m for (m, _) in layers])
    formats = quarto_formats(merged, quarto_args)
    output_dir = quarto_output_dir(merged, quarto_args)
    assets = String[]
    for (m, dir) in layers
        append!(assets, yaml_referenced_files(m, dir; project_dir, formats))
    end
    unique!(assets)
    return QuartoDocConfig(project_dir, config_files, merged, formats, output_dir, assets)
end

## Project discovery

"Whether normalized relative path `rel` (with `/` separators) matches a Quarto `project.render` glob `pattern`."
function quarto_glob_match(pattern::AbstractString, rel::AbstractString)::Bool
    pat = replace(strip(String(pattern)), '\\' => '/')
    pat = lstrip(pat, '/')
    startswith(pat, "./") && (pat = pat[3:end])
    isempty(pat) && return false
    r = replace(String(rel), '\\' => '/')
    if endswith(pat, "/")
        prefix = pat
        return startswith(r, prefix)
    end
    # Exact directory prefix (e.g. `drafts` matching `drafts/a.qmd`)
    if !occursin('*', pat) && !occursin('?', pat)
        return r == pat || startswith(r, pat * "/")
    end
    buf = IOBuffer()
    write(buf, '^')
    i = firstindex(pat)
    n = lastindex(pat)
    while i <= n
        c = pat[i]
        if c == '*'
            next_i = nextind(pat, i)
            if next_i <= n && pat[next_i] == '*'
                after = nextind(pat, next_i)
                if after <= n && pat[after] == '/'
                    write(buf, "(?:.*/)?")
                    i = nextind(pat, after)
                else
                    write(buf, ".*")
                    i = after
                end
            else
                write(buf, "[^/]*")
                i = next_i
            end
        elseif c == '?'
            write(buf, "[^/]")
            i = nextind(pat, i)
        else
            if c in ('.', '+', '(', ')', '[', ']', '{', '}', '^', '$', '|', '\\')
                write(buf, '\\')
            end
            write(buf, c)
            i = nextind(pat, i)
        end
    end
    write(buf, '$')
    return occursin(Regex(String(take!(buf))), r)
end

"Whether directory entry `name` is skipped by Quarto's default project walk."
function is_ignored_project_dir(
    name::AbstractString,
    rel::AbstractString,
    output_dir::Union{Nothing, AbstractString},
)::Bool
    (startswith(name, ".") || startswith(name, "_") || endswith(name, "_files")) && return true
    if output_dir !== nothing
        out_norm = rstrip(replace(normpath(output_dir), '\\' => '/'), '/')
        rel_norm = rstrip(replace(normpath(rel), '\\' => '/'), '/')
        (rel_norm == out_norm || startswith(rel_norm, out_norm * "/")) && return true
    end
    return false
end

"Collect `.qmd` files (and `_metadata.yml` files) under `project_dir`, skipping ignored dirs."
function walk_quarto_project(
    project_dir::AbstractString,
    output_dir::Union{Nothing, AbstractString},
)
    qmds = String[]
    metadatas = String[]
    root = normpath(abspath(project_dir))
    function visit(dir::AbstractString)
        mcfg = find_metadata_config(dir)
        mcfg !== nothing && push!(metadatas, mcfg)
        for name in sort!(readdir(dir))
            full = normpath(joinpath(dir, name))
            rel = replace(relpath(full, root), '\\' => '/')
            if isdir(full)
                is_ignored_project_dir(name, rel, output_dir) && continue
                visit(full)
            elseif isfile(full)
                (startswith(name, ".") || startswith(name, "_")) && continue
                endswith(lowercase(name), ".qmd") && push!(qmds, full)
            end
        end
    end
    visit(root)
    return qmds, metadatas
end

"Extract `.qmd` chapter/appendix paths from a Quarto book's `chapters` / `appendices` YAML."
function collect_book_qmds!(
    out::Vector{String},
    val,
    project_dir::AbstractString,
)
    if val isa AbstractString
        p = normpath(joinpath(project_dir, strip(String(val))))
        endswith(lowercase(p), ".qmd") && isfile(p) && push!(out, p)
    elseif val isa AbstractVector
        for item in val
            collect_book_qmds!(out, item, project_dir)
        end
    elseif val isa AbstractDict
        for key in ("part", "chapters", "appendices", "href", "file")
            haskey(val, key) && collect_book_qmds!(out, val[key], project_dir)
        end
    end
    return out
end

"Select the renderable `.qmd` documents of a Quarto project according to `book` / `project.render`."
function select_project_docs(
    project_dir::AbstractString,
    merged::OrderedYAMLMap,
    candidates::Vector{String},
)::Vector{String}
    root = normpath(abspath(project_dir))
    if quarto_project_type(merged) == "book"
        book = get(merged, "book", nothing)
        if book isa AbstractDict
            docs = String[]
            collect_book_qmds!(docs, get(book, "chapters", nothing), root)
            collect_book_qmds!(docs, get(book, "appendices", nothing), root)
            isempty(docs) || return unique!(docs)
        end
    end
    proj = get(merged, "project", nothing)
    render_spec = proj isa AbstractDict ? get(proj, "render", nothing) : nothing
    render_spec === nothing && return candidates
    patterns = String[]
    collect_yaml_strings!(patterns, render_spec)
    isempty(patterns) && return candidates
    positives = String[p for p in patterns if !startswith(strip(p), "!")]
    negatives = String[lstrip(strip(p), '!') for p in patterns if startswith(strip(p), "!")]

    selected = String[]
    if isempty(positives)
        append!(selected, candidates)
    else
        for pat in positives
            s = strip(pat)
            # Explicit direct `.qmd` path (even if underscore-prefixed)
            direct = normpath(joinpath(root, lstrip(s, '/')))
            if isfile(direct) && endswith(lowercase(direct), ".qmd")
                push!(selected, direct)
            end
            for f in candidates
                rel = replace(relpath(f, root), '\\' => '/')
                quarto_glob_match(s, rel) && push!(selected, f)
            end
        end
        unique!(selected)
    end
    if !isempty(negatives)
        filter!(selected) do f
            rel = replace(relpath(f, root), '\\' => '/')
            !any(pat -> quarto_glob_match(pat, rel), negatives)
        end
    end
    return selected
end

"""
    QuartoProjectConfig(project_dir, config_files, merged, project_type, output_dir, docs, doc_configs, assets)

Resolved configuration and discovered renderable documents of a Quarto project.
"""
struct QuartoProjectConfig
    project_dir::String
    config_files::Vector{String}
    merged::OrderedYAMLMap
    project_type::String
    output_dir::Union{Nothing, String}
    docs::Vector{String}
    doc_configs::Vector{QuartoDocConfig}
    assets::Vector{String}
end

"Load and resolve a Quarto project directory (`_quarto*.yml`, `_metadata.yml`, renderable `.qmd`s, and YAML-referenced filters/assets)."
function resolve_project_config(
    project_dir::AbstractString,
    quarto_args::Vector{String} = String[];
    env = ENV,
)::QuartoProjectConfig
    root = normpath(abspath(project_dir))
    cfg_path = find_quarto_config(root)
    cfg_path === nothing &&
        error("`$root` does not contain `_quarto.yml` or `_quarto.yaml`")
    proj_config_files = String[cfg_path]
    proj_layers = Tuple{OrderedYAMLMap, String}[
        (parse_yaml_map(read(cfg_path, String); file = cfg_path), root),
    ]
    for pcfg in profile_configs(root, quarto_args; env)
        push!(proj_config_files, pcfg)
        push!(proj_layers, (parse_yaml_map(read(pcfg, String); file = pcfg), root))
    end
    proj_merged = merge_quarto_yaml([m for (m, _) in proj_layers])
    proj_type = quarto_project_type(proj_merged)
    output_dir = quarto_output_dir(proj_merged, quarto_args)

    candidates, all_metadatas = walk_quarto_project(root, output_dir)
    docs = select_project_docs(root, proj_merged, candidates)
    meta_cache = Dict{String, OrderedYAMLMap}()
    for mpath in all_metadatas
        meta_cache[mpath] = parse_yaml_map(read(mpath, String); file = mpath)
    end

    proj_formats = quarto_formats(proj_merged, quarto_args)
    assets = String[]
    for (m, dir) in proj_layers
        append!(assets, yaml_referenced_files(m, dir; project_dir = root, formats = proj_formats))
    end
    for mpath in all_metadatas
        append!(assets, yaml_referenced_files(meta_cache[mpath], dirname(mpath); project_dir = root))
    end

    doc_configs = QuartoDocConfig[]
    for doc in docs
        chain = metadata_chain(doc, root)
        layers = copy(proj_layers)
        for mpath in chain
            m = get!(meta_cache, mpath) do
                parse_yaml_map(read(mpath, String); file = mpath)
            end
            push!(layers, (m, dirname(mpath)))
        end
        doc_yaml = front_matter_yaml(read(doc, String); file = doc)
        push!(layers, (doc_yaml, dirname(doc)))
        merged = merge_quarto_yaml([m for (m, _) in layers])
        formats = quarto_formats(merged, quarto_args)
        doc_out_dir = quarto_output_dir(merged, quarto_args)
        doc_assets = String[]
        for (m, dir) in layers
            append!(doc_assets, yaml_referenced_files(m, dir; project_dir = root, formats))
        end
        unique!(doc_assets)
        append!(assets, doc_assets)
        push!(
            doc_configs,
            QuartoDocConfig(root, vcat(proj_config_files, chain), merged, formats, doc_out_dir, doc_assets),
        )
    end
    config_files = unique!(vcat(proj_config_files, all_metadatas))
    unique!(assets)
    return QuartoProjectConfig(
        root,
        config_files,
        proj_merged,
        proj_type,
        output_dir,
        docs,
        doc_configs,
        assets,
    )
end

const FORMAT_EXTENSIONS = Dict(
    "html" => "html",
    "revealjs" => "html",
    "dashboard" => "html",
    "pdf" => "pdf",
    "typst" => "pdf",
    "beamer" => "pdf",
    "docx" => "docx",
    "odt" => "odt",
    "pptx" => "pptx",
    "epub" => "epub",
    "rtf" => "rtf",
    "ipynb" => "ipynb",
    "latex" => "tex",
    "gfm" => "md",
    "commonmark" => "md",
    "markdown" => "md",
    "md" => "md",
    "hugo-md" => "md",
    "docusaurus-md" => "md",
    "asciidoc" => "adoc",
    "rst" => "rst",
    "jats" => "xml",
)

"""
    format_extension(format)

The output file extension of a Quarto format: `markdown+emoji` is `markdown`,
and an extension format such as `acm-pdf` is its base format `pdf`. `nothing`
for an unknown format.
"""
function format_extension(format::AbstractString)
    base = first(split(format, '+'))
    for candidate in (base, first(split(base, '-')), last(split(base, '-')))
        haskey(FORMAT_EXTENSIONS, candidate) && return FORMAT_EXTENSIONS[candidate]
    end
    return nothing
end

"The formats chosen with `--to`/`-t` in `args`, or `nothing`."
function requested_formats(args::Vector{String})
    for (i, a) in enumerate(args)
        value = startswith(a, "--to=") ?
            a[6:end] :
            (a in ("--to", "-t") && i < length(args)) ? args[i + 1] : nothing
        (value === nothing || value == "all") && continue
        return String.(split(value, ','))
    end
    return nothing
end

## Report targets

"Common supertype of Quarto document ([`QuartoReport`](@ref)) and project renderers."
abstract type AbstractQuartoTarget end

# A Quarto target reads the store itself (see `passes_values`).
passes_values(::AbstractQuartoTarget) = false

# Reads of other pipelines' targets, tracked like imports (see imports.jl).
report_imports(r::AbstractQuartoTarget) = r.imports
import_fields(r::AbstractQuartoTarget, root::AbstractString) = isempty(r.imports) ?
    (;) :
    (; import_hashes = import_hashes(r.imports, root))

portable(r::AbstractQuartoTarget, path::AbstractString) = replace(
    relpath(path, r.base),
    '\\' => '/',
)

"""
    QuartoReport

The function of a [`quarto_target`](@ref) target. Called during a build, it renders
its document with the `quarto` CLI and returns the output files followed by the
source files (the document, the files it includes, any enclosing `_quarto.yml` /
`_metadata.yml` and YAML-referenced filters/assets, and `extra_files`), all of
which the file target then tracks by content. Paths are absolute; `base` is the
directory relative paths were given from. `runner(args, dir)` runs Quarto with
the command-line arguments `args` in `dir` (`nothing`: the `quarto` CLI).
"""
struct QuartoReport <: AbstractQuartoTarget
    path::String
    base::String
    project_dir::Union{Nothing, String}
    config_files::Vector{String}
    assets::Vector{String}
    extra_files::Vector{String}
    output::Vector{String}
    params::Vector{String}
    quarto_args::Vector{String}
    quarto::String
    restart::Bool
    quiet::Bool
    runner::Any
    imports::Vector{Tuple{Symbol, Symbol}} # (pipeline, name): reads of other pipelines
end

# What goes into a report's command hash: its options, with paths relative to
# `base` so that a moved project does not rebuild, and without the machine's
# Quarto location, the runner or `quiet`, which do not change the output.
# (Imports and project/config files only when present, so standalone reports
# keep their hashes and adding/removing a `_quarto.yml`, `_metadata.yml`, or
# filter triggers a rebuild.)
function closure_captures(r::QuartoReport)
    captured = (
        path = portable(r, r.path),
        extra_files = [portable(r, f) for f in r.extra_files],
        output = [portable(r, f) for f in r.output],
        params = r.params,
        quarto_args = r.quarto_args,
        restart = r.restart,
    )
    if r.project_dir !== nothing || !isempty(r.config_files) || !isempty(r.assets)
        captured = merge(
            captured,
            (
                project_dir = r.project_dir === nothing ? nothing : portable(r, r.project_dir),
                config_files = sort!([portable(r, f) for f in r.config_files]),
                assets = sort!([portable(r, f) for f in r.assets]),
            ),
        )
    end
    isempty(r.imports) && return captured
    return merge(captured, (; imports = sort(r.imports)))
end

"Output path stem (without extension) for `path`, placing it under `output_dir` when set."
function doc_output_stem(
    path::AbstractString,
    project_dir::Union{Nothing, AbstractString},
    output_dir::Union{Nothing, AbstractString},
)::String
    output_dir === nothing && return splitext(path)[1]
    out_base = project_dir === nothing ? dirname(path) : project_dir
    rel_stem = splitext(relpath(path, out_base))[1]
    return normpath(joinpath(out_base, output_dir, rel_stem))
end

function expected_doc_outputs(path::AbstractString, cfg::QuartoDocConfig)::Vector{String}
    quarto_has_output_file(cfg.merged, cfg.formats) &&
        error(
            "`$path` sets `output-file`, so pass the files it writes to quarto_target as `output`",
        )
    stem = doc_output_stem(path, cfg.project_dir, cfg.output_dir)
    return unique([stem * "." * quarto_format_extension(cfg.merged, f) for f in cfg.formats])
end

"""
    expected_outputs(r::QuartoReport[, cfg])

The files rendering `r` writes: `output` when given, else the document's stem
(placed under `project.output-dir` / `--output-dir` if configured) with the
extension of each format chosen by `--to` in `quarto_args` or resolved from
`_quarto.yml`, `_metadata.yml`, and the document's front matter (`html` by
default).
"""
function expected_outputs(
    r::QuartoReport,
    cfg::QuartoDocConfig = resolve_doc_config(r.path, r.quarto_args; stop_at = r.base),
)
    isempty(r.output) || return r.output
    return expected_doc_outputs(r.path, cfg)
end

function output_extension(format::AbstractString)
    ext = format_extension(format)
    ext === nothing &&
        error(
            "cannot tell which file Quarto format `$format` writes; pass the files as `output`",
        )
    return ext
end

yaml_single_quote(s::AbstractString) = "'" * replace(String(s), "'" => "''") * "'"

"""
    with_quarto_metadata_file(f, store; freeze_override = false)

Create a temporary Quarto `--metadata-file` passing `targets-store` and
`targets-rendering` both at top level and under `julia:` (which every version
of `QuartoNotebookRunner.jl`, including `<= 0.18.4`, forwards into
`QuartoNotebookWorker.notebook_options()`), plus `execute: { freeze: false }`
when `freeze_override` is set. Passes the file path to `f` and removes it when
`f` returns.
"""
function with_quarto_metadata_file(f, store::AbstractString; freeze_override::Bool = false)
    return mktempdir() do tmpdir
        path = joinpath(tmpdir, "archer-metadata.yml")
        quoted = yaml_single_quote(store)
        io = IOBuffer()
        println(io, "targets-store: ", quoted)
        println(io, "targets-rendering: true")
        println(io, "julia:")
        println(io, "  targets-store: ", quoted)
        println(io, "  targets-rendering: true")
        if freeze_override
            println(io, "execute:")
            println(io, "  freeze: false")
        end
        write(path, take!(io))
        return f(path)
    end
end

"The command-line arguments that render `r` into `store`'s build."
function quarto_cli_args(
    r::QuartoReport,
    store::AbstractString;
    freeze_override::Bool = false,
    metadata_file::Union{Nothing, AbstractString} = nothing,
)
    target_arg = r.project_dir === nothing ? r.path : relpath(r.path, r.project_dir)
    args = ["render", target_arg]
    r.restart && push!(args, "--execute-daemon-restart")
    push!(args, "--cache-refresh")
    append!(args, ["-M", "targets-store:" * store, "-M", "targets-rendering:true"])
    freeze_override && append!(args, ["-M", "freeze:false"])
    metadata_file === nothing || append!(args, ["--metadata-file", String(metadata_file)])
    foreach(p -> append!(args, ["-P", p]), r.params)
    return append!(args, r.quarto_args)
end

"""
    run_quarto(quarto, args, dir; echo = devnull)

Run the executable `quarto` with `args` in `dir`, copying its output (stdout
and stderr) to `echo` line by line as it arrives. A failure's error ends with
that output.
"""
function run_quarto(
    quarto::AbstractString,
    args::Vector{String},
    dir::AbstractString;
    echo::Union{IO, Function} = devnull,
)
    exe = Sys.which(quarto)
    exe === nothing &&
        error(
            "cannot find the Quarto CLI `$quarto`; install it from https://quarto.org or " *
                "pass its path as `quarto = ...`",
        )
    output = IOBuffer()
    pipe = Pipe()
    process = run(
        pipeline(Cmd(`$exe $args`; dir); stdout = pipe, stderr = pipe);
        wait = false,
    )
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
        kill(process) # interrupted: do not leave Quarto running
        rethrow()
    end
    success(process) || error("quarto render failed:\n" * last(String(take!(output)), 8000))
    return nothing
end

# Where a render's output goes: silent when quiet or running concurrently; routed
# above the live footer when a LiveDisplay is active; otherwise `stdout`.
function quarto_echo(r::AbstractQuartoTarget)
    (r.quiet || BUILD_JOBS[] > 1) && return devnull
    d = LIVE_DISPLAY[]
    d === nothing && return stdout
    return line -> show_line(d, line)
end

function (r::QuartoReport)(_...)
    place = RUNNING_PLACE[]
    store = place === nothing ? abspath(default_store_path()) : abspath(place.store)
    root = place === nothing ? project_root() : place.root
    cfg = resolve_doc_config(r.path, r.quarto_args; stop_at = r.base)
    sources = unique!(vcat(
        quarto_sources(r.path; project_dir = cfg.project_dir),
        cfg.config_files,
        cfg.assets,
        r.extra_files,
    ))
    missing_extra = filter(!ispath, r.extra_files)
    isempty(missing_extra) ||
        error("extra files of the report do not exist: $(join(missing_extra, ", "))")
    before = map(path_hash, sources)
    outputs = copy(expected_outputs(r, cfg))
    freeze = quarto_freeze_enabled(cfg.merged)
    run_dir = something(r.project_dir, root)
    with_quarto_metadata_file(store; freeze_override = freeze) do metadata_file
        args = quarto_cli_args(r, store; freeze_override = freeze, metadata_file)
        if r.runner === nothing
            run_quarto(r.quarto, args, run_dir; echo = quarto_echo(r))
        else
            r.runner(args, run_dir)
        end
    end
    map(path_hash, sources) == before ||
        error("`$(r.path)` or a file it uses changed while it was rendered; build again")
    absent = filter(!ispath, outputs)
    isempty(absent) ||
        error(
            "Quarto did not write $(join(absent, ", ")); pass the files the document " *
                "writes as `output`",
        )
    support = doc_output_stem(r.path, cfg.project_dir, cfg.output_dir) * "_files"
    isempty(r.output) && isdir(support) && push!(outputs, support)
    return vcat(outputs, sources)
end

"The directory relative paths in a pipeline script are taken from: the script's."
function script_dir()
    path = Base.source_path(nothing)
    return path === nothing ? project_root() : dirname(path)
end

"A target name from a document's file name: `reports/summary.qmd` is `:summary`."
function report_name(path::AbstractString)
    stem = splitext(basename(path))[1]
    Base.isidentifier(stem) ||
        throw(ArgumentError(
            "cannot name a target after `$path`; give a name, e.g. quarto_target(:report, \"$path\")",
        ))
    return Symbol(stem)
end

"""
    param_args(name, params)

The `key:value` arguments of Quarto's `-P` for the parameters of report `name`,
sorted by key. Values are numbers, booleans, strings or symbols; strings are
quoted so that Quarto reads them as strings.
"""
param_args(name::Symbol, params) = sort!(
    String[string(k, ":", param_value(name, k, v)) for (k, v) in pairs(params)]
)

function param_value(name::Symbol, key, value)
    Base.isidentifier(string(key)) ||
        throw(ArgumentError("report `$name`: parameter `$key` is not a valid Julia name"))
    value isa Bool && return string(value)
    (value isa Integer || (value isa AbstractFloat && isfinite(value))) && return string(
        value,
    )
    value isa Union{AbstractString, Symbol} && return "\"" *
        escape_string(string(value), '"') *
        "\""
    throw(ArgumentError(
        "report `$name`: parameter `$key` must be a number, boolean, string or symbol, " *
            "got `$(repr(value))`",
    ))
end

as_paths(base, paths::AbstractString) = as_paths(base, [paths])
# (`String` throughout: a loaded URIs.jl adds `joinpath` methods for URIs)
as_paths(base, paths) = String[normpath(joinpath(String(base), String(p))) for p in paths]

"""
    quarto_target([name,] path; deps = [], extra_files = [], output = nothing,
               params = (;), quarto_args = [], quarto = "quarto", restart = true,
               quiet = true, kwargs...)

A target that renders the Quarto document `path` (a `.qmd` file) with the
`quarto` CLI. `name` defaults to the file's stem (`reports/summary.qmd` is
`:summary`). Relative paths are relative to the directory of the pipeline
script (`_targets.jl`).

Its dependencies are the targets the document's executable Julia cells (and
inline Julia code, the documents it includes with Quarto's `include` shortcode,
and the Julia files its code loads with `include("file.jl")`, `includet` or
`include(joinpath(@__DIR__, ...))`, recursively) read with `read_target(:name)`
or `@load_targets name`, found without running anything, plus `deps`. Cells
marked `#| eval: false` are skipped. Reads whose name, and includes whose path,
is not a literal give a warning: list those in `deps` and `extra_files`. The
values are not passed in: the document reads them from the store, which is the
one `make_targets` is building (see [`read_target`](@ref)).

It is a file target whose files are the outputs followed by the document, the
files it includes (documents and Julia files), any enclosing `_quarto.yml`,
active `_quarto-<profile>.yml`, and `_metadata.yml` configs, YAML-referenced
standalone Lua `filters:` and local assets (`.scss` themes, `css`,
`bibliography`, `csl`, templates, `include-*`), and `extra_files`. So it is
rebuilt when any of them changes in content (not when the files are only
touched), when a config file is added or removed, when an output is deleted, or
when a target it reads changes. Code the document loads from packages
(`using MyAnalysis`) is not tracked; code in the Julia files it includes is, by
their text.

The outputs are `output` when given, else the document's stem (placed under
`project.output-dir` / `--output-dir` when configured) with the extension of
each format resolved from `--to` in `quarto_args`, the document's front matter,
`_metadata.yml`, or `_quarto.yml` (`html` by default), plus the `<stem>_files`
directory if Quarto writes one. To render an entire Quarto project as one
target, see [`quarto_project`](@ref). `params` (a `NamedTuple` or `Dict` of numbers, booleans, strings
and symbols) sets the document's parameters (`quarto render -P key:value`),
which it declares with defaults under `params:` in its front matter; changing
one rebuilds the report. Each render restarts Quarto's Julia worker for the document, so
edited code is never stale (`restart = false` keeps it, which is faster),
and refreshes Quarto's cache. `quiet = false` prints Quarto's output in the
REPL while it renders, but only when the build runs one job at a time (`jobs = 1`,
the default): with more jobs the output of concurrent renders would interleave, so
it stays quiet without editing the pipeline. By default the output is shown only
if the render fails. Neither
changes when the report rebuilds. `quarto` is the Quarto executable. Other keyword
arguments go to [`target`](@ref) (`cue`, `error`, `retries`, ...).
"""
function quarto_target(
    name::Symbol,
    path::AbstractString;
    deps = Symbol[],
    extra_files = String[],
    output = nothing,
    params = (;),
    quarto_args = String[],
    quarto::AbstractString = "quarto",
    restart::Bool = true,
    quiet::Bool = true,
    render = nothing,
    seed = nothing,
    kwargs...,
)
    for k in (:format, :pattern, :source)
        haskey(kwargs, k) &&
            throw(ArgumentError("quarto_target `$name`: `$k` cannot be set for a report"))
    end
    base = script_dir()
    file = only(as_paths(base, path))
    endswith(lowercase(file), ".qmd") ||
        throw(ArgumentError("quarto_target `$name`: `$path` is not a `.qmd` file"))
    isfile(file) || throw(ArgumentError("quarto_target `$name`: `$file` does not exist"))
    cli_args = collect(String, quarto_args)
    cfg = resolve_doc_config(file, cli_args; stop_at = base)
    imports = Tuple{Symbol, Symbol}[]
    reads, dynamic = quarto_reads(file; imports, project_dir = cfg.project_dir)
    report = QuartoReport(
        file,
        base,
        cfg.project_dir,
        cfg.config_files,
        cfg.assets,
        as_paths(base, extra_files),
        output === nothing ? String[] : as_paths(base, output),
        param_args(name, params),
        cli_args,
        String(quarto),
        restart,
        quiet,
        render,
        imports,
    )
    expected_outputs(report, cfg) # report problems when the pipeline is built
    isempty(dynamic) ||
        @warn "report `$name` reads targets or includes files whose names are not " *
            "literals, so they are not tracked; list them in `deps` or `extra_files`" calls = dynamic
    return target(
        name,
        report;
        deps = unique!(vcat(reads, collect(Symbol, deps))),
        format = :file,
        source = :(quarto_target(1)),
        seed,
        kwargs...,
    )
end
quarto_target(path::AbstractString; kwargs...) = quarto_target(report_name(path), path; kwargs...)

## Quarto projects

"""
    QuartoProject

The function of a [`quarto_project`](@ref) target. Called during a build, it
renders the Quarto project directory with `quarto render` and returns its
output directory (or rendered files for an in-place project) followed by all
tracked source files (renderable `.qmd` documents, their recursive includes,
`_quarto*.yml`, `_metadata.yml`, YAML-referenced Lua filters and local assets,
and `extra_files`).
"""
struct QuartoProject <: AbstractQuartoTarget
    project_dir::String
    base::String
    docs::Vector{String}
    config_files::Vector{String}
    assets::Vector{String}
    extra_files::Vector{String}
    output::Vector{String}
    params::Vector{String}
    quarto_args::Vector{String}
    quarto::String
    restart::Bool
    quiet::Bool
    runner::Any
    imports::Vector{Tuple{Symbol, Symbol}}
end

function closure_captures(r::QuartoProject)
    captured = (
        project_dir = portable(r, r.project_dir),
        docs = sort!([portable(r, f) for f in r.docs]),
        config_files = sort!([portable(r, f) for f in r.config_files]),
        assets = sort!([portable(r, f) for f in r.assets]),
        extra_files = [portable(r, f) for f in r.extra_files],
        output = [portable(r, f) for f in r.output],
        params = r.params,
        quarto_args = r.quarto_args,
        restart = r.restart,
    )
    isempty(r.imports) && return captured
    return merge(captured, (; imports = sort(r.imports)))
end

"""
    expected_outputs(r::QuartoProject[, pcfg])

The outputs rendering project `r` writes: `output` when given, else the project's
`output-dir` (including defaults `_site`, `_book`, `_manuscript`), else the
per-document outputs of every renderable `.qmd` in the project.
"""
function expected_outputs(
    r::QuartoProject,
    pcfg::QuartoProjectConfig = resolve_project_config(r.project_dir, r.quarto_args),
)
    isempty(r.output) || return r.output
    if pcfg.output_dir !== nothing
        return [normpath(joinpath(r.project_dir, pcfg.output_dir))]
    end
    isempty(pcfg.docs) &&
        error(
            "Quarto project `$(r.project_dir)` has no `output-dir` and no `.qmd` " *
                "documents; pass the files it writes to quarto_project as `output`",
        )
    outputs = String[]
    for (doc, dcfg) in zip(pcfg.docs, pcfg.doc_configs)
        append!(outputs, expected_doc_outputs(doc, dcfg))
    end
    return unique!(outputs)
end

"The command-line arguments that render project `r` into `store`'s build."
function quarto_cli_args(
    r::QuartoProject,
    store::AbstractString;
    freeze_override::Bool = false,
    metadata_file::Union{Nothing, AbstractString} = nothing,
)
    args = ["render"]
    r.restart && push!(args, "--execute-daemon-restart")
    push!(args, "--cache-refresh")
    append!(args, ["-M", "targets-store:" * store, "-M", "targets-rendering:true"])
    freeze_override && append!(args, ["-M", "freeze:false"])
    metadata_file === nothing || append!(args, ["--metadata-file", String(metadata_file)])
    foreach(p -> append!(args, ["-P", p]), r.params)
    return append!(args, r.quarto_args)
end

function (r::QuartoProject)(_...)
    place = RUNNING_PLACE[]
    store = place === nothing ? abspath(default_store_path()) : abspath(place.store)
    pcfg = resolve_project_config(r.project_dir, r.quarto_args)
    sources = String[]
    code_cache = Dict{String, Vector{String}}()
    for doc in pcfg.docs
        quarto_sources(doc, sources; project_dir = r.project_dir, code_cache)
    end
    append!(sources, pcfg.config_files)
    append!(sources, pcfg.assets)
    append!(sources, r.extra_files)
    unique!(sources)
    missing_extra = filter(!ispath, r.extra_files)
    isempty(missing_extra) ||
        error("extra files of the project do not exist: $(join(missing_extra, ", "))")
    before = map(path_hash, sources)
    outputs = copy(expected_outputs(r, pcfg))
    freeze = quarto_freeze_enabled(pcfg.merged) ||
        any(dcfg -> quarto_freeze_enabled(dcfg.merged), pcfg.doc_configs)
    with_quarto_metadata_file(store; freeze_override = freeze) do metadata_file
        args = quarto_cli_args(r, store; freeze_override = freeze, metadata_file)
        if r.runner === nothing
            run_quarto(r.quarto, args, r.project_dir; echo = quarto_echo(r))
        else
            r.runner(args, r.project_dir)
        end
    end
    map(path_hash, sources) == before ||
        error("`$(r.project_dir)` or a file it uses changed while it was rendered; build again")
    absent = filter(!ispath, outputs)
    isempty(absent) ||
        error(
            "Quarto did not write $(join(absent, ", ")); pass the files the project " *
                "writes as `output`",
        )
    if isempty(r.output) && pcfg.output_dir === nothing
        for doc in pcfg.docs
            support = splitext(doc)[1] * "_files"
            isdir(support) && push!(outputs, support)
        end
        unique!(outputs)
    end
    return vcat(outputs, sources)
end

"A target name from a Quarto project directory (or its `_quarto.yml`): `docs/` is `:docs`."
function project_name(path::AbstractString)
    cleaned = rstrip(String(path), ['/', '\\'])
    base = basename(cleaned)
    if lowercase(base) in QUARTO_CONFIG_NAMES
        cleaned = rstrip(dirname(cleaned), ['/', '\\'])
        base = basename(cleaned)
    end
    Base.isidentifier(base) ||
        throw(ArgumentError(
            "cannot name a target after `$path`; give a name, e.g. quarto_project(:site, \"$path\")",
        ))
    return Symbol(base)
end

function resolve_project_dir(name::Symbol, base::AbstractString, path::AbstractString)::String
    full = only(as_paths(base, path))
    if isfile(full)
        lowercase(basename(full)) in QUARTO_CONFIG_NAMES ||
            throw(ArgumentError(
                "quarto_project `$name`: `$path` is not a Quarto project directory or `_quarto.yml` file",
            ))
        return dirname(full)
    end
    isdir(full) || throw(ArgumentError("quarto_project `$name`: `$full` does not exist"))
    find_quarto_config(full) === nothing &&
        throw(ArgumentError(
            "quarto_project `$name`: `$full` does not contain `_quarto.yml` or `_quarto.yaml`",
        ))
    return full
end

"""
    quarto_project([name,] path; deps = [], extra_files = [], output = nothing,
                   params = (;), quarto_args = [], quarto = "quarto", restart = true,
                   quiet = true, kwargs...)

A target that renders a Quarto project directory `path` (containing `_quarto.yml`
or `_quarto.yaml`, or the path to `_quarto.yml` itself) with `quarto render`.
`name` defaults to the directory's name (`docs/` is `:docs`; pass a name
explicitly for `"."`). Relative paths are relative to the directory of the
pipeline script (`_targets.jl`).

Its dependencies are the union of targets read with `read_target(:name)` or
`@load_targets name` across every renderable `.qmd` document in the project (and
their recursive `{{< include >}}` documents and included `.jl` files), found
without running Quarto, plus `deps`. Renderable documents follow `book.chapters`
/ `book.appendices` for books and `project.render` globs/exclusions otherwise,
skipping `_`/`·`-prefixed entries, `*_files`, and `output-dir`.

It is a file target whose files are the project outputs followed by all tracked
source files: the renderable `.qmd` documents, their included documents and Julia
files, `_quarto.yml`, active `_quarto-<profile>.yml`, `_metadata.yml`,
YAML-referenced standalone Lua filters and local assets (`.scss` themes, `css`,
`bibliography`, `csl`, templates, includes, `pre-render`/`post-render` scripts),
and `extra_files`. Adding or removing a `.qmd`, `_metadata.yml`, or filter
rebuilds the project automatically.

The outputs are `output` when given, else the project's `output-dir` (including
Quarto's defaults `_site` for websites, `_book` for books, and `_manuscript` for
manuscripts), else the per-document outputs of every renderable `.qmd` in an
in-place `default` project. Other options behave as in [`quarto_target`](@ref).
"""
function quarto_project(
    name::Symbol,
    path::AbstractString;
    deps = Symbol[],
    extra_files = String[],
    output = nothing,
    params = (;),
    quarto_args = String[],
    quarto::AbstractString = "quarto",
    restart::Bool = true,
    quiet::Bool = true,
    render = nothing,
    seed = nothing,
    kwargs...,
)
    for k in (:format, :pattern, :source)
        haskey(kwargs, k) &&
            throw(ArgumentError("quarto_project `$name`: `$k` cannot be set for a project"))
    end
    base = script_dir()
    project_dir = resolve_project_dir(name, base, path)
    cli_args = collect(String, quarto_args)
    pcfg = resolve_project_config(project_dir, cli_args)
    reads = Symbol[]
    dynamic = String[]
    imports = Tuple{Symbol, Symbol}[]
    code_cache = Dict{String, Vector{String}}()
    for doc in pcfg.docs
        doc_reads, doc_dyn = quarto_reads(doc; imports, project_dir, code_cache)
        append!(reads, doc_reads)
        append!(dynamic, doc_dyn)
    end
    unique!(reads)
    unique!(dynamic)
    unique!(imports)
    project = QuartoProject(
        project_dir,
        base,
        pcfg.docs,
        pcfg.config_files,
        pcfg.assets,
        as_paths(base, extra_files),
        output === nothing ? String[] : as_paths(base, output),
        param_args(name, params),
        cli_args,
        String(quarto),
        restart,
        quiet,
        render,
        imports,
    )
    expected_outputs(project, pcfg) # report problems when the pipeline is built
    isempty(dynamic) ||
        @warn "project `$name` reads targets or includes files whose names are not " *
            "literals, so they are not tracked; list them in `deps` or `extra_files`" calls = dynamic
    return target(
        name,
        project;
        deps = unique!(vcat(reads, collect(Symbol, deps))),
        format = :file,
        source = :(quarto_project(1)),
        seed,
        kwargs...,
    )
end
quarto_project(path::AbstractString; kwargs...) = quarto_project(project_name(path), path; kwargs...)

"Reject Quarto targets that render the same document/project or would overwrite each other's outputs."
function check_reports(targets)
    seen_docs = Dict{String, Symbol}()
    seen_projects = Dict{String, Symbol}()
    seen_outputs = Dict{String, Symbol}()
    for t in targets
        f = t.f
        if f isa QuartoReport
            other = get(seen_docs, f.path, nothing)
            other === nothing ||
                throw(PipelineError(
                    "targets `$other` and `$(t.name)` both render `$(f.path)`; a document can " *
                        "only be rendered by one target",
                ))
            seen_docs[f.path] = t.name
        elseif f isa QuartoProject
            other = get(seen_projects, f.project_dir, nothing)
            other === nothing ||
                throw(PipelineError(
                    "targets `$other` and `$(t.name)` both render project `$(f.project_dir)`; " *
                        "a Quarto project can only be rendered by one target",
                ))
            seen_projects[f.project_dir] = t.name
        else
            continue
        end
    end
    # Reject combining a whole-project target with a document or nested project inside it
    for (pdir, pname) in seen_projects
        for (dpath, dname) in seen_docs
            is_within_dir(dpath, pdir) &&
                throw(PipelineError(
                    "target `$dname` renders `$dpath`, which is inside Quarto project `$pname` " *
                        "(`$pdir`); render either the whole project or individual documents, not both",
                ))
        end
        for (other_dir, other_name) in seen_projects
            pname === other_name && continue
            is_within_dir(other_dir, pdir) &&
                throw(PipelineError(
                    "Quarto project `$other_name` (`$other_dir`) is nested inside `$pname` (`$pdir`)",
                ))
        end
    end
    # Reject overlapping expected outputs
    for t in targets
        t.f isa AbstractQuartoTarget || continue
        for out in expected_outputs(t.f)
            norm_out = normpath(abspath(out))
            other = get(seen_outputs, norm_out, nothing)
            other === nothing ||
                throw(PipelineError(
                    "targets `$other` and `$(t.name)` both write `$norm_out`; " *
                        "each output can only be produced by one target",
                ))
            seen_outputs[norm_out] = t.name
        end
    end
end

## Inside a notebook

"""
    notebook_options()

The options of the Quarto notebook this code runs in, from the `julia`
engine's `QuartoNotebookWorker.notebook_options()`, or `nothing` outside a
notebook.
"""
function notebook_options()
    isdefined(Main, :QuartoNotebookWorker) || return nothing
    worker = getfield(Main, :QuartoNotebookWorker)
    (worker isa Module && isdefined(worker, :notebook_options)) || return nothing
    options = try
        Base.invokelatest(getfield(worker, :notebook_options))
    catch e
        e isa InterruptException && rethrow()
        return nothing
    end
    return options isa AbstractDict ? options : nothing
end

"The value of document metadata `key` in notebook `options` (`nothing` if unset)."
function notebook_value(options::AbstractDict, key::AbstractString)
    format = get(options, "format", nothing)
    metadata = format isa AbstractDict ? get(format, "metadata", nothing) : nothing
    if metadata isa AbstractDict
        haskey(metadata, key) && return metadata[key]
        julia = get(metadata, "julia", nothing)
        julia isa AbstractDict && haskey(julia, key) && return julia[key]
    end
    return get(options, key, nothing)
end
notebook_value(::Nothing, key::AbstractString) = nothing

"The directory of the notebook being run: its document's, or the working directory."
function notebook_dir()
    path = Base.source_path(nothing)
    (path !== nothing && endswith(lowercase(path), ".qmd")) && return dirname(path)
    return pwd()
end

"""
    notebook_store(options = notebook_options(), dir = nothing)

The store named by the notebook's `targets-store` metadata, relative to `dir`
(by default the notebook's directory):
the store of the `make_targets` rendering it (which passes an absolute path), else
the document's front matter. `nothing` outside a notebook or without one.
"""
function notebook_store(options = notebook_options(), dir = nothing)
    value = notebook_value(options, "targets-store")
    value isa AbstractString || return nothing
    expanded = String(expanduser(value))
    isabspath(expanded) && return normpath(expanded)
    base = if dir !== nothing
        String(dir)
    else
        ndir = notebook_dir()
        proj = get(ENV, "QUARTO_PROJECT_DIR", "")
        (!isempty(proj) && !ispath(joinpath(ndir, expanded)) && ispath(joinpath(proj, expanded))) ?
            proj : ndir
    end
    return normpath(joinpath(base, expanded))
end

"Whether the notebook is being rendered by `make_targets` (see [`quarto_target`](@ref))."
function rendered_by_make(options = notebook_options())
    val = notebook_value(options, "targets-rendering")
    return val === true || val == "true"
end

@testitem "quarto_text keeps executable Julia cells, inline code and prose" begin
    using Archer: quarto_text
    doc = """
    ---
    title: x
    ---
    Text with `{julia} read_target(:n)` inline.

    ```{julia}
    #| label: a
    x = read_target(:a)
    ```

    ```julia
    read_target(:not_executed)
    ```

    ````{julia}
    #| eval: false
    read_target(:skipped)
    ````

    ~~~{julia echo=false}
    ```
    y = 1
    ~~~

    ```{python}
    z = 2
    ```
    """
    parts = quarto_text(doc)
    @test parts.cells == ["#| label: a\nx = read_target(:a)", "```\ny = 1"]
    @test parts.inline == ["read_target(:n)"]
    @test any(contains("Text with"), parts.prose)
    @test !any(contains("not_executed"), parts.prose)
end

@testitem "property: quarto_text finds exactly the cells, inline code and prose written" setup = [
    Properties,
] begin
    using Archer: quarto_text, quarto_includes

    # Prose: plain text, inline Julia and include shortcodes, none starting a fence.
    text(chars, n) = Data.Text(Data.SampledFrom(collect(chars)); max_len = n)
    none = String[]
    segment = Data.OneOf(
        map(s -> (text = s, inline = none, includes = none), text("ab (),.:", 6)),
        map(
            (h, t) -> (text = "`{julia} $h$t`", inline = [strip("$h$t")], includes = none),
            Data.SampledFrom(['a', 'x']),
            text("ab (:)", 5),
        ),
        map(
            (name, quote_) -> (
                text = "{{< include $quote_$name.qmd$quote_ >}}",
                inline = none,
                includes = ["$name.qmd"],
            ),
            map(s -> "f" * s, text("ab_", 3)),
            Data.SampledFrom(["", "\"", "'"]),
        ),
    )
    prose = map(Data.Vectors(segment; max_size = 3)) do segments
        return (
            lines = [join((s.text for s in segments), " ")],
            cells = none,
            inline = reduce(vcat, (s.inline for s in segments); init = none),
            includes = reduce(vcat, (s.includes for s in segments); init = none),
            prose = [join((s.text for s in segments), " ")],
        )
    end

    # A fenced block. Its body holds code, `#| eval: false` lines and fence-like
    # lines that do not close it: shorter, of the other character, or with an
    # info string. It is a cell if its info string makes it executable Julia.
    infos = [
        ("{julia}", true),
        ("{julia echo=false}", true),
        ("{julia, label}", true),
        ("julia", false),
        ("{python}", false),
        ("", false),
        ("{julialike}", false),
    ]
    body_line = Data.OneOf(
        map(s -> (_, _) -> "x" * s, text("ab =(1)", 6)),
        map(s -> (_, _) -> s, Data.SampledFrom(["#| eval: false", "  #|eval :false "])),
        Data.Just((c, n) -> c^(n - 1)),
        Data.Just((c, n) -> (c == '`' ? '~' : '`')^n),
        Data.Just((c, n) -> c^n * "{julia}"),
    )
    block = @composed (
        char = Data.SampledFrom(['`', '~']),
        len = Data.Integers(3, 5),
        indent = Data.Integers(0, 3),
        info = Data.SampledFrom(infos),
        body = Data.Vectors(body_line; max_size = 4),
        longer = Data.Integers(0, 2),
        trailing = Data.Integers(0, 2),
    ) -> begin
        lines = [render(char, len) for render in body]
        executable = last(info) && !any(l -> occursin("eval", l), lines)
        (
            lines = [
                " "^indent * char^len * first(info)
                lines
                " "^indent * char^(len + longer) * " "^trailing
            ],
            cells = executable ? [join(lines, '\n')] : none,
            inline = none,
            includes = none,
            prose = none,
        )
    end

    report = @check config = check_config(;
        max_examples = 500,
    ) rng = property_rng() function quarto_parts_are_found(parts = Data.Vectors(
        Data.OneOf(prose, block);
        max_size = 6,
    ))
        doc = join(reduce(vcat, (p.lines for p in parts); init = String[]), '\n')
        expected(field) = reduce(vcat, (getfield(p, field) for p in parts); init = String[])
        found = quarto_text(doc)
        isempty(parts) && return found.prose == [""]
        return found.cells == expected(:cells) &&
            found.inline == expected(:inline) &&
            found.prose == expected(:prose) &&
            quarto_includes(found.prose) == expected(:includes)
    end
    @test check_result(report).holds
end

@testitem "quarto_sources resolves document includes from the top document" begin
    using Archer: quarto_sources
    mktempdir() do dir
        mkpath(joinpath(dir, "parts"))
        mkpath(joinpath(dir, "code"))
        write(
            joinpath(dir, "report.qmd"),
            "A\n{{< include parts/_a.qmd >}}\n{{< include \"parts/_a.qmd\" >}}\n",
        )
        write(
            joinpath(dir, "parts", "_a.qmd"),
            "B\n{{< include parts/_b.qmd >}}\n```\n{{< include _no.qmd >}}\n```\n" *
                "```{julia}\ninclude(\"code/x.jl\")\n```\n",
        )
        write(joinpath(dir, "parts", "_b.qmd"), "C\n{{< include report.qmd >}}\n")
        write(joinpath(dir, "code", "x.jl"), "include(\"y.jl\")\n")
        write(joinpath(dir, "code", "y.jl"), "y = 1\n")
        @test quarto_sources(joinpath(dir, "report.qmd")) ==
            normpath.([
                joinpath(dir, "report.qmd"),
                joinpath(dir, "parts", "_a.qmd"),
                joinpath(dir, "parts", "_b.qmd"),
                joinpath(dir, "code", "x.jl"),
                joinpath(dir, "code", "y.jl"),
            ])
        # Not resolved from the including document: Quarto does not do that.
        write(joinpath(dir, "parts", "_c.qmd"), "{{< include _b.qmd >}}\n")
        write(joinpath(dir, "nested.qmd"), "{{< include parts/_c.qmd >}}\n")
        @test_throws "includes `_b.qmd`" quarto_sources(joinpath(dir, "nested.qmd"))
        write(joinpath(dir, "bad.qmd"), "{{< include missing.qmd >}}\n")
        @test_throws "includes `missing.qmd`" quarto_sources(joinpath(dir, "bad.qmd"))
        @test_throws "does not exist" quarto_sources(joinpath(dir, "none.qmd"))
    end
end

@testitem "code_reads finds read_target and @load_targets names" begin
    using Archer: code_reads
    code = """
    using Archer
    a = read_target(:a)
    b = Archer.read_target(:b; store = "../_targets", on_outdated = :ignore)
    @load_targets c d
    Archer.@load_targets store = s e
    f(x) = read_target(:a) + x
    g = read_target(name)
    q = :(read_target(:quoted))
    """
    names, dynamic = code_reads(code)
    @test names == [:a, :b, :c, :d, :e]
    @test dynamic == ["read_target(name)"]
    @test code_reads("x = (") == (Symbol[], String[]) # unparsable code finds nothing
    # Deprecated names are still scanned during the deprecation window
    old_code = """
    a = tar_read(:a)
    b = Archer.tar_read(:b; pipeline = :prep)
    @tar_load c d
    @tar_load pipeline = :prep e
    """
    old_imports = Tuple{Symbol, Symbol}[]
    old_names, old_dyn = code_reads(old_code; imports = old_imports)
    @test old_names == [:a, :c, :d]
    @test old_dyn == String[]
    @test old_imports == [(:prep, :b), (:prep, :e)]
end

@testitem "quarto_reads covers cells, inline code and included files" begin
    using Archer: quarto_reads
    mktempdir() do dir
        write(
            joinpath(dir, "r.qmd"),
            """
        `{julia} read_target(:n)`
        ```{julia}
        @load_targets model
        ```
        {{< include _x.qmd >}}
        """,
        )
        write(joinpath(dir, "_x.qmd"), "```{julia}\nread_target(:extra)\nread_target(:n)\n```\n")
        @test quarto_reads(joinpath(dir, "r.qmd")) == ([:model, :n, :extra], String[])
    end
end

@testitem "front matter gives the output formats and their extensions" begin
    using Archer:
        front_matter,
        front_matter_formats,
        front_matter_value,
        format_extension,
        requested_formats
    fm(text) = front_matter(text)
    @test front_matter("no front matter\n") == String[]
    @test front_matter_formats(fm("---\ntitle: x\n---\n")) == ["html"]
    @test front_matter_formats(fm("---\nformat: pdf # comment\n---\n")) == ["pdf"]
    @test front_matter_formats(fm("---\nformat: \"docx\"\n---\n")) == ["docx"]
    nested = "---\ntitle: x\nformat:\n  html:\n    toc: true\n    code-fold: true\n  typst: default\nengine: julia\n---\n"
    @test front_matter_formats(fm(nested)) == ["html", "typst"]
    @test front_matter_value(fm(nested), "engine") == "julia"
    @test front_matter_value(fm(nested), "output-file") === nothing
    @test format_extension("html") == "html"
    @test format_extension("typst") == "pdf"
    @test format_extension("acm-pdf") == "pdf"
    @test format_extension("markdown+emoji") == "md"
    @test format_extension("gfm-yaml_metadata_block") == "md"
    @test format_extension("something") === nothing
    @test requested_formats(["--to", "pdf"]) == ["pdf"]
    @test requested_formats(["--to=html,docx"]) == ["html", "docx"]
    @test requested_formats(["-P", "a:1"]) === nothing
end

@testitem "Quarto config discovery merges _quarto.yml, profiles, _metadata.yml and front matter" begin
    using Archer:
        find_quarto_project,
        metadata_chain,
        resolve_doc_config,
        quarto_output_dir,
        quarto_has_output_file,
        quarto_format_extension,
        quarto_freeze_enabled
    mktempdir() do dir
        mkpath(joinpath(dir, "reports", "sub"))
        mkpath(joinpath(dir, "filters"))
        mkpath(joinpath(dir, "_extensions", "acme", "custom-filter"))
        write(joinpath(dir, "filters", "clean.lua"), "return {}")
        write(joinpath(dir, "filters", "post.lua"), "return {}")
        write(
            joinpath(dir, "_extensions", "acme", "custom-filter", "_extension.yml"),
            "title: Custom\ncontributes:\n  filters:\n    - ext.lua\n",
        )
        write(joinpath(dir, "_extensions", "acme", "custom-filter", "ext.lua"), "return {}")
        write(joinpath(dir, "custom.scss"), "/* scss */")
        write(joinpath(dir, "reports", "local.css"), "/* css */")
        write(joinpath(dir, "reports", "refs.bib"), "@article{a, title={A}}")

        write(
            joinpath(dir, "_quarto.yml"),
            """
            project:
              type: default
              output-dir: _output
            execute:
              freeze: auto
            filters:
              - filters/clean.lua
              - path: filters/post.lua
                at: post-quarto
              - custom-filter
              - citeproc
            format:
              pdf:
                documentclass: article
              html:
                theme:
                  - cosmo
                  - custom.scss
            """,
        )
        write(
            joinpath(dir, "_quarto-draft.yml"),
            """
            format:
              typst: default
            """,
        )
        write(
            joinpath(dir, "reports", "_metadata.yml"),
            """
            css: local.css
            bibliography: refs.bib
            """,
        )
        doc = joinpath(dir, "reports", "sub", "a.qmd")
        write(doc, "---\ntitle: Inherited\n---\nHello\n")

        proj = find_quarto_project(doc)
        @test proj !== nothing
        @test proj.dir == normpath(abspath(dir))
        @test proj.config == normpath(joinpath(dir, "_quarto.yml"))
        @test metadata_chain(doc, proj.dir) == [normpath(joinpath(dir, "reports", "_metadata.yml"))]

        # Inherited formats (pdf, html), output-dir, freeze, and YAML-referenced filters/assets
        cfg = resolve_doc_config(doc)
        @test cfg.project_dir == normpath(abspath(dir))
        @test cfg.formats == ["pdf", "html"]
        @test cfg.output_dir == "_output"
        @test quarto_freeze_enabled(cfg.merged)
        @test cfg.config_files == [
            normpath(joinpath(dir, "_quarto.yml")),
            normpath(joinpath(dir, "reports", "_metadata.yml")),
        ]
        @test normpath(joinpath(dir, "filters", "clean.lua")) in cfg.assets
        @test normpath(joinpath(dir, "filters", "post.lua")) in cfg.assets
        @test normpath(joinpath(dir, "_extensions", "acme", "custom-filter", "_extension.yml")) in cfg.assets
        @test normpath(joinpath(dir, "_extensions", "acme", "custom-filter", "ext.lua")) in cfg.assets
        @test normpath(joinpath(dir, "custom.scss")) in cfg.assets
        @test normpath(joinpath(dir, "reports", "local.css")) in cfg.assets
        @test normpath(joinpath(dir, "reports", "refs.bib")) in cfg.assets

        # Profile overrides format list
        pcfg = resolve_doc_config(doc, ["--profile", "draft"])
        @test pcfg.formats == ["typst"]
        @test normpath(joinpath(dir, "_quarto-draft.yml")) in pcfg.config_files

        # Document format replaces format list while keeping options within matching format
        doc_over = joinpath(dir, "reports", "sub", "b.qmd")
        write(
            doc_over,
            """
            ---
            format:
              html:
                toc: true
                output-ext: htm
            ---
            """,
        )
        ocfg = resolve_doc_config(doc_over)
        @test ocfg.formats == ["html"]
        @test ocfg.merged["format"]["html"]["toc"] == true
        @test ocfg.merged["format"]["html"]["theme"] == ["cosmo", "custom.scss"]
        @test quarto_format_extension(ocfg.merged, "html") == "htm"
        @test !quarto_has_output_file(ocfg.merged, ocfg.formats)

        # CLI --output-dir overrides project output-dir; website defaults to _site
        @test resolve_doc_config(doc, ["--output-dir", "build"]).output_dir == "build"
        site_cfg = resolve_doc_config(doc)
        site_cfg.merged["project"] = Archer.OrderedYAMLMap(["type" => "website"])
        @test quarto_output_dir(site_cfg.merged) == "_site"
    end
end

@testmodule QuartoFixtures begin
    export report_pipeline, write_report

    "A pipeline script with a report on `report.qmd`, rendered by a fake renderer."
    report_pipeline(n = 1; unused = 2, options = "") = """
    function fake(args, dir)
        write(joinpath(dir, "args.txt"), join(args, "\\n"))
        write(splitext(args[2])[1] * ".html", "rendered: " * read(args[2], String))
    end
    p = assemble_pipeline(
        target(:n, () -> $n),
        target(:unused, () -> $unused),
        quarto_target(:report, "report.qmd"; render = fake$options),
    )
    """

    write_report(dir, text; name = "report.qmd") = write(joinpath(dir, name), text)
end

@testitem "a report rebuilds when its text, a target it reads or its output changes" setup = [
    SourceFixtures,
    QuartoFixtures,
] begin
    mktempdir() do dir
        doc(text) = "---\ntitle: r\n---\n$text\n\n```{julia}\nread_target(:n)\n```\n"
        write_report(dir, doc("Hello"))
        @test build_source(report_pipeline(), dir).built == [:n, :unused, :report]
        @test read_values(dir, :report) == (["report.html", "report.qmd"],)
        @test read(joinpath(dir, "report.html"), String) == "rendered: " * doc("Hello")
        @test isempty(build_source(report_pipeline(), dir).built)
        touch(joinpath(dir, "report.qmd")) # a new modification time, same text
        @test isempty(build_source(report_pipeline(), dir).built)
        write_report(dir, doc("Hello again")) # prose only
        @test outdated_source(report_pipeline(), dir) ==
            [(name = :report, reason = :file_changed)]
        @test build_source(report_pipeline(), dir).built == [:report]
        @test build_source(report_pipeline(; unused = 3), dir).built == [:unused]
        @test build_source(report_pipeline(5; unused = 3), dir).built == [:n, :report]
        rm(joinpath(dir, "report.html"))
        @test build_source(report_pipeline(5; unused = 3), dir).built == [:report]
        write(joinpath(dir, "report.html"), "edited by hand")
        @test build_source(report_pipeline(5; unused = 3), dir).built == [:report]
    end
end

@testitem "a report's dependencies come from its code, and it renders into the build's store" setup = [
    SourceFixtures,
    QuartoFixtures,
] begin
    mktempdir() do dir
        report(extra = "") = """
        ```{julia}
        #| eval: false
        read_target(:n)
        ```
        $extra
        {{< include _part.qmd >}}
        """
        write_report(dir, report())
        write_report(dir, "```{julia}\n@load_targets unused\n```\n"; name = "_part.qmd")
        m, _ = load_source(report_pipeline(); dir)
        p = Base.invokelatest(getproperty, m, :p)
        @test Archer.get_target(p, :report).deps == [:unused]
        @test build_source(report_pipeline(), dir).built == [:n, :unused, :report]
        @test read_values(dir, :report) == (["report.html", "report.qmd", "_part.qmd"],)
        args = readlines(joinpath(dir, "args.txt"))
        @test args[1:2] == ["render", joinpath(dir, "report.qmd")]
        @test "targets-store:" * joinpath(dir, "_targets") in args
        @test "targets-rendering:true" in args
        @test "--execute-daemon-restart" in args && "--cache-refresh" in args
        write_report(dir, "```{julia}\n@load_targets unused\n```\nmore\n"; name = "_part.qmd")
        @test build_source(report_pipeline(), dir).built == [:report] # an included file
        write_report(dir, report("`{julia} read_target(:n)`"))
        @test outdated_source(report_pipeline(), dir) ==
            [(name = :report, reason = :deps_changed)]
        @test build_source(report_pipeline(), dir).built == [:report]
        build_source(report_pipeline(; options = ", restart = false"), dir)
        @test !("--execute-daemon-restart" in readlines(joinpath(dir, "args.txt")))
    end
end

@testitem "quarto_target validates its document and options" setup = [JETChecks] begin
    using Archer: expected_outputs
    mktempdir() do dir
        qmd(name, text = "Hi\n") = (path = joinpath(dir, name); write(path, text); path)
        a = qmd("summary.qmd")
        t = quarto_target(a)
        @test t.name == :summary &&
            t.format == :file &&
            isempty(t.deps) &&
            t.seed === nothing
        @test expected_outputs(t.f) == [joinpath(dir, "summary.html")]
        @test_call quarto_target(a)
        @test_call quarto_target(:x, a; deps = [:name], params = (n = 1,), quiet = false)
        @test expected_outputs(quarto_target(a; quarto_args = ["--to", "pdf"]).f) ==
            [joinpath(dir, "summary.pdf")]
        b = qmd("multi.qmd", "---\nformat:\n  html: default\n  docx: default\n---\n")
        @test expected_outputs(quarto_target(b).f) ==
            joinpath.(dir, ["multi.html", "multi.docx"])
        @test_throws "not a `.qmd`" quarto_target(:x, qmd("x.md"))
        @test_throws "does not exist" quarto_target(:x, joinpath(dir, "none.qmd"))
        @test_throws "cannot name a target" quarto_target(qmd("01-intro.qmd"))
        o = qmd("o.qmd", "---\noutput-file: other\n---\n")
        @test_throws "output-file" quarto_target(:x, o)
        @test quarto_target(:x, o; output = joinpath(dir, "other.html")).f.output ==
            [joinpath(dir, "other.html")]
        @test_throws "format `weird`" quarto_target(
            :x,
            qmd("w.qmd", "---\nformat: weird\n---\n"),
        )
        @test_throws "cannot be set" quarto_target(a; format = :jld2)
        dyn = qmd("dyn.qmd", "```{julia}\nread_target(name)\n```\n")
        t = @test_logs (:warn, r"not literals") quarto_target(dyn; deps = [:name])
        @test t.deps == [:name]
        @test_throws "both render" assemble_pipeline(quarto_target(:r1, a), quarto_target(:r2, a))
    end
end

@testitem "a report's command hash does not depend on where the project is" setup = [
    SourceFixtures,
] begin
    function report_hash(options = "")
        dir = mktempdir()
        write(joinpath(dir, "r.qmd"), "text")
        m, _ = load_source("t = quarto_target(:r, \"r.qmd\"$options)"; dir)
        return Archer.command_hash(Base.invokelatest(getproperty, m, :t))
    end
    @test report_hash() == report_hash()
    @test report_hash().kind == :source
    @test report_hash() != report_hash("; quarto_args = [\"--to\", \"pdf\"]")
end

@testitem "notebooks find their store in their metadata" begin
    using Archer: notebook_store, notebook_options, rendered_by_make, default_store_path
    @test notebook_options() === nothing # not in a notebook
    @test notebook_store() === nothing
    @test !rendered_by_make()
    meta(pairs...) = Dict{String, Any}("format" => Dict{String, Any}("metadata" => Dict{
        String,
        Any,
    }(pairs...)))
    dir = joinpath("project", "reports")
    @test notebook_store(meta(), dir) === nothing
    @test notebook_store(meta("targets-store" => "../_targets"), dir) ==
        normpath(joinpath("project", "_targets"))
    absolute = abspath(joinpath("elsewhere", "_targets"))
    @test notebook_store(meta("targets-store" => absolute), dir) == absolute
    @test notebook_store(Dict{String, Any}("targets-store" => "s"), dir) ==
        joinpath(dir, "s")
    @test rendered_by_make(meta("targets-rendering" => true))
    @test rendered_by_make(meta("targets-rendering" => "true"))
    @test !rendered_by_make(meta("targets-store" => "x"))
    # QuartoNotebookRunner <= 0.18.4 only forwards format.metadata.julia
    jmeta = meta("julia" => Dict{String, Any}(
        "targets-store" => absolute,
        "targets-rendering" => true,
    ))
    @test notebook_store(jmeta, dir) == absolute
    @test rendered_by_make(jmeta)
end

@testitem "renders pass store and rendering flags via --metadata-file and clean it up" setup = [
    SourceFixtures,
] begin
    using Archer: parse_yaml_map
    mktempdir() do dir
        write(joinpath(dir, "_quarto.yml"), "execute:\n  freeze: auto\n")
        write(joinpath(dir, "doc.qmd"), "---\ntitle: T\n---\nHi\n")
        code = """
        function fake(args, run_dir)
            i = findfirst(==("--metadata-file"), args)
            @assert i !== nothing
            write(joinpath(run_dir, "meta_path.txt"), args[i + 1])
            write(joinpath(run_dir, "meta_copy.yml"), read(args[i + 1], String))
            write(joinpath(run_dir, "doc.html"), "ok")
        end
        p = assemble_pipeline(quarto_target(:doc, "doc.qmd"; render = fake))
        """
        @test build_source(code, dir).built == [:doc]
        meta_path = read(joinpath(dir, "meta_path.txt"), String)
        @test !ispath(meta_path) # temporary metadata file cleaned up after render
        meta = parse_yaml_map(read(joinpath(dir, "meta_copy.yml"), String))
        expected_store = normpath(joinpath(dir, "_targets"))
        @test meta["targets-store"] == expected_store
        @test meta["targets-rendering"] === true
        @test meta["julia"]["targets-store"] == expected_store
        @test meta["julia"]["targets-rendering"] === true
        @test meta["execute"]["freeze"] === false
    end
end

@testitem "report parameters are passed to Quarto, and changing one rebuilds" setup = [
    SourceFixtures,
    QuartoFixtures,
] begin
    using Archer: param_args
    @test param_args(:r, (b = true, a = 0.5, c = "x \"y\"", d = :z, e = 3)) ==
        ["a:0.5", "b:true", "c:\"x \\\"y\\\"\"", "d:\"z\"", "e:3"]
    @test param_args(:r, Dict("k" => 1)) == ["k:1"]
    @test_throws "must be a number" param_args(:r, (a = [1, 2],))
    @test_throws "must be a number" param_args(:r, (a = NaN,))
    @test_throws "not a valid Julia name" param_args(:r, Dict("a-b" => 1))
    mktempdir() do dir
        write_report(dir, "---\nparams:\n  alpha: 0.1\n---\nText\n")
        code(alpha) = report_pipeline(; options = ", params = (alpha = $alpha,)")
        @test build_source(code(0.2), dir).built == [:n, :unused, :report]
        args = readlines(joinpath(dir, "args.txt"))
        i = findfirst(==("-P"), args)
        @test args[i + 1] == "alpha:0.2"
        @test isempty(build_source(code(0.2), dir).built)
        @test outdated_source(code(0.3), dir) ==
            [(name = :report, reason = :command_changed)]
        @test build_source(code(0.3), dir).built == [:report]
    end
end

@testitem "quarto_target respects _quarto.yml, _metadata.yml, output-dir, includes and Lua filters" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        mkpath(joinpath(dir, "reports", "sub"))
        mkpath(joinpath(dir, "shared"))
        mkpath(joinpath(dir, "filters"))
        write(joinpath(dir, "filters", "clean.lua"), "return {}")
        write(joinpath(dir, "theme.scss"), "/* v1 */")
        write(joinpath(dir, "shared", "_note.qmd"), "```{julia}\nread_target(:n)\n```\n")
        write(
            joinpath(dir, "reports", "_metadata.yml"),
            "toc: true\n",
        )
        write(
            joinpath(dir, "_quarto.yml"),
            """
            project:
              output-dir: _output
            execute:
              freeze: auto
            filters:
              - filters/clean.lua
            format:
              pdf:
                documentclass: article
              html:
                theme:
                  - cosmo
                  - theme.scss
            """,
        )
        write(
            joinpath(dir, "reports", "sub", "report.qmd"),
            """
            ---
            title: Inherited
            ---
            {{< include /shared/_note.qmd >}}
            """,
        )

        pipeline_code = """
        function fake(args, run_dir)
            write(joinpath(run_dir, "args.txt"), join(args, "\\n"))
            write(joinpath(run_dir, "rundir.txt"), run_dir)
            stem = splitext(args[2])[1]
            for ext in (".pdf", ".html")
                out = joinpath(run_dir, "_output", stem * ext)
                mkpath(dirname(out))
                write(out, "ok")
            end
        end
        p = assemble_pipeline(
            target(:n, () -> 1),
            quarto_target(:report, "reports/sub/report.qmd"; render = fake),
        )
        """
        @test build_source(pipeline_code, dir).built == [:n, :report]
        @test isempty(build_source(pipeline_code, dir).built)

        args = readlines(joinpath(dir, "args.txt"))
        @test args[1:2] == ["render", joinpath("reports", "sub", "report.qmd")]
        @test "freeze:false" in args
        @test normpath(read(joinpath(dir, "rundir.txt"), String)) == normpath(abspath(dir))
        stored = only(read_values(dir, :report))
        @test "_output/reports/sub/report.pdf" in stored
        @test "_output/reports/sub/report.html" in stored
        @test "_quarto.yml" in stored
        @test "reports/_metadata.yml" in stored
        @test "filters/clean.lua" in stored
        @test "theme.scss" in stored
        @test "shared/_note.qmd" in stored

        # Editing _quarto.yml rebuilds
        write(
            joinpath(dir, "_quarto.yml"),
            replace(read(joinpath(dir, "_quarto.yml"), String), "article" => "report"),
        )
        @test outdated_source(pipeline_code, dir) == [(name = :report, reason = :file_changed)]
        @test build_source(pipeline_code, dir).built == [:report]

        # Editing _metadata.yml rebuilds
        write(joinpath(dir, "reports", "_metadata.yml"), "toc: false\n")
        @test outdated_source(pipeline_code, dir) == [(name = :report, reason = :file_changed)]
        @test build_source(pipeline_code, dir).built == [:report]

        # Editing standalone Lua filter rebuilds
        write(joinpath(dir, "filters", "clean.lua"), "-- v2\nreturn {}")
        @test outdated_source(pipeline_code, dir) == [(name = :report, reason = :file_changed)]
        @test build_source(pipeline_code, dir).built == [:report]

        # Editing referenced theme.scss rebuilds
        write(joinpath(dir, "theme.scss"), "/* v2 */")
        @test outdated_source(pipeline_code, dir) == [(name = :report, reason = :file_changed)]
        @test build_source(pipeline_code, dir).built == [:report]

        # Editing project-relative included document rebuilds
        write(joinpath(dir, "shared", "_note.qmd"), "```{julia}\nread_target(:n)\n```\nextra\n")
        @test outdated_source(pipeline_code, dir) == [(name = :report, reason = :file_changed)]
        @test build_source(pipeline_code, dir).built == [:report]
    end
end

@testitem "adding _quarto.yml to a standalone quarto_target invalidates it" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        write(joinpath(dir, "doc.qmd"), "---\ntitle: Solo\n---\nHello\n")
        code = """
        function fake(args, run_dir)
            stem = splitext(args[2])[1]
            out = isabspath(stem) ? stem * ".html" : joinpath(run_dir, stem * ".html")
            write(out, "ok")
        end
        p = assemble_pipeline(quarto_target(:doc, "doc.qmd"; render = fake))
        """
        @test build_source(code, dir).built == [:doc]
        @test isempty(build_source(code, dir).built)
        write(joinpath(dir, "_quarto.yml"), "format:\n  html:\n    theme: cosmo\n")
        @test outdated_source(code, dir) == [(name = :doc, reason = :command_changed)]
        @test build_source(code, dir).built == [:doc]
        @test "_quarto.yml" in only(read_values(dir, :doc))
    end
end

@testitem "run_quarto streams the output it captures, and reports failures" begin
    using Archer: run_quarto
    if Sys.iswindows()
        @test_skip "needs sh" == ""
    else
        mktempdir() do dir
            echo = IOBuffer()
            script = "echo one; echo two 1>&2; pwd"
            @test run_quarto("sh", ["-c", script], dir; echo) === nothing
            lines = split(String(take!(echo)), '\n'; keepempty = false)
            @test sort(lines[1:2]) == ["one", "two"]
            @test realpath(lines[3]) == realpath(dir)                     # runs in `dir`
            @test run_quarto("sh", ["-c", "echo quiet"], dir) === nothing # default: devnull
            failure = "echo first; echo last 1>&2; exit 3"
            @test_throws r"quarto render failed:\n.*first.*last"s run_quarto(
                "sh",
                ["-c", failure],
                dir,
            )
            @test_throws "cannot find the Quarto CLI" run_quarto(
                "no-such-quarto",
                String[],
                dir,
            )
        end
    end
end

@testitem "quiet does not change a report's command hash" begin
    mktempdir() do dir
        path = joinpath(dir, "r.qmd")
        write(path, "text")
        loud = quarto_target(:r, path; quiet = false)
        @test !loud.f.quiet && quarto_target(:r, path).f.quiet
        @test Archer.command_hash(loud) == Archer.command_hash(quarto_target(:r, path))
    end
end

@testitem "quiet = false prints only while the build runs one job at a time" begin
    using Archer: BUILD_JOBS, quarto_echo, with
    mktempdir() do dir
        path = joinpath(dir, "r.qmd")
        write(path, "text")
        loud = quarto_target(:r, path; quiet = false).f
        quiet = quarto_target(:r, path).f
        @test quarto_echo(loud) === stdout # outside a build
        @test quarto_echo(quiet) === devnull
        with(BUILD_JOBS => 4) do
            @test quarto_echo(loud) === devnull
        end
        # inside a LiveDisplay, quiet = false routes lines through the display
        live_io = IOBuffer()
        d = Archer.LiveDisplay(live_io, 1; now = 0.0)
        with(Archer.LIVE_DISPLAY => d, BUILD_JOBS => 1) do
            fn = quarto_echo(loud)
            @test fn isa Function
            fn("rendering chunk 1")
        end
        @test occursin("rendering chunk 1", String(take!(live_io)))
        # make_targets tells jobs how wide it runs
        seen = Int[]
        p = assemble_pipeline(target(:w, () -> (push!(seen, BUILD_JOBS[]); 1)))
        for jobs in (1, 3)
            make_targets(p; store = joinpath(dir, "s$jobs"), root = dir, io = devnull, jobs)
        end
        @test seen == [1, 3]
    end
end

@testitem "quarto_project renders a website, tracks deps across pages, and rebuilds on new files or YAML/filter edits" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        site = joinpath(dir, "docs")
        mkpath(joinpath(site, "filters"))
        mkpath(joinpath(site, "_partials"))
        write(joinpath(site, "filters", "style.lua"), "return {}")
        write(joinpath(site, "_partials", "_footer.qmd"), "```{julia}\nread_target(:b)\n```\n")
        write(
            joinpath(site, "_quarto.yml"),
            """
            project:
              type: website
            filters:
              - filters/style.lua
            """,
        )
        write(joinpath(site, "index.qmd"), "```{julia}\nread_target(:a)\n```\n")
        write(joinpath(site, "about.qmd"), "{{< include /_partials/_footer.qmd >}}\n")

        code(a = 1, b = 2, unused = 3) = """
        function fake(args, run_dir)
            write(joinpath(run_dir, "_args.txt"), join(args, "\\n"))
            out = joinpath(run_dir, "_site")
            mkpath(out)
            write(joinpath(out, "index.html"), "site")
        end
        p = assemble_pipeline(
            target(:a, () -> $a),
            target(:b, () -> $b),
            target(:unused, () -> $unused),
            quarto_project(:site, "docs"; render = fake),
        )
        """
        m, _ = load_source(code(); dir)
        p = Base.invokelatest(getproperty, m, :p)
        @test Archer.get_target(p, :site).deps == [:b, :a] ||
            Set(Archer.get_target(p, :site).deps) == Set([:a, :b])
        @test build_source(code(), dir).built == [:a, :b, :unused, :site]
        @test isempty(build_source(code(), dir).built)

        args = readlines(joinpath(site, "_args.txt"))
        @test args[1] == "render"
        @test !any(endswith(".qmd"), args)
        @test "targets-store:" * joinpath(dir, "_targets") in args
        @test "targets-rendering:true" in args

        stored = only(read_values(dir, :site))
        @test stored[1] == "docs/_site"
        @test "docs/_quarto.yml" in stored
        @test "docs/index.qmd" in stored
        @test "docs/about.qmd" in stored
        @test "docs/_partials/_footer.qmd" in stored
        @test "docs/filters/style.lua" in stored

        # Upstream target change rebuilds project; unused target does not
        @test build_source(code(1, 2, 99), dir).built == [:unused]
        @test build_source(code(1, 20, 99), dir).built == [:b, :site]

        # Editing _quarto.yml or standalone Lua filter rebuilds
        write(joinpath(site, "_quarto.yml"), "project:\n  type: website\ntitle: Updated\nfilters:\n  - filters/style.lua\n")
        @test outdated_source(code(1, 20, 99), dir) == [(name = :site, reason = :file_changed)]
        @test build_source(code(1, 20, 99), dir).built == [:site]

        write(joinpath(site, "filters", "style.lua"), "-- v2\nreturn {}")
        @test outdated_source(code(1, 20, 99), dir) == [(name = :site, reason = :file_changed)]
        @test build_source(code(1, 20, 99), dir).built == [:site]

        # Adding a brand-new .qmd without editing _quarto.yml invalidates the project
        write(joinpath(site, "new_page.qmd"), "# New page\n")
        @test outdated_source(code(1, 20, 99), dir) == [(name = :site, reason = :command_changed)]
        @test build_source(code(1, 20, 99), dir).built == [:site]
        @test "docs/new_page.qmd" in only(read_values(dir, :site))

        # Editing output inside _site invalidates the project
        write(joinpath(site, "_site", "index.html"), "tampered")
        @test outdated_source(code(1, 20, 99), dir) == [(name = :site, reason = :file_changed)]
        @test build_source(code(1, 20, 99), dir).built == [:site]
    end
end

@testitem "quarto_project supports project.render globs, book chapters, and in-place default projects" setup = [
    SourceFixtures,
] begin
    using Archer: resolve_project_config, expected_outputs
    mktempdir() do dir
        # 1. project.render globs & exclusions + in-place default rendering
        proj = joinpath(dir, "reports")
        mkpath(joinpath(proj, "chapters"))
        mkpath(joinpath(proj, "drafts"))
        write(
            joinpath(proj, "_quarto.yml"),
            """
            project:
              type: default
              render:
                - "*.qmd"
                - "chapters/*.qmd"
                - "!draft.qmd"
                - "!chapters/wip-*.qmd"
            format: pdf
            """,
        )
        write(joinpath(proj, "summary.qmd"), "# Summary\n")
        write(joinpath(proj, "draft.qmd"), "# Draft\n")
        write(joinpath(proj, "chapters", "ch1.qmd"), "---\nformat: html\n---\n")
        write(joinpath(proj, "chapters", "wip-ch2.qmd"), "# WIP\n")
        write(joinpath(proj, "drafts", "scratch.qmd"), "# Scratch\n")

        pcfg = resolve_project_config(proj)
        @test pcfg.output_dir === nothing
        @test pcfg.docs == normpath.([
            joinpath(proj, "summary.qmd"),
            joinpath(proj, "chapters", "ch1.qmd"),
        ])

        t = quarto_project(proj)
        @test t.name == :reports
        @test expected_outputs(t.f) == normpath.([
            joinpath(proj, "summary.pdf"),
            joinpath(proj, "chapters", "ch1.html"),
        ])

        # Build the in-place default project and check support dir tracking
        code = """
        function fake(args, run_dir)
            write(joinpath(run_dir, "summary.pdf"), "pdf")
            write(joinpath(run_dir, "chapters", "ch1.html"), "html")
            mkpath(joinpath(run_dir, "chapters", "ch1_files"))
            write(joinpath(run_dir, "chapters", "ch1_files", "a.js"), "js")
        end
        p = assemble_pipeline(quarto_project("reports"; render = fake))
        """
        @test build_source(code, dir).built == [:reports]
        @test isempty(build_source(code, dir).built)
        stored = only(read_values(dir, :reports))
        @test "reports/summary.pdf" in stored
        @test "reports/chapters/ch1.html" in stored
        @test "reports/chapters/ch1_files" in stored

        # 2. Book project with parts and appendices
        book = joinpath(dir, "book")
        mkpath(book)
        write(
            joinpath(book, "_quarto.yml"),
            """
            project:
              type: book
            book:
              title: My Book
              chapters:
                - index.qmd
                - part: Methods
                  chapters:
                    - methods.qmd
              appendices:
                - appendix.qmd
            """,
        )
        for f in ("index.qmd", "methods.qmd", "appendix.qmd", "unused.qmd")
            write(joinpath(book, f), "# $f\n")
        end
        bcfg = resolve_project_config(book)
        @test bcfg.output_dir == "_book"
        @test bcfg.docs == normpath.([
            joinpath(book, "index.qmd"),
            joinpath(book, "methods.qmd"),
            joinpath(book, "appendix.qmd"),
        ])
        @test expected_outputs(quarto_project(book).f) == [normpath(joinpath(book, "_book"))]
    end
end

@testitem "quarto_project validates inputs, checks conflicts, and has portable command hash" setup = [
    SourceFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        docs = joinpath(dir, "docs")
        mkpath(docs)
        write(joinpath(docs, "_quarto.yml"), "project:\n  type: website\n")
        write(joinpath(docs, "index.qmd"), "# Hi\n")

        t1 = quarto_project(docs)
        @test t1.name == :docs && t1.format == :file && t1.seed === nothing
        @test quarto_project(docs * "/").name == :docs
        @test quarto_project(joinpath(docs, "_quarto.yml")).name == :docs
        @test_call quarto_project(docs)
        @test_call quarto_project(:site, docs; deps = [:x], params = (n = 1,), quiet = false)

        @test_throws "does not exist" quarto_project(:x, joinpath(dir, "nope"))
        empty_dir = joinpath(dir, "empty")
        mkpath(empty_dir)
        @test_throws "does not contain `_quarto.yml`" quarto_project(:x, empty_dir)
        @test_throws "not a Quarto project directory" quarto_project(:x, joinpath(docs, "index.qmd"))
        @test_throws "cannot be set" quarto_project(:x, docs; format = :jld2)
        @test_throws "cannot name a target" quarto_project(".")

        # Conflict checks in check_reports
        @test_throws "both render project" assemble_pipeline(
            quarto_project(:s1, docs),
            quarto_project(:s2, docs),
        )
        @test_throws "inside Quarto project" assemble_pipeline(
            quarto_project(:site, docs),
            quarto_target(:page, joinpath(docs, "index.qmd")),
        )

        # Command hash portability across directories
        function proj_hash(options = "")
            d = mktempdir()
            p = joinpath(d, "docs")
            mkpath(p)
            write(joinpath(p, "_quarto.yml"), "project:\n  type: website\n")
            write(joinpath(p, "index.qmd"), "# Hi\n")
            m, _ = load_source("t = quarto_project(:site, \"docs\"$options)"; dir = d)
            return Archer.command_hash(Base.invokelatest(getproperty, m, :t))
        end
        @test proj_hash() == proj_hash()
        @test proj_hash().kind == :source
        @test proj_hash() != proj_hash("; quarto_args = [\"--profile\", \"draft\"]")
    end
end

@testitem "a real Quarto render (skipped without Quarto)" setup = [SourceFixtures] begin
    if Sys.which("quarto") === nothing
        @test_skip "quarto is not installed" == ""
    else
        mktempdir() do dir
            write(joinpath(dir, "report.qmd"), "---\ntitle: Test\n---\n\nNo code here.\n")
            code = "p = assemble_pipeline(quarto_target(:report, \"report.qmd\"))"
            @test build_source(code, dir).built == [:report]
            @test isfile(joinpath(dir, "report.html"))
            @test isempty(build_source(code, dir).built)
        end
    end
end

@testitem "real Quarto renders for _quarto.yml inheritance and quarto_project (skipped without Quarto)" setup = [
    SourceFixtures,
] begin
    if Sys.which("quarto") === nothing
        @test_skip "quarto is not installed" == ""
    else
        mktempdir() do dir
            # 1. Single quarto_target inheriting output-dir, format, and Lua filter from _quarto.yml
            reports = joinpath(dir, "reports")
            mkpath(joinpath(reports, "filters"))
            write(
                joinpath(reports, "filters", "tag.lua"),
                """
                function Pandoc(doc)
                  table.insert(doc.blocks, pandoc.Para({ pandoc.Str("LUA_FILTER_V1") }))
                  return doc
                end
                """,
            )
            write(
                joinpath(reports, "_quarto.yml"),
                """
                project:
                  type: default
                  output-dir: _output
                filters:
                  - filters/tag.lua
                format:
                  html:
                    minimal: true
                """,
            )
            write(joinpath(reports, "summary.qmd"), "---\ntitle: Summary\n---\n\nBody.\n")

            # 2. Whole website rendered by quarto_project
            site = joinpath(dir, "site")
            mkpath(site)
            write(
                joinpath(site, "_quarto.yml"),
                """
                project:
                  type: website
                website:
                  title: Test Site
                format:
                  html:
                    minimal: true
                """,
            )
            write(joinpath(site, "index.qmd"), "---\ntitle: Home\n---\n\nWelcome.\n")
            write(joinpath(site, "about.qmd"), "---\ntitle: About\n---\n\nDetails.\n")

            code = """
            p = assemble_pipeline(
                quarto_target(:summary, "reports/summary.qmd"),
                quarto_project(:site, "site"),
            )
            """
            @test build_source(code, dir).built == [:summary, :site]
            out_html = joinpath(reports, "_output", "summary.html")
            @test isfile(out_html)
            @test occursin("LUA_FILTER_V1", read(out_html, String))
            @test isfile(joinpath(site, "_site", "index.html"))
            @test isfile(joinpath(site, "_site", "about.html"))
            @test isempty(build_source(code, dir).built)

            # Editing the Lua filter rebuilds only :summary
            write(
                joinpath(reports, "filters", "tag.lua"),
                """
                function Pandoc(doc)
                  table.insert(doc.blocks, pandoc.Para({ pandoc.Str("LUA_FILTER_V2") }))
                  return doc
                end
                """,
            )
            @test build_source(code, dir).built == [:summary]
            @test occursin("LUA_FILTER_V2", read(out_html, String))

            # Adding a new page to site rebuilds only :site
            write(joinpath(site, "extra.qmd"), "---\ntitle: Extra\n---\n\nMore.\n")
            @test build_source(code, dir).built == [:site]
            @test isfile(joinpath(site, "_site", "extra.html"))
        end
    end
end
