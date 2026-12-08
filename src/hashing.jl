"""
    CommandHash(hash, kind)

Hash of a target's own code. `kind` records how it was obtained: `:source`
(from the parsed definition, stable across Julia versions), `:lowered` (from
lowered code, which is Julia-version dependent) or `:unknown` (`hash` is
`nothing`; the target must always be rebuilt).
"""
struct CommandHash
    hash::Union{Nothing, String}
    kind::Symbol
end

"""
    method_hash(m::Method)

Hash of a single method: its definition if it can be found, else its lowered
code, in which references to generated functions are replaced by what those
functions do (`stable_lowered`).
"""
method_hash(m::Method) = method_hash(m, Set{Method}())

function method_hash(m::Method, visiting::Set{Method})
    exprs = method_source(m)
    exprs === nothing || return CommandHash(canonical_hash(without_display(exprs)), :source)
    lowered = lowered_source(m)
    lowered === nothing && return CommandHash(nothing, :unknown)
    push!(visiting, m)
    try
        return CommandHash(
            canonical_hash(stable_lowered(lowered, visiting, definition_hashes)),
            :lowered,
        )
    finally
        delete!(visiting, m)
    end
end

"""
    stable_lowered(x, visiting, hash_methods)

Lowered code `x` with every reference to a generated function (keyword body,
anonymous function, closure) replaced by its stable name and
`hash_methods(ref, visiting)`, the hashes of its methods. Their names carry
module-wide counters (`stable_name`), so the reference identifies the function
by content instead. `visiting` holds the methods being hashed, so that
recursion stops at its own name.
"""
stable_lowered(x, visiting, hash_methods) = x
# Slot names include generated names too (a keyword body's `#self#` is `#f#12`).
stable_lowered(x::Symbol, visiting, hash_methods) = stable_name(x)
stable_lowered(x::Expr, visiting, hash_methods) = Expr(
    x.head,
    (stable_lowered(a, visiting, hash_methods) for a in x.args)...
)
stable_lowered(x::Tuple, visiting, hash_methods) = map(
    a -> stable_lowered(a, visiting, hash_methods),
    x,
)
stable_lowered(x::Core.ReturnNode, visiting, hash_methods) = isdefined(x, :val) ?
    Core.ReturnNode(stable_lowered(x.val, visiting, hash_methods)) :
    x
stable_lowered(x::Core.GotoIfNot, visiting, hash_methods) = Core.GotoIfNot(
    stable_lowered(x.cond, visiting, hash_methods),
    x.dest,
)
# Keep the element type, which is part of the encoding, unless a replacement needs `Any`.
function stable_lowered(x::AbstractVector, visiting, hash_methods)
    y = Any[stable_lowered(a, visiting, hash_methods) for a in x]
    return all(v -> v isa eltype(x), y) ? convert(Vector{eltype(x)}, y) : y
end
function stable_lowered(x::GlobalRef, visiting, hash_methods)
    name = stable_name(x.name)
    name === x.name && return x
    return (GlobalRef(x.mod, name), hash_methods(x, visiting))
end

"Hashes of the methods of the generated function `ref` names, by definition where it can be found (`method_hash`)."
definition_hashes(ref::GlobalRef, visiting) = sort!([
    m in visiting ? "recursive" : something(method_hash(m, visiting).hash, "")
    for m in generated_methods(ref)
])

"""
    lowered_fingerprint(m::Method)

Hash of what `m` runs: its lowered code, with the generated functions it refers
to (including closures with captured types) fingerprinted the same way, never
by their definitions. Unlike `method_hash`, it does not depend on where the
definitions are now, so it tells whether two methods made by different
evaluations of one definition do the same thing. Lowered code depends on the
Julia version, so fingerprints are only compared within a session.
"""
lowered_fingerprint(m::Method) = lowered_fingerprint(m, Set{Method}())
function lowered_fingerprint(m::Method, visiting::Set{Method})
    lowered = lowered_source(m)
    lowered === nothing && return ""
    push!(visiting, m)
    try
        return canonical_hash(stable_lowered(lowered, visiting, lowered_hashes))
    finally
        delete!(visiting, m)
    end
end

lowered_hashes(ref::GlobalRef, visiting) = sort!([
    m in visiting ? "recursive" : lowered_fingerprint(m, visiting)
    for m in closure_methods(ref)
])

# A closure's fields are named after the generated functions it captured
# (`getfield(#self#, :#f#12)`), so fingerprints strip counters from quoted names
# too. Definition hashes keep them, as they always have, so recorded hashes stay
# valid.
stable_lowered(x::QuoteNode, visiting, ::typeof(lowered_hashes)) = QuoteNode(stable_lowered(
    x.value,
    visiting,
    lowered_hashes,
))

"""
Methods of the generated function or closure type `ref` names, as
`generated_methods`, but also for closure types with parameters (closures whose
captured variables have concrete types), which `generated_methods` leaves out.
"""
function closure_methods(ref::GlobalRef)
    latest_isdefined(ref.mod, ref.name) || return Method[]
    f = latest_getglobal(ref.mod, ref.name)
    f isa Function && return collect(methods(f))
    (f isa Type && is_generated_function_type(Base.unwrap_unionall(f))) || return Method[]
    matches = Base._methods_by_ftype(Tuple{f, Vararg{Any}}, -1, Base.get_world_counter())
    matches isa AbstractVector || return Method[]
    return Method[match.method for match in matches]
end

"""
Methods of the generated function `ref` names: a keyword body or anonymous
function (a function object), or a closure type (its call methods). Empty if
the name is no longer defined.
"""
function generated_methods(ref::GlobalRef)
    latest_isdefined(ref.mod, ref.name) || return Method[]
    f = latest_getglobal(ref.mod, ref.name)
    f isa Function && return collect(methods(f))
    is_generated_function_type(f) || return Method[]
    matches = Base._methods_by_ftype(Tuple{f, Vararg{Any}}, -1, Base.get_world_counter())
    matches isa AbstractVector || return Method[]
    return Method[match.method for match in matches]
end

# A closure is an object whose fields are its captured variables. Named
# functions are followed by recursive discovery, so only their type is recorded;
# generated ones are recorded by what they do (see `write_closure`).
captured_value(x::Core.Box) = captured_value(x.contents)
captured_value(x::Function) = is_generated_function_type(typeof(x)) ?
    x :
    type_string(typeof(x))
captured_value(x) = x

# By name: the order of a closure's fields is up to lowering, and differs, for
# example, between a block's macro expansion and the same block run a line at a
# time.
function closure_captures(f)
    nfields(f) == 0 && return ()
    names = sort!(collect(fieldnames(typeof(f))))
    return Tuple(n => captured_value(getfield(f, n)) for n in names)
end
# A `@target`'s variables from enclosing scopes (such as a `@map` argument) are
# captured by its body or, when the target might have named a target instead,
# by its scope.
closure_captures(c::MacroCommand) = (closure_captures(c.body), closure_captures(c.scope))
closure_captures(r::RepCommand) = (closure_captures(r.command), r.reps)

# Whether a target stores files or an object. (Recorded as `:jld2` for objects so
# that hashes from before storage formats existed stay valid; the storage format
# itself is tracked separately, as `:format_changed`.)
target_kind(t::Target) = is_external(t) ? t.format : :jld2

"""
    command_hash(t::Target)

Hash of the target's function (or of its macro-captured source) together with
the values its closure captured, so that loop-generated targets that share one
source text are still told apart.
"""
function command_hash(t::Target)
    # an import has no code: what it is, is where it reads from
    t.f isa Import &&
        return CommandHash(canonical_hash((:import, string(t.f.from), t.f.check)), :source)
    own = t.source === nothing ?
        method_hash(single_method(t.f, t.name)) :
        CommandHash(canonical_hash(without_display(t.source)), :source)
    own.hash === nothing && return own
    return CommandHash(
        canonical_hash((own.hash, closure_captures(t.f), target_kind(t), t.pattern)),
        own.kind,
    )
end

## Code that only shows progress
##
## Showing progress does not change what a target computes, so code that only
## does that is left out of what is hashed, both in a target's own code and in
## the functions it calls: adding, removing or changing it rebuilds nothing.
## That is a keyword argument whose value makes a progress display
## (`progress = tar_reporter(n)`, `backend = TermBackend()`), and a progress
## macro, hashed as the code it wraps (`@showprogress for ...` as the loop).
## Plain values such as `progress = false` still count: only the function they
## are passed to knows whether they change its result. The `display_only`
## preference names more functions and macros to treat this way. (Code hashed
## from lowered code, without a source, still includes all of it.)

"Functions whose calls only make a progress display: Archer's, and MCMCProgress.jl's backends."
const DISPLAY_CALLS = (
    :tar_reporter,
    :tar_mcmc_reporter,
    :TermBackend,
    :PlainTextBackend,
    :ProgressLoggingBackend,
)

"Macros that only show the progress of the code they wrap (ProgressMeter.jl, ProgressLogging.jl)."
const PROGRESS_MACROS = (
    Symbol("@showprogress"),
    Symbol("@progress"),
    Symbol("@withprogress"),
)

"Macros that only report progress, as a statement of their own (ProgressLogging.jl)."
const REPORT_MACROS = (Symbol("@logprogress"),)

"The names of the functions and macros that only show progress."
struct DisplayNames
    calls::Set{Symbol}           # whose calls, passed as keyword arguments, make a display
    progress_macros::Set{Symbol} # hashed as the code they wrap
end

"""
    display_names(extra = display_only_preference())

The built-in names of code that only shows progress, with the `extra` names of
functions and macros (starting with `@`), qualified or not.
"""
function display_names(extra = display_only_preference())
    names = Symbol.(last.(split.(extra, '.')))
    is_macro(n) = startswith(string(n), "@")
    return DisplayNames(
        union(Set(DISPLAY_CALLS), filter(!is_macro, names)),
        union(Set(PROGRESS_MACROS), filter(is_macro, names)),
    )
end

"""
The `display_only` preference of Archer: names of more functions, and of macros
(starting with `@`), that only show progress, so that a build leaves them out of
hashes as it does `tar_reporter` and `@showprogress`.
"""
display_only_preference() =
    check_display_only(Preferences.load_preference(@__MODULE__, "display_only", String[]))

function check_display_only(names)
    names isa AbstractVector &&
        all(n -> n isa AbstractString && !isempty(n), names) &&
        return String.(names)
    throw(ArgumentError(
        "the `display_only` preference of Archer must be a list of function or macro " *
            "names, such as [\"lab_progress\", \"@lab_showprogress\"], got `$(repr(names))`",
    ))
end

"`x` without the code in it that only shows progress."
without_display(x, names::DisplayNames = display_names()) = x
without_display(xs::AbstractVector, names::DisplayNames = display_names()) = map(
    x -> without_display(x, names),
    xs,
)
function without_display(x::Expr, names::DisplayNames = display_names())
    x.head === :macrocall &&
        macro_name(x) in names.progress_macros &&
        return without_display(wrapped_code(x), names)
    x.head === :macrocall && macro_name(x) in REPORT_MACROS && return nothing
    args = Any[]
    for a in x.args
        display_keyword(a, names) && continue
        x.head === :block &&
            a isa Expr &&
            a.head === :macrocall &&
            macro_name(a) in REPORT_MACROS &&
            continue
        stripped = without_display(a, names)
        # `f(a; progress = tar_reporter(n))` becomes `f(a)`, not `f(a;)`
        emptied = stripped isa Expr &&
            stripped.head === :parameters &&
            isempty(stripped.args) &&
            !isempty(a.args)
        emptied || push!(args, stripped)
    end
    return Expr(x.head, args...)
end

"The name of the macro `x` calls, qualified or not (`@showprogress`), if it can tell."
function macro_name(x::Expr)::Union{Nothing, Symbol}
    name = x.args[1]
    name isa Symbol && return name
    name isa GlobalRef && return name.name
    if name isa Expr && name.head === :. && last(name.args) isa QuoteNode
        value = last(name.args).value
        value isa Symbol && return value
    end
    return nothing
end

"""
The code a progress macro wraps: its last argument, so that
`@withprogress name = "fit" begin loop end` is hashed as `loop`.
"""
function wrapped_code(x::Expr)
    args = filter(a -> !(a isa LineNumberNode), x.args[2:end])
    isempty(args) && return x
    code = last(args)
    if code isa Expr && code.head === :block
        statements = filter(a -> !(a isa LineNumberNode), code.args)
        length(statements) == 1 && return only(statements)
    end
    return code
end

display_keyword(a, names::DisplayNames) = a isa Expr &&
    a.head === :kw &&
    length(a.args) == 2 &&
    display_value(a.args[2], names)

"Whether `x` only makes a progress display: a call to one, or a tuple of them."
display_value(x, ::DisplayNames) = false
function display_value(x::Expr, names::DisplayNames)
    x.head === :do && return display_value(x.args[1], names) # tar_reporter(n) do e ... end
    x.head === :call && return called_name(x.args[1]) in names.calls
    x.head === :tuple &&
        return !isempty(x.args) && all(a -> display_value(a, names), x.args)
    return false
end

"The name of the function a call calls, qualified or not, if it can tell."
called_name(f::Symbol) = f
called_name(f::GlobalRef) = f.name
function called_name(f::Expr)::Union{Nothing, Symbol}
    f.head === :. && last(f.args) isa QuoteNode || return nothing
    value = last(f.args).value
    return value isa Symbol ? value : nothing
end
called_name(f) = nothing

## Values and files

"""
    Archer.value_hash(x)

Extension point: return a string to hash `x` semantically (for example for a
type whose serialized bytes are not deterministic). The default, `nothing`,
means "hash the bytes of the stored object file".
"""
value_hash(::Any) = nothing

"Hex SHA-256 of the contents of `path`."
hash_file(path::AbstractString) = open(io -> bytes2hex(SHA.sha256(io)), path)

"Hash of a freshly written target value, using the user hook when present."
function object_hash(value, path::AbstractString)
    custom = value_hash(value)
    custom === nothing || return bytes2hex(SHA.sha256(string(custom)))
    return hash_file(path)
end

@testitem "command_hash ignores formatting and tracks edits to the function" setup = [
    SourceFixtures,
    JETChecks,
] begin
    using Archer: command_hash
    code(body, extra = "") = """
    $extra
    helper(x) = $body
    t = target(:a, () -> helper(1))
    """
    m1, _ = load_source(code("x + 1"))
    m2, _ = load_source(code("x +   1", "# a new comment\n\n")) # moved + reformatted
    m3, _ = load_source("t = target(:a, () -> helper(2))")
    h(m) = command_hash(m.t)
    @test h(m1).kind == :source
    @test h(m1) == h(m2)
    @test h(m1).hash != h(m3).hash
    @test_call command_hash(m1.t)
end

@testitem "command_hash separates lambdas on neighbouring lines of one pipeline call" setup = [
    SourceFixtures,
] begin
    using Archer: command_hash
    pipeline_code(second) = """
    p = tar_pipeline(
        target(:a, () -> 1),
        target(:b, a -> $second),
        target(:c, b -> b * 2),
    )
    """
    before, _ = load_source(pipeline_code("a + 1"))
    after, _ = load_source(pipeline_code("a + 2"))
    hashes(m) = [command_hash(t).hash for t in m.p.targets]
    hb, ha = hashes(before), hashes(after)
    @test ha[1] == hb[1]
    @test ha[2] != hb[2]
    @test ha[3] == hb[3]
    @test allunique(hb)
end

@testitem "command_hash is conservative for lambdas that cannot be told apart" setup = [
    SourceFixtures,
] begin
    using Archer: command_hash
    m, _ = load_source("pair = (target(:a, x -> x + 1), target(:b, x -> x + 2))")
    m2, _ = load_source("pair = (target(:a, x -> x + 1), target(:b, x -> x + 3))")
    a, b = command_hash.(m.pair)
    a2, b2 = command_hash.(m2.pair)
    @test a == b # same line, same arguments: hashed together
    @test a2 == b2
    @test a.hash != a2.hash # editing either rebuilds both
end

@testitem "command_hash includes closure captures" setup = [SourceFixtures] begin
    using Archer: command_hash
    m, _ = load_source(
        """
    fit(model, data) = (model, data)
    fits = [target(Symbol(:fit_, k), data -> fit(k, data)) for k in (:ols, :ridge)]
    again = [target(Symbol(:fit_, k), data -> fit(k, data)) for k in (:ols, :ridge)]
    """,
    )
    h = [command_hash(t).hash for t in m.fits]
    @test h[1] != h[2]
    @test h == [command_hash(t).hash for t in m.again]
end

@testitem "closure captures are recorded by name, whatever order the closure holds them in" begin
    using Archer: closure_captures
    f = let z = 1, a = 2
        () -> z + a
    end
    @test closure_captures(f) == (:a => 2, :z => 1)
end

@testitem "command_hash falls back to lowered code without source" begin
    using Archer: command_hash
    make(body) = target(:a, eval(Meta.parse("x -> $body")))
    a, a2, b = command_hash(make("x + 1")),
        command_hash(make("x + 1")),
        command_hash(make("x + 2"))
    @test a.kind == :lowered
    @test a == a2
    @test a.hash != b.hash
end

@testitem "command_hash follows captured anonymous functions by content" setup = [
    SourceFixtures,
] begin
    using Archer: command_hash
    function hash_of(body; before = "")
        m, _ = load_source(
            """
        $before
        helper = x -> $body
        make(f) = target(:a, () -> f(1))
        t = make(helper)
        """,
        )
        return command_hash(Base.invokelatest(getproperty, m, :t))
    end
    @test hash_of("x + 1") != hash_of("x + 2")
    @test hash_of("x + 1") == hash_of("x + 1"; before = "unused = [y -> y for _ in 1:3]")
end

@testitem "lowered code identifies generated functions by content, not counter" begin
    using Archer: method_hash, stable_name
    @test stable_name(Symbol("#f#266")) == Symbol("#f#")
    @test stable_name(Symbol("##f#270")) == Symbol("##f#")
    @test stable_name(Symbol("#539#540")) == Symbol("##")
    @test stable_name(:f2) == :f2
    # Code evaluated without a file can only be hashed from lowered code, where
    # `f(x)` calls its keyword body `#f#N`.
    function hash_of(body; before = "")
        m = Module(:Lowered)
        Core.eval(m, Meta.parse("begin\n$before\nf(x; k = 1) = x + $body * k\nend"))
        f = Base.invokelatest(getproperty, m, :f)
        return method_hash(only(methods(f)))
    end
    @test hash_of("2").kind == :lowered
    @test hash_of("2") == hash_of("2"; before = "g(; a = 1) = a")
    @test hash_of("2") != hash_of("3") # the change is in the keyword body
end

@testitem "command_hash uses macro-captured source when present" begin
    using Archer: command_hash, canonical_hash
    t = target(:a, () -> 1; source = :(f(1)))
    u = target(:a, () -> 2; source = :(f(1)))
    @test command_hash(t) == command_hash(u)
    @test command_hash(t).kind == :source
end

@testitem "progress = tar_reporter(...) is left out of a target's command hash" begin
    using Archer: command_hash, without_display
    hash_of(body) = command_hash(target(:a, () -> 1; source = Meta.parse(body)))
    plain = hash_of("run(x; n)")
    @test hash_of("run(x; n, progress = tar_reporter(n))") == plain
    @test hash_of("run(x; progress = Archer.tar_reporter(n), n)") == plain
    @test hash_of("run(x; n, progress = tar_reporter(e -> e.i, n))") == plain
    @test hash_of("run(x, progress = tar_reporter(n); n)") == plain
    @test hash_of("run(x; progress = tar_reporter(n))") == hash_of("run(x)") # not `run(x;)`
    do_block = "run(x; n, progress = tar_reporter(n) do e\n e.i\n end)"
    @test hash_of(do_block) == plain
    # other keywords, and other values of `progress`, still count
    @test hash_of("run(x; n, k = 2)") != plain
    @test hash_of("run(x; n, progress = other(n))") != plain
    # code without a reporter is hashed as before
    @test without_display(Meta.parse("f(a;)")) == Meta.parse("f(a;)")
end

@testitem "progress backends and macros are left out of hashes too" begin
    using Archer: command_hash, canonical_hash, without_display
    hash_of(body) = command_hash(target(:a, () -> 1; source = Meta.parse(body)))
    plain = hash_of("sample(m; n)")
    # MCMCProgress backends, Archer's included, alone or together
    @test hash_of("sample(m; n, backend = tar_mcmc_reporter())") == plain
    @test hash_of("sample(m; n, backend = tar_mcmc_reporter(; fallback = \"term\"))") ==
        plain
    @test hash_of("sample(m; n, backend = MCMCProgress.TermBackend())") == plain
    @test hash_of("sample(m; n, backend = (TermBackend(), PlainTextBackend(io)))") == plain
    @test hash_of("sample(m; n, backend = ProgressLoggingBackend())") == plain
    # plain values still count: only `sample` knows what they do
    @test hash_of("sample(m; n, backend = ())") != plain
    @test hash_of("sample(m; n, progress = false)") != plain
    @test hash_of("sample(m; n, backend = (TermBackend(), other()))") != plain
    @test hash_of("sample(m, TermBackend(); n)") != plain # positional, not a keyword

    # progress macros, hashed as the code they wrap
    same(a, b) = canonical_hash(without_display(Meta.parse(a))) ==
        canonical_hash(without_display(Meta.parse(b)))
    loop = "function f(xs)\n    for x in xs\n        g(x)\n    end\nend"
    @test same(
        "function f(xs)\n    @showprogress for x in xs\n        g(x)\n    end\nend",
        loop,
    )
    @test same(
        "function f(xs)\n    ProgressMeter.@showprogress \"fitting\" for x in xs\n        g(x)\n    end\nend",
        loop,
    )
    @test same(
        "function f(xs)\n    @progress name = \"fit\" for x in xs\n        g(x)\n    end\nend",
        loop,
    )
    @test same(
        """
        function f(xs)
            @withprogress name = "fit" begin
                for x in xs
                    g(x)
                    @logprogress x / length(xs)
                end
            end
        end
        """,
        loop,
    )
    @test same("@showprogress map(g, xs)", "map(g, xs)")
    @test !same("@showprogress map(g, xs)", "map(h, xs)") # what it wraps still counts
    @test !same("@time map(g, xs)", "map(g, xs)")         # other macros still count
end

@testitem "the display_only preference names more code that only shows progress" begin
    using Archer: canonical_hash, without_display, display_names, check_display_only
    lab = display_names(["lab_progress", "MyLab.@lab_showprogress"])
    same(a, b, names = lab) =
        canonical_hash(without_display(Meta.parse(a), names)) ==
        canonical_hash(without_display(Meta.parse(b), names))
    @test same("fit(d; meter = lab_progress(n))", "fit(d)")
    @test same("fit(d; meter = MyLab.lab_progress(n))", "fit(d)")
    @test same("@lab_showprogress for x in xs\n g(x)\nend", "for x in xs\n g(x)\nend")
    @test same("MyLab.@lab_showprogress map(g, xs)", "map(g, xs)")
    @test same("fit(d; progress = tar_reporter(n))", "fit(d)") # built-ins still apply
    # without the preference, they count
    none = display_names(String[])
    @test !same("fit(d; meter = lab_progress(n))", "fit(d)", none)
    @test !same("@lab_showprogress map(g, xs)", "map(g, xs)", none)
    @test check_display_only(["a", "@b"]) == ["a", "@b"]
    @test_throws "must be a list of function or macro names" check_display_only("a")
    @test_throws "must be a list of function or macro names" check_display_only([""])
end

@testitem "adding a reporter to a target rebuilds nothing" setup = [SourceFixtures] begin
    function rebuilt_after_adding(before, after)
        mktempdir() do dir
            build_source(before, dir)
            return build_source(after, dir).built
        end
    end
    helper = "helper(n; progress = nothing) = (progress === nothing || progress(n); n)\n"
    # function form
    @test isempty(rebuilt_after_adding(
        helper * "p = tar_pipeline(target(:a, () -> helper(3)))",
        helper *
            "p = tar_pipeline(target(:a, () -> helper(3; progress = tar_reporter(3))))",
    ))
    # macro form
    @test isempty(rebuilt_after_adding(
        helper * "p = @pipeline begin\n @target a = helper(3)\nend",
        helper *
            "p = @pipeline begin\n @target a = helper(3; progress = tar_reporter(3))\nend",
    ))
    # a progress macro in a function the target calls
    plain_loop = """
    macro showprogress(ex)
        esc(ex)
    end
    function total(n)
        s = 0
        for x in 1:n
            s += x
        end
        return s
    end
    """
    shown = replace(plain_loop, "    for x" => "    @showprogress for x")
    pipeline = "p = tar_pipeline(target(:a, () -> total(3)))"
    @test isempty(rebuilt_after_adding(plain_loop * pipeline, shown * pipeline))
    # any other change still rebuilds
    @test rebuilt_after_adding(
        helper * "p = @pipeline begin\n @target a = helper(3)\nend",
        helper * "p = @pipeline begin\n @target a = helper(4)\nend",
    ) ==
        [:a]
end

@testitem "value hashes use the object file unless a hook is defined" setup = [
    JETChecks,
] begin
    using Archer: Archer, hash_file, object_hash, open_store, write_object, object_path
    struct Wrapped
        x::Int
    end
    Archer.value_hash(w::Wrapped) = string(w.x)
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        write_object(s, :a, [1, 2, 3])
        write_object(s, :b, [1, 2, 3])
        write_object(s, :c, [1, 2, 4])
        h(k, v) = object_hash(v, object_path(s, k))
        @test h(:a, [1, 2, 3]) == hash_file(object_path(s, :a))
        @test h(:a, [1, 2, 3]) != h(:c, [1, 2, 4])
        @test h(:a, Wrapped(1)) == h(:b, Wrapped(1))
        @test h(:a, Wrapped(1)) != h(:a, Wrapped(2))
        @test_call object_hash([1, 2, 3], object_path(s, :a))
    end
end
