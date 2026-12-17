## Macro sugar
##
## `@targets` turns a block of `@target name = expression options...` lines into
## a `Fragment` of declarations, and `@pipeline` passes one to `assemble_pipeline`.
## Each expression's free names are found with ExpressionExplorer (after
## expanding its macros), so names it binds itself (comprehension variables,
## lambda arguments, `let` and `do` bindings) are never dependencies. Names the
## block binds (assignments) are captured as usual; every other free name is
## resolved when the pipeline is assembled: a target, or else whatever the name
## means where the block was written.

"""
    @target name = expression [format = ...] [pattern = ...] [cue = ...] [seed = ...] ...
    @target name from = ... [check = ...]

Declare a target inside [`@targets`](@ref) or [`@pipeline`](@ref). Its
dependencies are the targets `expression` refers to, wherever they are
declared; the options are the keyword arguments of [`target`](@ref). Elsewhere
it is an error.

The second form imports target `name` from another pipeline, as
`target(:name; from, check)` does: `@target clean from = :prep`.
"""
macro target(args...)
    error(
        "@target can only be used inside @targets or @pipeline; use `target(:name, f)` to " *
            "declare a target on its own",
    )
end

"""
    @quarto_target name = "path.qmd" [option = value ...]
    @quarto_target "path.qmd" [option = value ...]

Declare a [`quarto_target`](@ref) report inside [`@targets`](@ref) or
[`@pipeline`](@ref); the second form names it after the file
(`reports/summary.qmd` is `summary`). Options are the keyword arguments of
`quarto_target`. Elsewhere, call `quarto_target`.
"""
macro quarto_target(args...)
    error(
        "@quarto_target can only be used inside @targets or @pipeline; use `quarto_target(name, path)` " *
            "to declare a report on its own",
    )
end

"""
    @quarto_project name = "path" [option = value ...]
    @quarto_project "path" [option = value ...]

Declare a [`quarto_project`](@ref) target inside [`@targets`](@ref) or
[`@pipeline`](@ref); the second form names it after the project directory
(`docs/` is `docs`). Options are the keyword arguments of `quarto_project`.
Elsewhere, call `quarto_project`.
"""
macro quarto_project(args...)
    error(
        "@quarto_project can only be used inside @targets or @pipeline; use `quarto_project(name, path)` " *
            "to declare a project on its own",
    )
end

"""
    @typst_target name = "path.typ" [option = value ...]
    @typst_target "path.typ" [option = value ...]

Declare a [`typst_target`](@ref) document inside [`@targets`](@ref) or
[`@pipeline`](@ref); the second form names it after the file
(`reports/flowchart.typ` is `flowchart`). Options are the keyword arguments of
`typst_target`. Elsewhere, call `typst_target`.
"""
macro typst_target(args...)
    error(
        "@typst_target can only be used inside @targets or @pipeline; use `typst_target(name, path)` " *
            "to declare a Typst document on its own",
    )
end

"""
    @map_targets(values; names = nothing, prefix = false) do value
        @target ...
        ...
    end

Inside [`@targets`](@ref) or [`@pipeline`](@ref), declare the block's targets
once for each element of `values`, as [`map_targets`](@ref) does: each name gets
the element's suffix (`fit_ols`), or, with `prefix = true`, starts with it
(`ols_fit`). `names` chooses the suffixes, as in `map_targets`. The block may use
`value`, assign variables and splice in fragments, like any `@targets` block,
and `@map_targets` blocks nest.

Within a branch, a name refers to that branch's target. Outside the `@map_targets`, a
template's name refers to all of its targets: its value is a `NamedTuple`
keyed by suffix (nested for nested `@map_targets` blocks), so `collect(chain)` gives the
values in order.
"""
macro map_targets(args...)
    error(
        "@map_targets can only be used inside @targets or @pipeline, as `@map_targets(values) do value ... end`; " *
            "use `map_targets` to map targets on their own",
    )
end

"""
    @replicate_targets name = expression batches = ... reps = ... [options...]

Inside [`@targets`](@ref) or [`@pipeline`](@ref), [`replicate_targets`](@ref) of
`expression`: it is evaluated `batches * reps` times, as `batches` branches of
`reps` replications, each with its own seed. Declares `name_batch`,
`name_batches` and `name`, the vector of all replications, as `replicate_targets` does;
the other options are [`target`](@ref)'s, for the branching target.
"""
macro replicate_targets(args...)
    error(
        "@replicate_targets can only be used inside @targets or @pipeline; use `replicate_targets(name, f; batches, reps)` " *
            "to declare replications on their own",
    )
end

## Parsing a block

"`@target` (`kind` is `:target`) or `@replicate_targets` (`:rep`)."
struct TargetLine
    kind::Symbol
    name::Symbol
    body::Any
    options::Vector{Pair{Symbol, Any}}
    line::LineNumberNode
end

"`@target name from = ...`: an import, `target(:name; from, check)`."
struct ImportLine
    name::Symbol
    options::Vector{Pair{Symbol, Any}}
    line::LineNumberNode
end

"`@quarto_target` (`kind` is `:target`), `@quarto_project` (`:project`), or `@typst_target` (`:typst`)."
struct QuartoLine
    kind::Symbol
    name::Symbol
    path::Any
    options::Vector{Pair{Symbol, Any}}
    line::LineNumberNode
end

"`name = value` (or a destructuring assignment) shared by the targets of a block."
struct AssignLine
    ex::Expr
    line::LineNumberNode
end

"Any other line: its value (targets or a fragment) joins the block."
struct SpliceLine
    ex::Any
    line::LineNumberNode
end

"`@map_targets(values; options...) do arguments ... end`, with its parsed block."
struct MapLine
    values::Any
    options::Vector{Pair{Symbol, Any}}
    arguments::Expr
    body::Any
    line::LineNumberNode
end

"""
A parsed block: its lines, the names it binds (`locals`), and the names it
declares as targets (`targets`).
"""
struct Block
    items::Vector{Any}
    locals::Set{Symbol}
    targets::Set{Symbol}
end

location_prefix(line::LineNumberNode) = location(line) * ": "

function parse_macro_options(opts, allowed, line::LineNumberNode, describe_bad)
    options = Pair{Symbol, Any}[]
    seen = Set{Symbol}()
    for opt in opts
        (Meta.isexpr(opt, :(=)) && opt.args[1] isa Symbol && (allowed === nothing || is_option(opt.args[1], allowed))) ||
            error(location_prefix(line) * describe_bad(opt))
        k = opt.args[1]::Symbol
        k in seen && error(location_prefix(line) * "duplicate option `$k`")
        push!(seen, k)
        push!(options, k => opt.args[2])
    end
    return options
end

function parse_quarto_line(ex, line::LineNumberNode; kind::Symbol = :target)
    macro_name = kind === :project ? "@quarto_project" :
        kind === :typst ? "@typst_target" : "@quarto_target"
    example_path = kind === :project ? "\"docs\"" :
        kind === :typst ? "\"path.typ\"" : "\"path.qmd\""
    example_opt = kind === :typst ? "output = \"out.pdf\"" : "quarto_args = [\"--to\", \"pdf\"]"
    args = Any[a for a in ex.args[3:end] if !(a isa LineNumberNode)]
    head = isempty(args) ? nothing : args[1]
    name, path = if Meta.isexpr(head, :(=)) && head.args[1] isa Symbol
        head.args[1], head.args[2]
    elseif head isa AbstractString
        (
            kind === :project ? project_name(head) :
            kind === :typst ? typst_name(head) : report_name(head)
        ),
        head
    else
        error(
            location_prefix(line) *
                "expected `$macro_name name = $example_path` or " *
                "`$macro_name $example_path`, got `$(ex)`",
        )
    end
    options = parse_macro_options(
        args[2:end],
        nothing,
        line,
        opt -> "in `$macro_name $name`, expected an option like `$example_opt`, got `$opt`",
    )
    return QuartoLine(kind, name, path, options, line)
end

const TARGET_OPTIONS = (
    :format,
    :pattern,
    :cue,
    :seed,
    :slots,
    :deployment,
    :error,
    :retries,
    :retry_delay,
)
const REP_OPTIONS = (:batches, :reps, filter(!=(:pattern), TARGET_OPTIONS)...)
const PIPELINE_OPTIONS = (:track, :seed, :ignore)

# Dispatch: `in` compares with `==`, which inference allows to be `missing` for
# the untyped left side of an option
"Whether `key`, the left side of an option `key = value`, is one of `allowed`."
is_option(key::Symbol, allowed) = key in allowed
is_option(_, allowed) = false

const IMPORT_OPTIONS = (:from, :check)

function parse_target_line(ex, line::LineNumberNode; kind::Symbol = :target)
    args = Any[a for a in ex.args[3:end] if !(a isa LineNumberNode)]
    macro_label = kind === :target ? "@target" : "@replicate_targets"
    usage = kind === :target ?
        "expected `@target name = expression` or `@target name from = ...`" :
        "expected `$macro_label name = expression`"
    kind === :target &&
        !isempty(args) &&
        args[1] isa Symbol && return parse_import_line(args, line, usage, ex)
    (!isempty(args) && Meta.isexpr(args[1], :(=)) && args[1].args[1] isa Symbol) ||
        error(location_prefix(line) * "$usage, got `$(ex)`")
    name, body = args[1].args
    allowed = kind === :rep ? REP_OPTIONS : TARGET_OPTIONS
    options = parse_macro_options(
        args[2:end],
        allowed,
        line,
        opt -> "in `$macro_label $name`, expected an option like `format = :file`, `pattern = other` or `cue = :always`, got `$opt`",
    )
    kind === :rep &&
        !issubset((:batches, :reps), first.(options)) &&
        error(location_prefix(line) * "`$macro_label $name` needs `batches = ...` and `reps = ...`")
    return TargetLine(kind, name, body, options, line)
end

function parse_import_line(args, line::LineNumberNode, usage, ex)
    name = args[1]
    options = parse_macro_options(
        args[2:end],
        IMPORT_OPTIONS,
        line,
        opt -> "in `@target $name`, an import takes only `from = ...` and `check = ...`, got `$opt`",
    )
    :from in first.(options) || error(location_prefix(line) * "$usage, got `$(ex)`")
    return ImportLine(name, options, line)
end

is_macro_line(ex, name) = Meta.isexpr(ex, :macrocall) && ex.args[1] === Symbol(name)

const BLOCK_MACROS = (
    Symbol("@target") => Symbol("@target"),
    Symbol("@replicate_targets") => Symbol("@replicate_targets"),
    Symbol("@quarto_target") => Symbol("@quarto_target"),
    Symbol("@quarto_project") => Symbol("@quarto_project"),
    Symbol("@typst_target") => Symbol("@typst_target"),
    Symbol("@map_targets") => Symbol("@map_targets"),
    Symbol("@rep") => Symbol("@replicate_targets"),
    Symbol("@quarto") => Symbol("@quarto_target"),
    Symbol("@map") => Symbol("@map_targets"),
)

function qualified_block_macro(ex)
    call = Meta.isexpr(ex, :do) ? ex.args[1] : ex
    Meta.isexpr(call, :macrocall) || return nothing
    head = call.args[1]
    if Meta.isexpr(head, :.) &&
            length(head.args) == 2 &&
            head.args[1] === :Archer &&
            head.args[2] isa QuoteNode
        name = head.args[2].value
        if name isa Symbol
            for (written, canonical) in BLOCK_MACROS
                name === written && return (written, canonical)
            end
        end
    end
    return nothing
end

function warn_deprecated_block_macros(deprecations::Vector{Tuple{Symbol, Symbol}})
    for (old, new) in deprecations
        Base.depwarn(
            "`$old` inside @pipeline/@targets is deprecated, use `$new` instead.",
            old;
            force = true,
        )
    end
    return nothing
end

# `f(x) = ...` defines a function, which belongs outside the block.
is_assignment(ex) = Meta.isexpr(ex, :(=)) && !Meta.isexpr(ex.args[1], (:call, :where))

const MAP_OPTIONS = (:names, :prefix)

function parse_map_line(
    ex,
    line::LineNumberNode,
    deprecations::Vector{Tuple{Symbol, Symbol}},
)
    usage = "expected `@map_targets(values; names = ..., prefix = ...) do value ... end`"
    Meta.isexpr(ex, :do) || error(location_prefix(line) * usage * ", got `$ex`")
    call, lambda = ex.args
    args = Any[a for a in call.args[3:end] if !(a isa LineNumberNode)]
    options = Pair{Symbol, Any}[]
    positional = Any[]
    for a in args
        if Meta.isexpr(a, :parameters)
            for kw in a.args
                if kw isa Symbol
                    push!(options, kw => kw)
                elseif Meta.isexpr(kw, (:kw, :(=))) && kw.args[1] isa Symbol
                    push!(options, kw.args[1] => kw.args[2])
                else
                    error(location_prefix(line) * "@map_targets accepts `names` and `prefix`, got `$kw`")
                end
            end
        elseif Meta.isexpr(a, (:(=), :kw)) && a.args[1] isa Symbol
            push!(options, a.args[1] => a.args[2])
        else
            push!(positional, a)
        end
    end
    length(positional) == 1 || error(location_prefix(line) * usage * ", got `$call`")
    for (k, _) in options
        is_option(k, MAP_OPTIONS) ||
            error(
                location_prefix(line) *
                    "@map_targets accepts the options `names` and `prefix`, got `$k`",
            )
    end
    arguments, body = lambda.args
    return MapLine(
        only(positional),
        options,
        arguments,
        parse_map_body(body, arguments, deprecations),
        line,
    )
end

function parse_map_body(
    body,
    arguments::Expr,
    deprecations::Vector{Tuple{Symbol, Symbol}},
)
    names = collect(
        ExpressionExplorer.compute_reactive_node(Expr(:(=), arguments, 0)).definitions,
    )
    return parse_block(body; arguments = names, deprecations)
end

function parse_line(
    ex,
    line::LineNumberNode,
    deprecations::Vector{Tuple{Symbol, Symbol}},
)
    q = qualified_block_macro(ex)
    if q !== nothing
        written, canonical = q
        error(
            location_prefix(line) *
                "write `$canonical`, not `Archer.$written`, inside @pipeline/@targets",
        )
    end
    is_macro_line(ex, "@target") && return parse_target_line(ex, line)
    is_macro_line(ex, "@replicate_targets") && return parse_target_line(ex, line; kind = :rep)
    if is_macro_line(ex, "@rep")
        push!(deprecations, (Symbol("@rep"), Symbol("@replicate_targets")))
        return parse_target_line(ex, line; kind = :rep)
    end
    is_macro_line(ex, "@quarto_target") && return parse_quarto_line(ex, line)
    is_macro_line(ex, "@quarto_project") && return parse_quarto_line(ex, line; kind = :project)
    is_macro_line(ex, "@typst_target") && return parse_quarto_line(ex, line; kind = :typst)
    if is_macro_line(ex, "@quarto")
        push!(deprecations, (Symbol("@quarto"), Symbol("@quarto_target")))
        return parse_quarto_line(ex, line)
    end
    (
        is_macro_line(ex, "@map_targets") ||
            (Meta.isexpr(ex, :do) && is_macro_line(ex.args[1], "@map_targets"))
    ) && return parse_map_line(ex, line, deprecations)
    if is_macro_line(ex, "@map") ||
            (Meta.isexpr(ex, :do) && is_macro_line(ex.args[1], "@map"))
        push!(deprecations, (Symbol("@map"), Symbol("@map_targets")))
        return parse_map_line(ex, line, deprecations)
    end
    is_assignment(ex) && return AssignLine(ex, line)
    Meta.isexpr(ex, :(=)) &&
        error(
            location_prefix(line) *
                "define functions outside @targets blocks, got `$(ex.args[1])`",
        )
    return SpliceLine(ex, line)
end

declared_names(t::TargetLine) = t.kind === :rep ?
    [Symbol(t.name, :_batch), Symbol(t.name, :_batches), t.name] :
    [t.name]
declared_names(q::QuartoLine) = [q.name]
declared_names(i::ImportLine) = [i.name]
# A @map_targets's templates are names of the enclosing block too (each its group).
declared_names(m::MapLine) = collect(m.body.targets)
declared_names(_) = Symbol[]

function assigned_names(a::AssignLine)
    names = collect(ExpressionExplorer.compute_reactive_node(a.ex).definitions)
    isempty(names) &&
        error(
            location_prefix(a.line) *
                "an assignment in @targets must bind names, got `$(a.ex)`",
        )
    return names
end
assigned_names(_) = Symbol[]

function parse_block(
    block::Expr;
    arguments = Symbol[],
    deprecations::Vector{Tuple{Symbol, Symbol}} = Tuple{Symbol, Symbol}[],
)
    items = Any[]
    line = LineNumberNode(0, :none)
    for ex in block.args
        if ex isa LineNumberNode
            line = ex
        else
            push!(items, parse_line(ex, line, deprecations))
        end
    end
    locals = Set{Symbol}(arguments)
    foreach(item -> union!(locals, assigned_names(item)), items)
    targets = Set{Symbol}()
    for item in items, name in declared_names(item)
        name in locals &&
            error(
                location_prefix(item.line) *
                    "`$name` is both a variable of this block and " *
                    "a target; rename one of them",
            )
        push!(targets, name)
    end
    return Block(items, locals, targets)
end

## Free names of a target's expression

strip_globalrefs(::GlobalRef) = nothing
strip_globalrefs(ex::Expr) = Expr(ex.head, map(strip_globalrefs, ex.args)...)
strip_globalrefs(x) = x

# Macros are expanded where the block is written; what they generate from their
# own module (a `GlobalRef`) cannot be a target or a value of the block.
function expand_body(mod::Module, t::TargetLine)
    expanded = try
        macroexpand(mod, t.body)
    catch e
        e isa InterruptException && rethrow()
        error(
            location_prefix(t.line) *
                "in `@target $(t.name)`, cannot expand macros: " *
                sprint(showerror, e),
        )
    end
    return strip_globalrefs(expanded)
end

function appearance_order(ex, found = Symbol[])
    if ex isa Symbol
        ex in found || push!(found, ex)
    elseif ex isa Expr
        foreach(a -> appearance_order(a, found), ex.args)
    end
    return found
end

"Whether `name` is bound by an enclosing block (`:local`), declared there (`:target`) or neither (`:free`)."
function name_kind(name::Symbol, scopes::Vector{Block})
    for b in Iterators.reverse(scopes)
        name in b.locals && return :local
        name in b.targets && return :target
    end
    return :free
end

"""
The names `expanded` uses without binding them, in order of appearance, except
`own` (a target's own name always means what it means outside the pipeline,
so `@target summary = summary(fit)` works) and variables of enclosing blocks.
"""
function body_refs(expanded, own::Symbol, scopes::Vector{Block})
    found = ExpressionExplorer.compute_reactive_node(expanded).references
    return filter(appearance_order(expanded)) do s
        s in found && s !== own && Base.isidentifier(s) && name_kind(s, scopes) !== :local
    end
end

called_names(ex, found = Symbol[]) = found
function called_names(ex::Expr, found = Symbol[])
    ex.head == :quote && return found
    if ex.head == :call && ex.args[1] isa Symbol
        push!(found, ex.args[1])
    elseif ex.head == :. &&
            length(ex.args) == 2 &&
            ex.args[1] isa Symbol &&
            Meta.isexpr(ex.args[2], :tuple)
        push!(found, ex.args[1]) # `f.(x)`
    end
    foreach(a -> called_names(a, found), ex.args)
    return found
end

## Code generation

# A bare symbol names a target (`pattern = grid`); a quoted one already is a Symbol.
option_value(::Val{:pattern}, v) = pattern_expr(v)

# R-style pattern calls, `map(a, b)`, `cross(a, head(b, 2))`, ..., become combinators.
const PATTERN_CALLS = Dict(
    :map => :Map,
    :cross => :Cross,
    :head => :Head,
    :slice => :Slice,
    :sample => :Sample,
)
pattern_expr(v::Symbol) = QuoteNode(v)
pattern_expr(v) = v
function pattern_expr(v::Expr)
    (Meta.isexpr(v, :call) && haskey(PATTERN_CALLS, v.args[1])) || return v
    f = v.args[1]
    args = v.args[2:end]
    # map and cross combine patterns; the others take one pattern and plain arguments
    parts = f in (:map, :cross) ?
        map(pattern_expr, args) :
        [pattern_expr(args[1]); args[2:end]]
    return Expr(:call, GlobalRef(@__MODULE__, PATTERN_CALLS[f]), parts...)
end
option_value(_, v) = v

keywords(options) = Expr(
    :parameters,
    (Expr(:kw, k, option_value(Val(k), v)) for (k, v) in options)...
)
named_tuple(pairs) = Expr(
    :tuple,
    Expr(:parameters, (Expr(:kw, k, v) for (k, v) in pairs)...),
)
symbols(names) = Expr(:ref, GlobalRef(Core, :Symbol), map(QuoteNode, names)...)

function target_code(t::TargetLine, scopes::Vector{Block}, mod::Module)
    command, called, source = command_code(t, scopes, mod)
    option(k) = only(v for (key, v) in t.options if key == k)
    if t.kind === :rep
        options = [k => v for (k, v) in t.options if !(k in (:batches, :reps))]
        return Expr(
            :call,
            GlobalRef(@__MODULE__, :RepDeclaration),
            QuoteNode(t.name),
            command,
            called,
            QuoteNode(source),
            option(:batches),
            option(:reps),
            named_tuple(options),
            QuoteNode(t.line),
        )
    end
    pattern = [option_value(Val(k), v) for (k, v) in t.options if k == :pattern]
    options = [k => v for (k, v) in t.options if k != :pattern]
    return Expr(
        :call,
        GlobalRef(@__MODULE__, :TargetDeclaration),
        QuoteNode(t.name),
        command,
        called,
        QuoteNode(source),
        isempty(pattern) ? nothing : only(pattern),
        named_tuple(options),
        QuoteNode(t.line),
    )
end

"The `MacroCommand` of a target's expression, the names it calls, and the expression to hash."
function command_code(t::TargetLine, scopes::Vector{Block}, mod::Module)
    expanded = expand_body(mod, t)
    refs = body_refs(expanded, t.name, scopes)
    body = Expr(:->, Expr(:tuple, refs...), Expr(:block, t.line, t.body))
    undefined = GlobalRef(@__MODULE__, :UNDEFINED)
    scope = Expr(
        :->,
        Expr(:tuple),
        named_tuple(r => Expr(:if, Expr(:isdefined, r), r, undefined) for r in refs)
    )
    command = Expr(
        :call,
        GlobalRef(@__MODULE__, :MacroCommand),
        body,
        scope,
        symbols(refs),
        mod,
    )
    source = Base.remove_linenums!(deepcopy(
        t.body isa Expr ? t.body : Expr(:block, t.body),
    ))
    return command, symbols(intersect(called_names(expanded), refs)), source
end

# A report or project's dependencies come from its documents, so it is declared as is.
function quarto_code(q::QuartoLine)
    fn = q.kind === :project ? :quarto_project :
        q.kind === :typst ? :typst_target : :quarto_target
    report = Expr(
        :call,
        GlobalRef(@__MODULE__, fn),
        keywords(q.options),
        QuoteNode(q.name),
        q.path,
    )
    return Expr(:call, GlobalRef(@__MODULE__, :PlainDeclaration), report)
end

# An import is declared as `target(:name; from, check)` would declare it.
function import_code(i::ImportLine)
    import_target = Expr(
        :call,
        GlobalRef(@__MODULE__, :target),
        keywords(i.options),
        QuoteNode(i.name),
    )
    return Expr(:call, GlobalRef(@__MODULE__, :PlainDeclaration), import_target)
end

push_code(acc, declaration) = Expr(:call, GlobalRef(Base, :push!), acc, declaration)

item_code(t::TargetLine, acc, scopes, mod) = push_code(acc, target_code(t, scopes, mod))
item_code(q::QuartoLine, acc, scopes, mod) = push_code(acc, quarto_code(q))
item_code(i::ImportLine, acc, scopes, mod) = push_code(acc, import_code(i))
item_code(a::AssignLine, acc, scopes, mod) = a.ex
function item_code(m::MapLine, acc, scopes, mod)
    options = Any[Expr(:kw, k, v) for (k, v) in m.options]
    push!(options, Expr(:kw, :line, QuoteNode(m.line)))
    template = Expr(:->, m.arguments, block_code(m.body, scopes, mod))
    declaration = Expr(
        :call,
        GlobalRef(@__MODULE__, :map_declaration),
        Expr(:parameters, options...),
        template,
        m.values,
    )
    return push_code(acc, declaration)
end
item_code(s::SpliceLine, acc, scopes, mod) = Expr(
    :call,
    GlobalRef(Base, :append!),
    acc,
    Expr(:call, GlobalRef(@__MODULE__, :declarations), s.ex),
)

"Code that runs a block's lines in order and returns its declarations."
function block_code(b::Block, scopes::Vector{Block}, mod::Module)
    scopes = [scopes; b]
    acc = gensym(:declarations)
    code = Any[Expr(:(=), acc, Expr(:ref, GlobalRef(@__MODULE__, :Declaration)))]
    for item in b.items
        push!(code, item.line, item_code(item, acc, scopes, mod))
    end
    push!(code, acc)
    return Expr(:block, code...)
end

function fragment_code(block, mod::Module, caller::AbstractString)
    Meta.isexpr(block, :block) ||
        error("$caller expects a `begin ... end` block of @target lines, got `$block`")
    deprecations = Tuple{Symbol, Symbol}[]
    parsed = parse_block(block; deprecations)
    warn_deprecated_block_macros(deprecations)
    code = Expr(:let, Expr(:block), block_code(parsed, Block[], mod))
    return Expr(:call, GlobalRef(@__MODULE__, :Fragment), code)
end

"""
    @targets begin
        @target name = expression [options...]
        @quarto_target name = "report.qmd" [options...]
        @quarto_project name = "docs" [options...]
        @typst_target name = "paper.typ" [options...]
        variable = value
        other_fragment
        ...
    end

A [`Fragment`](@ref) of targets, to pass to [`assemble_pipeline`](@ref) (or to
splice into another block). Each `@target`'s dependencies are the targets its
expression refers to: names its expression binds itself (comprehension
variables, lambda arguments, `let` bindings, ...) and variables of the block
are not targets. A name that is neither a target nor defined where the block
is written is an error when the pipeline is assembled, so fragments in
different files can refer to each other's targets.

Besides `@target` and [`@quarto_target`](@ref) lines, a block may assign variables
that its targets share (`directory = "output"`), and contain expressions whose
value is a fragment, a target or a collection of them, such as a fragment
returned by a function. Each `@target`'s expression is what gets hashed, so
reformatting never rebuilds; the values it captures from the block (and any
local variables of an enclosing function) are hashed too.

A target's own name in its expression is never a dependency
(`@target summary = summary(fit)` calls the function `summary`). Calling a
function that has the same name as a target is an error, since the name means
the target.
"""
macro targets(block)
    return esc(fragment_code(block, __module__, "@targets"))
end

"""
    @pipeline [track = [...]] [seed = ...] begin
        @target name = expression [format = ...] [pattern = ...] [cue = ...] [seed = ...]
        @quarto_target name = "report.qmd" [options...]
        @quarto_project name = "docs" [options...]
        @typst_target name = "paper.typ" [options...]
        ...
    end

[`assemble_pipeline`](@ref) of the [`@targets`](@ref) fragment the block declares,
with the given options.

When `make_targets` and the other functions load a pipeline script, a `@pipeline`
or `@targets` block written at its top level runs one line at a time, which is
much faster for large blocks and declares the same targets with the same
hashes.
"""
macro pipeline(args...)
    isempty(args) && error("@pipeline expects a `begin ... end` block of @target lines")
    keywords = pipeline_keywords(args[1:(end - 1)])
    fragment = fragment_code(args[end], __module__, "@pipeline")
    return esc(pipeline_call(keywords, fragment))
end

"The keyword arguments of `assemble_pipeline` that `@pipeline`'s `options` give."
pipeline_keywords(options) = Expr(
    :parameters,
    map(options) do opt
        (Meta.isexpr(opt, :(=)) && is_option(opt.args[1], PIPELINE_OPTIONS)) ||
            error(
                "@pipeline accepts only `track = [...]`, `seed = ...` and `ignore = [...]` options before its block, got `$opt`",
            )
        return Expr(:kw, opt.args[1], opt.args[2])
    end...,
)

pipeline_call(keywords::Expr, fragment) = Expr(
    :call,
    GlobalRef(@__MODULE__, :assemble_pipeline),
    keywords,
    fragment,
)

## Splitting top-level blocks of a pipeline script
##
## Julia lowers each top-level statement as a whole, in time that grows with
## the square of the closures it holds, and a block makes two per target: a
## block of a few hundred targets takes seconds to lower on every load. When a
## pipeline script is loaded, a `@pipeline` or `@targets` block written at top
## level is therefore run as one statement per line instead. The macros cannot
## do this themselves: they may be used where only a single expression is
## allowed (in a function, `let` or `try`).
##
## Each statement runs in a `let` that binds the block's variables assigned so
## far, kept in a dictionary between statements, so every closure captures
## exactly what it does in the macro's single `let`: targets, values and hashes
## are the same. Blocks where that cannot hold keep the macro's expansion.

"""
    split_toplevel(mod, ex)

The top-level statement `ex` of a pipeline script loaded into `mod`, with a
`@pipeline` or `@targets` block (on its own or assigned to a name) run as one
statement per line. Any other statement, a block that cannot be split (see
[`split_block`](@ref)) and one with errors (which the macro then reports) are
returned unchanged.
"""
function split_toplevel(mod::Module, ex)
    name, call = Meta.isexpr(ex, :(=)) && ex.args[1] isa Symbol ?
        (ex.args[1], ex.args[2]) :
        (nothing, ex)
    Meta.isexpr(call, :macrocall) || return ex
    kind = block_macro(mod, call.args[1])
    kind === nothing && return ex
    args = call.args[3:end] # `args[2]` is the macro call's line
    isempty(args) && return ex
    split = try
        split_block(args[end], mod)
    catch e
        e isa InterruptException && rethrow()
        nothing
    end
    split === nothing && return ex
    code, fragment = split
    value = if kind === :pipeline
        keywords = try
            pipeline_keywords(args[1:(end - 1)])
        catch e
            e isa InterruptException && rethrow()
            return ex
        end
        pipeline_call(keywords, fragment)
    else
        length(args) == 1 || return ex
        fragment
    end
    return Expr(:toplevel, code..., name === nothing ? value : Expr(:(=), name, value))
end

"`:pipeline` or `:targets` if `name` (as written in `mod`) is that macro of Archer, else `nothing`."
function block_macro(mod::Module, name)
    owner, binding = if name isa Symbol
        (mod, name)
    elseif Meta.isexpr(name, :.) && length(name.args) == 2 && name.args[2] isa QuoteNode
        (resolve_module(mod, name.args[1]), name.args[2].value)
    else
        (nothing, nothing)
    end
    (
        owner === nothing || !(binding isa Symbol) || !latest_isdefined(owner, binding)
    ) && return nothing
    value = latest_getglobal(owner, binding)
    value === getglobal(@__MODULE__, Symbol("@pipeline")) && return :pipeline
    value === getglobal(@__MODULE__, Symbol("@targets")) && return :targets
    return nothing
end

"""
    split_block(block, mod)

Top-level statements that run the lines of `block` one at a time, and the code
of the resulting `Fragment`, or `nothing` if the block keeps the macro's single
`let`: when it assigns a variable more than once, or a line mentions a
variable assigned only later. (A closure in the single `let` sees the last value
of a variable, even one assigned after it; one statement cannot see what later
statements assign.)
"""
function split_block(block, mod::Module)
    Meta.isexpr(block, :block) || return nothing
    deprecations = Tuple{Symbol, Symbol}[]
    b = parse_block(block; deprecations)
    lines = [ex for ex in block.args if !(ex isa LineNumberNode)]
    assigned = map(assigned_names, b.items)
    all_assigned = reduce(vcat, assigned; init = Symbol[])
    allunique(all_assigned) || return nothing
    variables, declarations = gensym(:variables), gensym(:declarations)
    code = Any[
        Expr(:(=), variables, Expr(:call, GlobalRef(@__MODULE__, :BlockVariables))),
        Expr(:(=), declarations, Expr(:ref, GlobalRef(@__MODULE__, :Declaration))),
    ]
    context = (; variables, declarations, block = b, mod)
    defined = Symbol[]
    for (item, line, names) in zip(b.items, lines, assigned)
        pending = setdiff(all_assigned, defined, names)
        any(in(pending), appearance_order(line)) && return nothing
        bindings = Expr(
            :block,
            (Expr(:(=), v, Expr(:ref, variables, QuoteNode(v))) for v in defined)...
        )
        push!(code, item.line, line_code(item, names, bindings, context))
        append!(defined, names)
    end
    # Release block-local references from the top-level dict once all closures captured them.
    push!(code, Expr(:call, GlobalRef(Base, :empty!), variables))
    fragment = Expr(:call, GlobalRef(@__MODULE__, :Fragment), declarations)
    warn_deprecated_block_macros(deprecations)
    return code, fragment
end

"The variables of a block being run one line at a time, between its statements."
const BlockVariables = Dict{Symbol, Any}

# A variable assignment, saving what it binds for the lines after it.
function line_code(item::AssignLine, names, bindings::Expr, context)
    saves = [Expr(:(=), Expr(:ref, context.variables, QuoteNode(n)), n) for n in names]
    body = Expr(:block, Expr(:local, names...), item.ex, saves..., nothing)
    return Expr(:let, bindings, body)
end

# Any other line adds its declarations, as it does in the macro's `let`.
function line_code(item, names, bindings::Expr, context)
    acc = gensym(:declarations)
    body = Expr(
        :block,
        Expr(:(=), acc, Expr(:ref, GlobalRef(@__MODULE__, :Declaration))),
        item_code(item, acc, Block[context.block], context.mod),
        acc,
    )
    return Expr(
        :call,
        GlobalRef(Base, :append!),
        context.declarations,
        Expr(:let, bindings, body),
    )
end

@testmodule MacroFixtures begin
    using Archer
    export same_graph

    same_graph(p, q) = p.order == q.order &&
        [t.deps for t in p.targets] == [t.deps for t in q.targets] &&
        [t.name for t in p.targets] == [t.name for t in q.targets] &&
        p.graph.fadjlist == q.graph.fadjlist
end

@testitem "a macro pipeline matches the equivalent target() pipeline" setup = [
    MacroFixtures,
    JETChecks,
] begin
    fit(a, b) = a * b
    p = @pipeline begin
        @target raw = 10
        @target clean = raw + 1
        @target other = 5
        @target model = fit(clean, other) cue = :always
    end
    q = assemble_pipeline(
        target(:raw, () -> 10),
        target(:clean, raw -> raw + 1),
        target(:other, () -> 5),
        target(:model, (clean, other) -> 1; cue = :always),
    )
    @test same_graph(p, q)
    @test p.order == [:raw, :clean, :other, :model]
    @test Archer.get_target(p, :model).cue == :always
    @test Archer.get_target(p, :model).deps == [:clean, :other]
    @test Archer.get_target(p, :clean).deps == [:raw]
    block = quote
        @target raw = 10
        scale = 2
        @target model = fit(raw, scale) cue = :always
    end
    @test_call Archer.fragment_code(block, @__MODULE__, "@pipeline")
    @test_call Archer.split_toplevel(@__MODULE__, :(p = @pipeline seed = 1 $block))
    @test_call assemble_pipeline(
        @targets begin
            @target raw = 10
            @target model = fit(raw, 2)
        end
    )
end

@testitem "dependencies ignore field names, keywords and quoted code" setup = [
    MacroFixtures,
] begin
    f(x; alpha) = x
    g(x) = x
    p = @pipeline begin
        @target settings = (alpha = 1, depth = 2)
        @target alpha = 3
        @target model = settings.alpha + f(1; alpha = 2) + g(:alpha)
    end
    @test Archer.get_target(p, :model).deps == [:settings]
    @test Archer.get_target(p, :settings).deps == Symbol[]
end

@testitem "names an expression binds itself are not dependencies" begin
    summarize(x) = x
    p = @pipeline begin
        @target fit = 1
        @target data = 2
        @target fits = [1, 2]
        @target xs = [3, 4]
        @target local_names = (
            [summarize(fit) for fit in fits] .+ map(data -> data + 1, xs),
            let data = 5
                data
            end,
            map(xs) do fit
                fit * 2
            end,
        )
        @target block_local = begin
            data = 3
            data + 1
        end
    end
    @test Archer.get_target(p, :local_names).deps == [:fits, :xs]
    @test Archer.get_target(p, :block_local).deps == Symbol[]
end

@testitem "macros in an expression are expanded to find its dependencies" begin
    p = @pipeline begin
        @target x = [1, 2]
        @target y = @. x + 1
        @target z = @show(y)
    end
    @test Archer.get_target(p, :y).deps == [:x]
    @test Archer.get_target(p, :z).deps == [:y]
end

@testitem "a name that is neither a target nor defined is an error with its line" begin
    m = Module(:Typos)
    Core.eval(m, :(using Archer))
    @test_throws "uses `cleen`, which is neither a target nor defined" Core.eval(
        m,
        :(
            @pipeline begin
                @target clean = 1
                @target model = cleen + 1
            end
        ),
    )
    @test_throws "did you mean `clean`" Core.eval(
        m,
        :(
            @pipeline begin
                @target clean = 1
                @target model = cleen + 1
            end
        ),
    )
end

@testitem "a target name declared more than once is an error with its lines" begin
    m = Module(:Duplicates)
    Core.eval(m, :(using Archer))
    duplicated(ex) = try
        Core.eval(m, ex)
        ""
    catch e
        e isa Archer.PipelineError ? e.msg : rethrow()
    end
    # declared twice, whether or not another target refers to it
    for block in (
            :(
                begin
                    @target a = 1
                    @target a = 2
                end
            ),
            :(
                begin
                    @target a = 1
                    @target b = a + 1
                    @target a = 2
                end
            ),
        )
        msg = duplicated(:(@pipeline $block))
        @test startswith(msg, "duplicate target name `a` (declared at ")
        @test occursin(r":\d+ and .*:\d+\)", msg)
        @test occursin("declared only once", msg)
    end
    # in another fragment, as a target(), from a @map_targets or from a @replicate_targets
    Core.eval(
        m,
        :(
            inner() = @targets begin
                @target a = 2
            end
        ),
    )
    @test startswith(
        duplicated(
            :(
                @pipeline begin
                    @target a = 1
                    inner()
                    @target b = a
                end
            ),
        ),
        "duplicate target name `a`",
    )
    @test startswith(
        duplicated(
            :(
                @pipeline begin
                    inner()
                    inner()
                end
            ),
        ),
        "duplicate target name `a`",
    )
    @test startswith(
        duplicated(
            :(
                @pipeline begin
                    target(:a, () -> 1)
                    @target a = 2
                end
            ),
        ),
        "duplicate target name `a`",
    )
    @test startswith(
        duplicated(
            :(
                @pipeline begin
                    @map_targets((p = 1, q = 2)) do v
                        @target a = v
                    end
                    @target a_p = 3
                end
            ),
        ),
        "duplicate target name `a_p`",
    )
    @test startswith(
        duplicated(
            :(
                @pipeline begin
                    @replicate_targets a = rand() batches = 2 reps = 2
                    @target a_batch = 1
                end
            ),
        ),
        "duplicate target name `a_batch`",
    )
    @test_throws "duplicate target name `a`" assemble_pipeline(
        target(:a, () -> 1),
        [target(:a, () -> 2)],
    )
end

@testitem "a target's own name means the function; other targets shadow functions" begin
    total(xs) = sum(xs)
    p = @pipeline begin
        @target xs = [1, 2]
        @target total = total(xs)
    end
    @test Archer.get_target(p, :total).deps == [:xs]
    @test_throws "calls `total`, which is both a target and a function" @pipeline begin
        @target xs = [1, 2]
        @target total = 3
        @target doubled = total(xs) * 2
    end
end

@testitem "fragments refer to each other's targets and splice into blocks" setup = [
    MacroFixtures,
] begin
    inputs = @targets begin
        @target raw = 10
    end
    models = @targets begin
        @target model = raw * 2
    end
    p = assemble_pipeline(models, inputs)
    @test Archer.get_target(p, :model).deps == [:raw]
    @test p.order == [:raw, :model]
    scale(k) = @targets begin
        @target scaled = model * k
    end
    q = @pipeline begin
        inputs
        models
        scale(3)
        target(:plain, scaled -> scaled + 1)
        @target summary = (scaled, plain)
    end
    @test [t.name for t in q.targets] == [:raw, :model, :scaled, :plain, :summary]
    @test Archer.get_target(q, :scaled).deps == [:model]
    @test Archer.get_target(q, :summary).deps == [:scaled, :plain]
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(q; store, root = dir, io = devnull)
        @test read_target(:summary; store) == (60, 61)
    end
end

@testitem "variables of a block and of an enclosing function are captured and hashed" begin
    using Archer: command_hash
    scaled(k) = @targets begin
        offset = 1
        @target x = k + offset
    end
    command(k) = only(assemble_pipeline(scaled(k)).targets)
    @test command(2).deps == Symbol[]
    @test command(2).f() == 3
    @test command_hash(command(2)) == command_hash(command(2))
    @test command_hash(command(2)).hash != command_hash(command(3)).hash
    m = Module(:Shadowing)
    Core.eval(m, :(using Archer))
    @test_throws "both a variable of this block and a target" Core.eval(
        m,
        :(
            @targets begin
                x = 1
                @target x = 2
            end
        ),
    )
end

@testitem "@target is only valid inside @targets, and blocks report bad lines" begin
    m = Module(:MacroErrors)
    Core.eval(m, :(using Archer))
    @test_throws "inside @targets or @pipeline" Core.eval(m, :(@target a = 1))
    @test_throws "expected `@target name = expression`" Core.eval(
        m,
        :(
            @pipeline begin
                @target 1 + 2
            end
        ),
    )
    @test_throws "accepts targets, @targets fragments" Core.eval(
        m,
        :(
            @pipeline begin
                5
            end
        ),
    )
    @test_throws "define functions outside" Core.eval(
        m,
        :(
            @pipeline begin
                f(x) = x
            end
        ),
    )
    @test_throws "expected an option" Core.eval(
        m,
        :(
            @pipeline begin
                @target a = 1 colour = :red
            end
        ),
    )
    @test_throws "begin ... end" Core.eval(m, :(@pipeline 5))
    @test_throws "begin ... end" Core.eval(m, :(@targets 5))
    @test_throws "write `@target`, not `Archer.@target`, inside @pipeline/@targets" Core.eval(
        m,
        Meta.parse("@pipeline begin\n    Archer.@target a = 1\nend"),
    )
    @test_throws "write `@replicate_targets`, not `Archer.@replicate_targets`, inside @pipeline/@targets" Core.eval(
        m,
        Meta.parse("@pipeline begin\n    Archer.@replicate_targets a = 1 batches = 1 reps = 1\nend"),
    )
    @test_throws "write `@quarto_target`, not `Archer.@quarto_target`, inside @pipeline/@targets" Core.eval(
        m,
        Meta.parse("@pipeline begin\n    Archer.@quarto_target \"report.qmd\"\nend"),
    )
    @test_throws "write `@map_targets`, not `Archer.@map_targets`, inside @pipeline/@targets" Core.eval(
        m,
        Meta.parse("@targets begin\n    Archer.@map_targets([1, 2]) do x\n        @target a = x\n    end\nend"),
    )
end

@testitem "macro pipelines build, and editing one line rebuilds only its descendants" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(clean; note = "") = """
        helper(x) = x * 2
        $note
        p = @pipeline begin
            @target raw = 10
            @target clean = $clean
            @target model = helper(clean)
            @target other = raw - 1
        end
        """
        @test build_source(code("raw + 1"), dir).built == [:raw, :clean, :model, :other]
        @test read_values(dir, :model) == (22,)
        @test isempty(
            build_source(code("raw  +  1"; note = "# moved down a line\n"), dir).built,
        )
        s = build_source(code("raw + 2"), dir)
        @test s.built == [:clean, :model]
        @test s.skipped == [:raw, :other]
    end
end

@testitem "macro targets follow the user code their expressions call" setup = [
    CodeFixtures,
] begin
    code(h2) = """
    h2(x) = $h2
    h1(x) = h2(x) * 2
    p = @pipeline begin
        @target a = h1(1)
    end
    t = only(p.targets)
    """
    base, _ = reach(code("x + 1"))
    @test reach(code("x + 1"))[1] == base
    @test reach(code("x + 2"))[1] != base
end

@testitem "macro pipelines support options and track" setup = [
    SourceFixtures,
    FileFixtures,
] begin
    mktempdir() do dir
        write_files(dir, "a.txt" => "123", "b.txt" => "45")
        code = """
        p = @pipeline track = [] begin
            @target inputs = ["a.txt", "b.txt"]  format = :file
            @target sizes = filesize(inputs)  pattern = inputs
            @target total = sum(sizes)
        end
        """
        s = build_source(code, dir)
        @test length(s.branches[:sizes]) == 2
        @test read_values(dir, :total) == (5,)
    end
    p = @pipeline seed = 3 begin
        @target a = 1 seed = 7
    end
    @test p.seed == 3 && p.targets[1].seed == 7
end

@testitem "errors in a macro target point at its line" setup = [SourceFixtures] begin
    mktempdir() do dir
        m, path = load_source(
            """
        p = @pipeline begin
            @target fine = 1
            @target bad = error("boom")
        end
        """;
            dir,
        )
        p = Base.invokelatest(getproperty, m, :p)
        f = Archer.get_target(p, :bad).f
        frames = try
            Base.invokelatest(f)
            Any[]
        catch
            stacktrace(catch_backtrace())
        end
        @test any(fr -> endswith(String(fr.file), "src.jl") && fr.line == 3, frames)
    end
end

@testitem "@quarto_target declares reports inside @pipeline" setup = [MacroFixtures] begin
    mktempdir() do dir
        report = joinpath(dir, "report.qmd")
        summary = joinpath(dir, "summary.qmd")
        write(report, "```{julia}\nread_target(:n)\n```\n")
        write(summary, "`{julia} read_target(:report)`\n")
        m = Module(:QuartoMacro)
        Core.eval(m, :(using Archer))
        p = Core.eval(
            m,
            :(
                @pipeline begin
                    @target n = 1
                    @quarto_target report = $report cue = :always
                    @quarto_target $summary quiet = false
                    @target size = length(report)
                end
            ),
        )
        @test !Archer.get_target(p, :summary).f.quiet
        @test Archer.get_target(p, :report).f.quiet
        q = assemble_pipeline(
            target(:n, () -> 1),
            quarto_target(:report, report; cue = :always),
            quarto_target(:summary, summary),
            target(:size, report -> length(report)),
        )
        @test same_graph(p, q)
        @test Archer.get_target(p, :report).cue == :always
        @test Archer.get_target(p, :summary).deps == [:report]
        @test Archer.get_target(p, :size).deps == [:report]
        @test_throws "inside @targets or @pipeline" Core.eval(m, :(@quarto_target r = $report))
        @test_throws "expected `@quarto_target name" Core.eval(
            m,
            :(
                @pipeline begin
                    @quarto_target 1 + 2
                end
            ),
        )
        @test_throws "expected an option" Core.eval(
            m,
            :(
                @pipeline begin
                    @quarto_target r = $report 5
                end
            ),
        )
    end
end

@testitem "@quarto_project declares Quarto projects inside @pipeline" setup = [MacroFixtures] begin
    mktempdir() do dir
        docs = joinpath(dir, "docs")
        book = joinpath(dir, "book")
        mkpath(docs)
        mkpath(book)
        write(joinpath(docs, "_quarto.yml"), "project:\n  type: website\n")
        write(joinpath(docs, "index.qmd"), "```{julia}\nread_target(:n)\n```\n")
        write(joinpath(book, "_quarto.yml"), "project:\n  type: book\n")
        write(joinpath(book, "index.qmd"), "`{julia} read_target(:site)`\n")
        m = Module(:QuartoProjectMacro)
        Core.eval(m, :(using Archer))
        p = Core.eval(
            m,
            :(
                @pipeline begin
                    @target n = 1
                    @quarto_project site = $docs cue = :always
                    @quarto_project $book quiet = false
                    @target size = length(site)
                end
            ),
        )
        @test !Archer.get_target(p, :book).f.quiet
        @test Archer.get_target(p, :site).f.quiet
        q = assemble_pipeline(
            target(:n, () -> 1),
            quarto_project(:site, docs; cue = :always),
            quarto_project(:book, book),
            target(:size, site -> length(site)),
        )
        @test same_graph(p, q)
        @test Archer.get_target(p, :site).cue == :always
        @test Archer.get_target(p, :book).deps == [:site]
        @test Archer.get_target(p, :size).deps == [:site]
        @test_throws "inside @targets or @pipeline" Core.eval(m, :(@quarto_project s = $docs))
        @test_throws "write `@quarto_project`, not `Archer.@quarto_project`, inside @pipeline/@targets" Core.eval(
            m,
            Meta.parse("@pipeline begin\n    Archer.@quarto_project \"docs\"\nend"),
        )
        @test_throws "expected `@quarto_project name" Core.eval(
            m,
            :(
                @pipeline begin
                    @quarto_project 1 + 2
                end
            ),
        )
        @test_throws "expected an option" Core.eval(
            m,
            :(
                @pipeline begin
                    @quarto_project s = $docs 5
                end
            ),
        )
    end
end

@testitem "@typst_target declares Typst documents inside @pipeline" setup = [MacroFixtures] begin
    mktempdir() do dir
        chart = joinpath(dir, "flowchart.typ")
        paper = joinpath(dir, "paper.typ")
        write(
            chart,
            """
            #import "@preview/archer:0.1.0"
            #let read-target = archer.connect(p => read(p, encoding: none))
            #let n = read-target("n", toml)
            """,
        )
        write(
            paper,
            """
            #import "@preview/archer:0.1.0"
            #let read-target = archer.connect(p => read(p, encoding: none))
            #read-target("chart", image)
            """,
        )
        m = Module(:TypstMacro)
        Core.eval(m, :(using Archer))
        p = Core.eval(
            m,
            :(
                @pipeline begin
                    @target n = Dict("k" => 1) format = :toml
                    @typst_target chart = $chart cue = :always
                    @typst_target $paper quiet = false
                    @target out_len = length(paper)
                end
            ),
        )
        @test !Archer.get_target(p, :paper).f.quiet
        @test Archer.get_target(p, :chart).f.quiet
        q = assemble_pipeline(
            target(:n, () -> Dict("k" => 1); format = :toml),
            typst_target(:chart, chart; cue = :always),
            typst_target(:paper, paper),
            target(:out_len, paper -> length(paper)),
        )
        @test same_graph(p, q)
        @test Archer.get_target(p, :chart).cue == :always
        @test Archer.get_target(p, :chart).deps == [:n]
        @test Archer.get_target(p, :paper).deps == [:chart]
        @test Archer.get_target(p, :out_len).deps == [:paper]
        @test_throws "inside @targets or @pipeline" Core.eval(m, :(@typst_target c = $chart))
        @test_throws "write `@typst_target`, not `Archer.@typst_target`, inside @pipeline/@targets" Core.eval(
            m,
            Meta.parse("@pipeline begin\n    Archer.@typst_target \"flowchart.typ\"\nend"),
        )
        @test_throws "expected `@typst_target name" Core.eval(
            m,
            :(
                @pipeline begin
                    @typst_target 1 + 2
                end
            ),
        )
        @test_throws "expected an option" Core.eval(
            m,
            :(
                @pipeline begin
                    @typst_target c = $chart 5
                end
            ),
        )
    end
end

@testitem "@target name from = ... imports as target(name; from) does" setup = [
    MacroFixtures,
] begin
    m = Module(:ImportMacro)
    Core.eval(m, :(using Archer))
    p = Core.eval(
        m,
        :(
            @pipeline begin
                @target clean from = :prep
                @target raw from = "/data/shared/prep" check = :recorded
                @target checked from = :prep check = :current
                @target fit = clean + raw + checked
            end
        ),
    )
    q = assemble_pipeline(
        target(:clean; from = :prep),
        target(:raw; from = "/data/shared/prep", check = :recorded),
        target(:checked; from = :prep, check = :current),
        target(:fit, (clean, raw, checked) -> clean + raw + checked),
    )
    @test same_graph(p, q)
    for name in (:clean, :raw, :checked)
        a, b = Archer.get_target(p, name), Archer.get_target(q, name)
        @test a.f == b.f
        @test a.format === :import
    end
    # options are expressions of the block, like any target's
    r = Core.eval(
        m,
        :(
            @pipeline begin
                source = :prep
                @target clean from = source
            end
        ),
    )
    @test Archer.get_target(r, :clean).f == Archer.get_target(q, :clean).f
    bad(line) = Core.eval(
        m,
        Expr(:macrocall, Symbol("@pipeline"), nothing, Expr(:block, line)),
    )
    @test_throws "or `@target name from = ...`" bad(:(@target clean))
    @test_throws "or `@target name from = ...`" bad(:(@target clean check = :current))
    @test_throws "an import takes only `from = ...` and `check = ...`" bad(
        :(@target clean from = :prep format = :jls),
    )
    @test_throws "check must be one of" bad(:(@target clean from = :prep check = :never))
    @test_throws "both a variable of this block and a target" Core.eval(
        m,
        :(
            @pipeline begin
                clean = 1
                @target clean from = :prep
            end
        ),
    )
end

@testitem "@map_targets matches map_targets: names, dependencies, order and groups" setup = [
    MacroFixtures,
] begin
    m = map_targets((:a, :b)) do k
        (
            target(:grid, () -> [1, 2]),
            target(:fit, (raw, grid) -> (k, raw, grid); pattern = :grid),
            target(:summary, fit -> fit),
        )
    end
    q = assemble_pipeline(target(:raw, () -> 1), m, combine_targets(:all, (xs...) -> xs, m.summary))
    p = @pipeline begin
        @target raw = 1
        @map_targets((:a, :b)) do k
            @target grid = [1, 2]
            @target fit = (k, raw, grid) pattern = grid
            @target summary = fit
        end
        @target all = Tuple(summary)
    end
    @test same_graph(p, q)
    @test p.groups == q.groups
    @test Archer.get_target(p, :fit_b).pattern == :grid_b
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        @test read_target(:all; store) == ([(:a, 1, 1), (:a, 1, 2)], [(:b, 1, 1), (:b, 1, 2)])
    end
end

@testitem "nested @map_targets with prefixes, and groups as nested NamedTuples" begin
    p = @pipeline begin
        @target mcmc = (; iterations = 10)
        @map_targets((seir = 1, staged = 2)) do model
            @map_targets((real = :real, synthetic = :synthetic); prefix = true) do source
                @target data = (model, source)
                @target tuning = data
                @map_targets(1:2) do k
                    @target chain = (tuning, k, mcmc.iterations)
                end
                @target fit = collect(chain)
            end
        end
        @target fits = fit
    end
    names = [t.name for t in p.targets]
    @test :real_chain_1_seir in names && :synthetic_fit_staged in names
    get(n) = Archer.get_target(p, n)
    @test get(:real_tuning_seir).deps == [:real_data_seir]
    @test get(:real_chain_1_seir).deps == [:real_tuning_seir, :mcmc]
    @test get(:real_fit_seir).deps == [:real_chain_1_seir, :real_chain_2_seir]
    @test get(:fits).deps ==
        [:real_fit_seir, :synthetic_fit_seir, :real_fit_staged, :synthetic_fit_staged]
    @test p.groups[:real_fit] == [:real_fit_seir, :real_fit_staged]
    @test p.groups[:real_chain_1] == [:real_chain_1_seir, :real_chain_1_staged]
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        fits = read_target(:fits; store)
        @test keys(fits) == (:seir, :staged)
        @test keys(fits.seir) == (:real, :synthetic)
        @test fits.staged.synthetic == [((2, :synthetic), 1, 10), ((2, :synthetic), 2, 10)]
    end
end

@testitem "a fragment spliced into a @map_targets refers to that branch's targets" begin
    mcmc_fit(; chains) = @targets begin
        @map_targets(1:chains) do k
            @target chain = data + k
        end
        @target fit = sum(chain)
    end
    p = @pipeline begin
        @map_targets((a = 10, b = 20)) do v
            (; scale) = (; scale = v)
            @target data = scale
            mcmc_fit(; chains = 2)
            target(:doubled, data -> 2data)
        end
    end
    @test Archer.get_target(p, :chain_1_a).deps == [:data_a]
    @test Archer.get_target(p, :doubled_b).deps == [:data_b]
    @test Archer.get_target(p, :fit_b).deps == [:chain_1_b, :chain_2_b]
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        @test read_target(:fit_a; store) == 23
        @test read_target(:fit_b; store) == 43
    end
end

@testitem "@map_targets: changing one value rebuilds only its branch" setup = [SourceFixtures] begin
    mktempdir() do dir
        code(lasso) = """
        p = @pipeline begin
            @target raw = 10
            @map_targets((ols = 1, lasso = $lasso)) do w
                @target fit = raw * w
                @target summary = fit + 1
            end
            @target all = sum(summary)
        end
        """
        @test build_source(code(2), dir).built ==
            [:raw, :fit_ols, :fit_lasso, :summary_ols, :summary_lasso, :all]
        @test read_values(dir, :all) == (32,)
        s = build_source(code(3), dir)
        @test s.built == [:fit_lasso, :summary_lasso, :all]
        @test read_values(dir, :all) == (42,)
    end
end

@testitem "@map_targets reports bad usage" begin
    m = Module(:MapErrors)
    Core.eval(m, :(using Archer))
    @test_throws "inside @targets or @pipeline" Core.eval(
        m,
        :(
            @map_targets(1:2) do k
                k
            end
        ),
    )
    @test_throws "expected `@map_targets(values" Core.eval(
        m,
        :(
            @targets begin
                @map_targets(1:2)
            end
        ),
    )
    @test_throws "options `names` and `prefix`" Core.eval(
        m,
        :(
            @targets begin
                @map_targets(1:2; suffix = true) do k
                    @target x = k
                end
            end
        ),
    )
    @test_throws "pass `names = ...`" Core.eval(
        m,
        :(
            @targets begin
                @map_targets(1:2; prefix = true) do k
                    @target x = k
                end
            end
        ),
    )
    @test_throws "is ambiguous" Core.eval(
        m,
        :(
            @pipeline begin
                @map_targets((:a, :b)) do k
                    @target x = k
                end
                @map_targets((:c, :d)) do k
                    @target x = k
                end
                @target y = x
            end
        ),
    )
end

@testitem "@replicate_targets matches replicate_targets and map_replicate_targets, with the same draws" setup = [
    MacroFixtures,
] begin
    p = @pipeline begin
        @target scale = 10
        @replicate_targets draws = scale * rand() batches = 2 reps = 3
        @target n = length(draws)
        @map_targets((a = 1, b = 100)) do mu
            @replicate_targets sim = mu + scale batches = 2 reps = 2
        end
    end
    q = assemble_pipeline(
        target(:scale, () -> 10),
        replicate_targets(:draws, scale -> scale * rand(); batches = 2, reps = 3),
        target(:n, draws -> length(draws)),
        map_replicate_targets(
            :sim,
            (mu, scale) -> mu + scale,
            (a = 1, b = 100);
            batches = 2,
            reps = 2,
        ),
    )
    @test same_graph(p, q)
    @test Archer.get_target(p, :sim_batches_b).deps == [:sim_batch_b, :scale]
    mktempdir() do dir
        function value_of(pipeline, name)
            store = joinpath(dir, string(objectid(pipeline)))
            make_targets(pipeline; store, root = dir, io = devnull)
            return read_target(name; store)
        end
        draws = value_of(p, :draws)
        @test length(draws) == 6 && allunique(draws)
        @test draws == value_of(q, :draws)
        @test value_of(p, :sim_b) == fill(110, 4)
    end
    m = Module(:RepErrors)
    Core.eval(m, :(using Archer))
    @test_throws "needs `batches = ...` and `reps = ...`" Core.eval(
        m,
        :(
            @targets begin
                @replicate_targets x = rand() batches = 2
            end
        ),
    )
    @test_throws "inside @targets or @pipeline" Core.eval(m, :(@replicate_targets x = 1))
end

@testitem "names a nested @map_targets gives resolve before enclosing suffixes are added" begin
    p = @pipeline begin
        @map_targets((seir = 1, staged = 2)) do model
            @map_targets((real = :real, synthetic = :synthetic); prefix = true) do source
                @target fit = (model, source)
            end
            @target campaign = real_fit
        end
        @target real_fits = real_fit
        @target one = synthetic_fit_staged
    end
    get(n) = Archer.get_target(p, n)
    @test get(:campaign_seir).deps == [:real_fit_seir]
    @test get(:real_fits).deps == [:real_fit_seir, :real_fit_staged]
    @test get(:one).deps == [:synthetic_fit_staged]
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        @test read_target(:real_fits; store) == (seir = (1, :real), staged = (2, :real))
        @test read_target(:campaign_staged; store) == (2, :real)
    end
end

@testitem "a loaded script runs top-level blocks a line at a time, with the same targets" begin
    using Archer:
        split_toplevel,
        load_pipeline,
        command_hash,
        code_hash,
        Discovery,
        user_roots
    script = """
    step(x, i) = x + i
    double(x) = 2x
    function scaled(factor)
        return @targets begin
            @target scaled = step(base, factor)
        end
    end
    part = @targets begin
        @target extra = step(base, 2)
    end
    p = @pipeline seed = 3 begin
        offset = 10
        @target base = 1
        @target shifted = step(base, offset)
        @target grid = [1, 2, 3]
        @target per_grid = step(grid, base)  pattern = grid
        @map_targets((low = 1, high = 2)) do k
            @target arm = double(step(shifted, k + offset))
        end
        @target arms_total = sum(arm)
        @replicate_targets sims = rand() + base  batches = 2  reps = 3
        scaled(5)
        part
    end
    """
    mktempdir() do dir
        path = joinpath(dir, "_targets.jl")
        write(path, script)
        # the same module name as `load_pipeline`'s, which code hashes record
        m = Module(:ArcherScript)
        Core.eval(m, :(using Archer))
        plain = Base.include(m, path)
        split = load_pipeline(path)
        summary(p) = (
            d = Discovery(user_roots(dir, p.track));
            [(t.name, t.deps, command_hash(t).hash, code_hash(d, t)) for t in p.targets]
        )
        @test length(split.targets) == 12
        @test summary(split) == summary(plain)
        @test split.seed == plain.seed == 3

        statements = filter(x -> !(x isa LineNumberNode), Meta.parseall(script).args)
        @test !Meta.isexpr(split_toplevel(m, statements[3]), :toplevel) # a function
        @test Meta.isexpr(split_toplevel(m, statements[4]), :toplevel)  # @targets
        @test Meta.isexpr(split_toplevel(m, statements[5]), :toplevel)  # @pipeline
        qualified = Meta.parse("Archer.@pipeline begin\n@target a = 1\nend")
        @test Meta.isexpr(split_toplevel(m, qualified), :toplevel)
    end
end

@testitem "property: a block run a line at a time declares what the macro does" setup = [
    Properties,
] begin
    using Archer:
        split_toplevel,
        load_pipeline,
        command_hash,
        code_hash,
        Discovery,
        user_roots

    # A line of a `@pipeline` block: a target, a variable, a variable assigned
    # again (which keeps the block from being split) or a `@map_targets`. Lines refer to
    # targets and variables of earlier lines, picked by `refs`.
    line = @composed (
        kind = Data.SampledFrom([
            :target,
            :target,
            :target,
            :variable,
            :variable,
            :map,
            :reassign,
        ]),
        refs = Data.Vectors(Data.Integers(1, 9); max_size = 3),
        literal = Data.Integers(1, 9),
        calls = Data.Booleans(),
        always = Data.Booleans(),
    ) -> (; kind, refs, literal, calls, always)

    pick(pool, refs) = isempty(pool) ?
        String[] :
        unique(pool[mod1(r, length(pool))] for r in refs)
    "The script, the dependencies each plain target should have, and whether any variable is assigned again."
    function render(lines)
        targets, variables = ["base"], String[]
        code, deps, reassigned = ["    @target base = 1"], Dict(:base => Symbol[]), false
        for (i, l) in enumerate(lines)
            if l.kind === :target
                used = pick([targets; variables], l.refs)
                expr = join([used; string(l.literal)], " + ")
                l.calls && (expr = "step($expr, $(l.literal))")
                push!(code, "    @target t$i = $expr" * (l.always ? " cue = :always" : ""))
                deps[Symbol(:t, i)] = Symbol.(filter(in(targets), used))
                push!(targets, "t$i")
            elseif l.kind === :map
                over = first(pick(targets, l.refs), 1)
                push!(
                    code,
                    "    @map_targets((low = $(l.literal), high = $(l.literal + 1))) do k",
                    "        @target t$i = step($(join([over; "0"], " + ")), k)",
                    "    end",
                )
            elseif l.kind === :reassign && !isempty(variables)
                v = only(pick(variables, [l.literal]))
                push!(code, "    $v = $v + $(l.literal)")
                reassigned = true
            else
                push!(
                    code,
                    "    v$i = " *
                        join([pick(variables, l.refs); string(l.literal)], " + "),
                )
                push!(variables, "v$i")
            end
        end
        script = "step(x, i) = x + i\np = @pipeline begin\n" * join(code, "\n") * "\nend\n"
        return script, deps, reassigned
    end

    "Each target's name, dependencies, command hash and code hash."
    describe(p, dir) = (
        d = Discovery(user_roots(dir, p.track));
        [(t.name, t.deps, command_hash(t).hash, code_hash(d, t)) for t in p.targets]
    )

    report = @check config = check_config(;
        max_examples = 60,
    ) rng = property_rng() function split_blocks_declare_the_same(lines = sized(line, 6))
        script, deps, reassigned = render(lines)
        dir = mktempdir()
        path = joinpath(dir, "_targets.jl")
        write(path, script)
        # the same module name as `load_pipeline`'s, which code hashes record
        m = Module(:ArcherScript)
        Core.eval(m, :(using Archer))
        whole = Base.include(m, path)
        split = load_pipeline(path)
        statement = last(filter(x -> !(x isa LineNumberNode), Meta.parseall(script).args))
        Meta.isexpr(split_toplevel(m, statement), :toplevel) == !reassigned || return false
        describe(split, dir) == describe(whole, dir) || return false
        return all(n -> Set(Archer.get_target(split, n).deps) == Set(deps[n]), keys(deps))
    end
    @test check_result(report).holds
end

@testitem "blocks whose variables a line at a time would change are not split" begin
    using Archer: split_toplevel, load_pipeline
    m = Module()
    Core.eval(m, :(using Archer))
    unsplit(code) = !Meta.isexpr(split_toplevel(m, Meta.parse(code)), :toplevel)
    reassigned = """
    @pipeline begin
        d = "a"
        @target x = d
        d = "b"
        @target y = d
    end
    """
    @test unsplit(reassigned)
    @test unsplit("@pipeline begin\n@target x = d\nd = 1\nend")  # assigned after use
    @test unsplit("@pipeline bad = 1 begin\n@target x = 1\nend") # the macro reports it
    @test unsplit("@pipeline 5")
    @test unsplit("assemble_pipeline(target(:x, () -> 1))")
    mktempdir() do dir
        path = joinpath(dir, "_targets.jl")
        write(path, reassigned)
        store = joinpath(dir, "_targets")
        make_targets(load_pipeline(path); store, root = dir, io = devnull)
        # closures in a block see a variable's last value
        @test read_target(:x; store) == read_target(:y; store) == "b"
    end
end

@testitem "deprecated block keywords (@map, @rep, @quarto) still work with a deprecation warning" setup = [
    MacroFixtures,
] begin
    mktempdir() do dir
        report = joinpath(dir, "report.qmd")
        write(report, "```{julia}\nread_target(:a)\n```\n")
        m = Module(:DeprecatedBlockKeywords)
        Core.eval(m, :(using Archer))
        p_new = Core.eval(
            m,
            :(
                @pipeline begin
                    @target a = 1
                    @map_targets((x = 1, y = 2)) do v
                        @target doubled = a + v
                    end
                    @replicate_targets draws = rand() batches = 1 reps = 2
                    @quarto_target report = $report
                end
            ),
        )
        p_old = @test_deprecated Core.eval(
            m,
            :(
                @pipeline begin
                    @target a = 1
                    @map((x = 1, y = 2)) do v
                        @target doubled = a + v
                    end
                    @rep draws = rand() batches = 1 reps = 2
                    @quarto report = $report
                end
            ),
        )
        @test same_graph(p_old, p_new)
        @test_throws "write `@map_targets`, not `Archer.@map`, inside @pipeline/@targets" Core.eval(
            m,
            Meta.parse("@targets begin\n    Archer.@map([1, 2]) do x\n        @target a = x\n    end\nend"),
        )
        @test_throws "write `@replicate_targets`, not `Archer.@rep`, inside @pipeline/@targets" Core.eval(
            m,
            Meta.parse("@pipeline begin\n    Archer.@rep a = 1 batches = 1 reps = 1\nend"),
        )
        @test_throws "write `@quarto_target`, not `Archer.@quarto`, inside @pipeline/@targets" Core.eval(
            m,
            Meta.parse("@pipeline begin\n    Archer.@quarto \"report.qmd\"\nend"),
        )

        # Top-level split block in a script warns once per deprecated keyword
        split_script = joinpath(dir, "_split.jl")
        write(
            split_script,
            """
            @pipeline begin
                @target a = 1
                @map((x = 1, y = 2)) do v
                    @target doubled = a + v
                end
                @rep draws = rand() batches = 1 reps = 2
                @quarto report = $(repr(report))
            end
            """,
        )
        p_split = @test_logs(
            (:warn, r"@map.*@map_targets"),
            (:warn, r"@rep.*@replicate_targets"),
            (:warn, r"@quarto.*@quarto_target"),
            min_level = Base.CoreLogging.Warn,
            Archer.load_pipeline(split_script),
        )
        @test same_graph(p_split, p_new)

        # Unsplit top-level block (reassigned variable) still warns only once (not twice)
        unsplit_script = joinpath(dir, "_unsplit.jl")
        write(
            unsplit_script,
            """
            @pipeline begin
                d = 1
                @target a = d
                d = 2
                @map((x = 1, y = 2)) do v
                    @target doubled = a + v + d
                end
            end
            """,
        )
        p_unsplit = @test_logs(
            (:warn, r"@map.*@map_targets"),
            min_level = Base.CoreLogging.Warn,
            Archer.load_pipeline(unsplit_script),
        )
        @test length(p_unsplit.targets) == 3
    end
end
