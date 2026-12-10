## Interactive target debugging (`debug_target`)
##
## Replays a failed target's saved workspace (arguments, seed, project root)
## under an interactive debugger extension:
## - `ArcherDebuggerExt` (loaded via `using Debugger`): automatic
##   `break_on(:error)` with configurable compilation strategy (`:trace_guided`
##   by default, so unrelated code runs compiled while the failing call chain
##   is interpreted).
## - `ArcherInfiltratorExt` (loaded via `using Infiltrator`): drops directly
##   into `infil>` at the target boundary with the saved workspace arguments
##   bound, at native speed.

"Whether the interactive debugger extension for `backend` is loaded."
debugger_backend_available(::Val{:debugger}) =
    Base.get_extension(@__MODULE__, :ArcherDebuggerExt) !== nothing
debugger_backend_available(::Val{:infiltrator}) =
    Base.get_extension(@__MODULE__, :ArcherInfiltratorExt) !== nothing

function resolve_debugger_backend(backend::Symbol)
    check_debugger_backend(backend)
    if backend === :auto
        debugger_backend_available(Val(:debugger)) && return :debugger
        debugger_backend_available(Val(:infiltrator)) && return :infiltrator
        error(
            "no interactive debugger is loaded: run `using Debugger` (for automatic " *
                "break-on-error debugging) or `using Infiltrator` (for native-speed " *
                "workspace infiltration), or use `rerun_target` / `target_workspace`",
        )
    end
    if backend === :debugger && !debugger_backend_available(Val(:debugger))
        error(
            "Debugger.jl is not loaded: run `using Debugger` to use `debug_target(..., backend = :debugger)`",
        )
    end
    if backend === :infiltrator && !debugger_backend_available(Val(:infiltrator))
        error(
            "Infiltrator.jl is not loaded: run `using Infiltrator` to use `debug_target(..., backend = :infiltrator)`",
        )
    end
    return backend
end

function run_target_debugger(
    ::Val{B},
    f,
    args::Vector{Any},
    target_mod::Module,
    ws::Dict{String, Any},
    key::String,
    traceback::Vector{String},
    root::String,
    compile::Symbol,
    stop::Symbol,
) where {B}
    if B === :debugger
        error(
            "Debugger.jl is not loaded: run `using Debugger` to use `debug_target(..., backend = :debugger)`",
        )
    elseif B === :infiltrator
        error(
            "Infiltrator.jl is not loaded: run `using Infiltrator` to use `debug_target(..., backend = :infiltrator)`",
        )
    end
    error("unsupported debugger backend `:$B`")
end

callable_module(f::Function) = parentmodule(f)
callable_module(f::Type) = parentmodule(f)
callable_module(f) = parentmodule(typeof(f))

function unwrap_target_call(c::MacroCommand, values::Vector{Any})
    scope = Base.invokelatest(c.scope)
    resolved = Vector{Any}(undef, length(c.refs))
    for i in eachindex(resolved, c.refs, c.inputs)
        resolved[i] = input_value(c.inputs[i], values, scope, c.refs[i])
    end
    return c.body, resolved, c.mod
end
unwrap_target_call(f, args::Vector{Any}) = (f, args, callable_module(f))

## Trace-guided compilation planning (used by ArcherDebuggerExt)

"""
    parse_trace_frame(frame::AbstractString)

Extract `(; func::Symbol, file::String)` from a formatted stack frame line
(such as `"checked_sqrt(x::Float64) at errors.jl:4"` or
`"lookup at errors.jl:11 [inlined]"`), or `nothing` for anonymous/closure
frames.
"""
function parse_trace_frame(frame::AbstractString)
    s = strip(String(frame))
    isempty(s) && return nothing
    startswith(s, "(") && return nothing # anonymous/closure frame (in target script module)
    m = match(r"^([^\s(]+)(?:\(.*\))?\s+at\s+(.+?):\d+(?:\s+\[.*\])?$", s)
    m === nothing && return nothing
    c1, c2 = m.captures[1], m.captures[2]
    (c1 === nothing || c2 === nothing) && return nothing
    raw_func = String(c1)
    raw_file = String(c2)
    short_func = last(split(raw_func, '.'))
    (isempty(short_func) || short_func == "kwcall") && return nothing
    return (func = Symbol(short_func), file = basename(raw_file))
end

function is_system_or_archer_module(mod::Module)
    cur = mod
    while true
        (cur === Core || cur === Base || cur === @__MODULE__) && return true
        p = parentmodule(cur)
        p === cur && return false
        cur = p
    end
end

function walk_submodules!(visited::Set{Module}, mod::Module)
    mod in visited && return nothing
    push!(visited, mod)
    for name in names(mod; all = true, imported = false)
        isdefined(mod, name) || continue
        Base.isdeprecated(mod, name) && continue
        val = try
            getfield(mod, name)
        catch
            continue
        end
        if val isa Module && val !== mod && parentmodule(val) === mod
            walk_submodules!(visited, val)
        end
    end
    return nothing
end

"Collect every loaded module and its submodules (without triggering deprecations)."
function collect_loaded_modules(extra::AbstractVector{Module} = Module[])
    visited = Set{Module}()
    for m in values(Base.loaded_modules)
        walk_submodules!(visited, m)
    end
    walk_submodules!(visited, Base)
    walk_submodules!(visited, Main)
    for m in extra
        walk_submodules!(visited, m)
    end
    return visited
end

"Whether `mod`'s package directory lies inside `root`."
function module_under_root(mod::Module, root::AbstractString)
    dir = pkgdir(mod)
    dir === nothing && return false
    norm_root = normpath(abspath(String(root)))
    norm_dir = normpath(abspath(String(dir)))
    return norm_dir == norm_root || startswith(norm_dir, joinpath(norm_root, ""))
end

"The entry `Method` of `f(args...)`, or `nothing` if it cannot be resolved."
function entry_method_of(f, args::Vector{Any})
    return try
        Base.invokelatest(which, f, Tuple{map(Core.Typeof, args)...})::Method
    catch
        nothing
    end
end

function push_method_with_kwbody!(found::Set{Method}, m::Method, val = nothing)
    push!(found, m)
    isempty(Base.kwarg_decl(m)) && return nothing
    bf = Base.bodyfunction(m)
    if bf isa Function
        for bm in methods(bf)
            if bm.module === m.module && startswith(string(bm.name), "#")
                push!(found, bm)
            end
        end
    end
    if val !== nothing
        for km in methods(Core.kwcall, Tuple{Any, Core.Typeof(val), Vararg{Any}})
            km.module === m.module && push!(found, km)
        end
    end
    return nothing
end

"""
    resolve_trace_methods(f, args, traceback, mods) -> Set{Method}

Find the entry method of `f(args...)` plus any non-Base/non-Core methods across
`mods` matching the function names and source files in `traceback` (including
keyword-argument body functions from `Base.bodyfunction`).
"""
function resolve_trace_methods(
    f,
    args::Vector{Any},
    traceback::AbstractVector{<:AbstractString},
    mods::Set{Module},
)
    found = Set{Method}()
    entry = entry_method_of(f, args)
    entry === nothing || push_method_with_kwbody!(found, entry)

    parsed = NamedTuple{(:func, :file), Tuple{Symbol, String}}[]
    for frame in traceback
        p = parse_trace_frame(frame)
        p === nothing || push!(parsed, p)
    end
    isempty(parsed) && return found

    for mod in mods
        is_system_or_archer_module(mod) && continue
        for p in parsed
            isdefined(mod, p.func) || continue
            Base.isdeprecated(mod, p.func) && continue
            val = try
                getfield(mod, p.func)
            catch
                continue
            end
            (val isa Function || val isa Type) || continue
            for m in methods(val)
                m.module === mod || continue
                if isempty(p.file) || basename(string(m.file)) == p.file
                    push_method_with_kwbody!(found, m, val)
                end
            end
        end
    end
    return found
end

"""
    resolve_failing_method(f, args, traceback, mods) -> Union{Nothing, Method}

Return the innermost non-system `Method` appearing in `traceback` (for
`stop = :failing_frame` breakpoints), or the entry method of `f(args...)`.
"""
function resolve_failing_method(
    f,
    args::Vector{Any},
    traceback::AbstractVector{<:AbstractString},
    mods::Set{Module},
)
    for frame in traceback
        p = parse_trace_frame(frame)
        p === nothing && continue
        for mod in mods
            is_system_or_archer_module(mod) && continue
            isdefined(mod, p.func) || continue
            Base.isdeprecated(mod, p.func) && continue
            val = try
                getfield(mod, p.func)
            catch
                continue
            end
            (val isa Function || val isa Type) || continue
            for m in methods(val)
                m.module === mod || continue
                if isempty(p.file) || basename(string(m.file)) == p.file
                    return m
                end
            end
        end
    end
    return entry_method_of(f, args)
end

"""
    compute_debugger_plan(compile, f, args, traceback, root) -> (; compiled_modules, interpreted_methods)

Decide which modules `JuliaInterpreter` should run natively (`compiled_modules`)
and which specific methods must still be interpreted (`interpreted_methods`),
according to `compile`:

- `:trace_guided`: compile every loaded module except `parentmodule(f)`, and
  interpret only the target entry method and the user methods in `traceback`.
- `:user_only`: compile `Base`, stdlibs, `Archer`, and third-party packages;
  interpret all modules under `root` and `parentmodule(f)`.
- `:all_interpreted`: leave `compiled_modules` empty (interpret everything).
- `:all_compiled`: compile every loaded module and interpret only the top-level
  entry method of `f`.
"""
function compute_debugger_plan(
    compile::Symbol,
    f,
    args::Vector{Any},
    traceback::AbstractVector{<:AbstractString},
    root::AbstractString;
    target_mod::Union{Nothing, Module} = nothing,
)
    check_debugger_compile(compile)
    if compile === :all_interpreted
        return (compiled_modules = Set{Module}(), interpreted_methods = Set{Method}())
    end
    call_f, call_args, mod = target_mod === nothing ?
        unwrap_target_call(f, args) :
        (f, args, target_mod)
    all_mods = collect_loaded_modules(Module[mod])
    if compile === :all_compiled
        interp = Set{Method}()
        entry = entry_method_of(call_f, call_args)
        entry === nothing || push!(interp, entry)
        return (compiled_modules = all_mods, interpreted_methods = interp)
    elseif compile === :user_only
        compiled = Set{Module}()
        for m in all_mods
            if m !== mod && !module_under_root(m, root)
                push!(compiled, m)
            end
        end
        return (compiled_modules = compiled, interpreted_methods = Set{Method}())
    end
    # :trace_guided
    compiled = copy(all_mods)
    delete!(compiled, mod)
    interp = resolve_trace_methods(call_f, call_args, traceback, all_mods)
    return (compiled_modules = compiled, interpreted_methods = interp)
end

"Run `body()` with `seed` applied to the task-local RNG, restoring it afterwards."
function with_target_seed(body, seed::Union{Nothing, UInt64})
    seed === nothing && return body()
    rng = Random.default_rng()
    saved = copy(rng)
    Random.seed!(seed)
    try
        return with(body, CURRENT_SEED => seed)
    finally
        copy!(rng, saved)
    end
end

## Public API

"""
    debug_target(
        p::Pipeline,
        key;
        store = default_store_path(),
        root = nothing,
        backend = nothing,
        compile = nothing,
    )
    debug_target(
        key;
        pipeline = nothing,
        script = nothing,
        store = nothing,
        root = nothing,
        backend = nothing,
        compile = nothing,
    )

Replay failed target (or branch) `key` on its saved workspace arguments, seed,
and project `root` inside an interactive debugger.

Requires either `Debugger.jl` (`using Debugger`) or `Infiltrator.jl`
(`using Infiltrator`) to be loaded; Archer activates the corresponding package
extension automatically.

- `backend`: `:auto` (default — prefers `Debugger` if loaded, else
  `Infiltrator`), `:debugger`, or `:infiltrator`.
- `compile` (for `Debugger.jl`):
  - `:trace_guided` (default): compiles all loaded modules except the target's
    script module and the specific user methods recorded in
    [`target_traceback`](@ref), so unrelated code runs at native speed while
    `break_on(:error)` still traps inside the failing call chain.
  - `:user_only`: compiles `Base`, stdlibs, `Archer`, and third-party packages;
    interprets all modules under `root`.
  - `:all_interpreted`: interprets everything (stock `Debugger.@run`).
  - `:all_compiled`: compiles all callees and interprets only the target's
    entry method.

- `stop` (for `Debugger.jl`):
  - `:error` (default): enables `break_on(:error)` and runs straight to the
    throwing expression (post-mortem inspection via `bt`, `up`/`down`, `fr`,
    `` ` ``; stepping forward is disabled after an uncaught throw).
  - `:failing_frame`: sets a temporary breakpoint on entry to the innermost
    failing user function from [`target_traceback`](@ref) and runs to it,
    pausing *before* the throw so you can step with `n`/`s`/`u`/`c`.
  - `:entry`: pauses immediately at the start of the target function so you can
    step from the beginning or add conditional breakpoints (`bp add ...`).

Defaults for `backend`, `compile`, and `stop` can be set in
`LocalPreferences.toml`:

```toml
[Archer]
debugger = "auto"                  # "auto", "debugger", or "infiltrator"
debugger_compile = "trace_guided"  # "trace_guided", "user_only", "all_interpreted", "all_compiled"
debugger_stop = "error"            # "error", "failing_frame", or "entry"
```
"""
function debug_target(
    p::Pipeline,
    key;
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    backend::Union{Nothing, Symbol} = nothing,
    compile::Union{Nothing, Symbol} = nothing,
    stop::Union{Nothing, Symbol} = nothing,
)
    chosen_backend = resolve_debugger_backend(
        backend === nothing ? debugger_preference() : check_debugger_backend(backend),
    )
    chosen_compile = compile === nothing ?
        debugger_compile_preference() :
        check_debugger_compile(compile)
    chosen_stop = stop === nothing ?
        debugger_stop_preference() :
        check_debugger_stop(stop)
    s = as_store(store)
    ws = load_workspace(s, key)
    t = get_target(p, target_of(key))
    isempty(ws["unsaved"]) ||
        @warn "these arguments could not be saved and are passed as `nothing`" ws["unsaved"]
    args = collect(Any, values(ws["args"]))
    rec = read_meta(s, key)
    tb = rec === nothing ? String[] : rec.traceback
    rootdir = String(something(root, project_root()))
    seed = ws["seed"]::Union{Nothing, UInt64}
    return cd(rootdir) do
        with_target_seed(seed) do
            call_f, call_args, target_mod = unwrap_target_call(t.f, args)
            run_target_debugger(
                Val(chosen_backend),
                call_f,
                call_args,
                target_mod,
                ws,
                string(key),
                tb,
                rootdir,
                chosen_compile,
                chosen_stop,
            )
        end
    end
end

function debug_target(
    key;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    backend::Union{Nothing, Symbol} = nothing,
    compile::Union{Nothing, Symbol} = nothing,
    stop::Union{Nothing, Symbol} = nothing,
)
    chosen = load_chosen(; pipeline, script, store, root)
    return debug_target(
        chosen.pipeline,
        key;
        store = chosen.store,
        root,
        backend,
        compile,
        stop,
    )
end

@testitem "debugger preferences and trace-guided compilation planning" setup = [JETChecks] begin
    using Archer:
        debugger_preference,
        debugger_compile_preference,
        debugger_stop_preference,
        check_debugger_backend,
        check_debugger_compile,
        check_debugger_stop,
        parse_trace_frame,
        resolve_failing_method,
        compute_debugger_plan,
        resolve_debugger_backend

    @test debugger_preference() === :auto
    @test debugger_compile_preference() === :trace_guided
    @test debugger_stop_preference() === :error
    @test_throws ArgumentError check_debugger_backend(:gdb)
    @test_throws ArgumentError check_debugger_compile(:fast)
    @test_throws ArgumentError check_debugger_stop(:never)
    @test_call debugger_preference()
    @test_call debugger_compile_preference()
    @test_call debugger_stop_preference()

    # Without Debugger/Infiltrator loaded, resolve_debugger_backend reports a clear message
    @test_throws "no interactive debugger is loaded" resolve_debugger_backend(:auto)
    @test_throws "Debugger.jl is not loaded" resolve_debugger_backend(:debugger)
    @test_throws "Infiltrator.jl is not loaded" resolve_debugger_backend(:infiltrator)

    # Frame parsing handles normal, inlined, qualified, and skips anonymous closures
    @test parse_trace_frame("checked_sqrt(x::Float64) at errors.jl:4") ==
        (func = :checked_sqrt, file = "errors.jl")
    @test parse_trace_frame("lookup at /tmp/src/errors.jl:11 [inlined]") ==
        (func = :lookup, file = "errors.jl")
    @test parse_trace_frame("MyMod.helper(a::Int) at helper.jl:9") ==
        (func = :helper, file = "helper.jl")
    @test parse_trace_frame("(::Main.ArcherScript.var\"#2#3\")() at _targets.jl:4") === nothing

    # Trace-guided plan keeps Base/Archer compiled and puts failing user methods in interpreted_methods
    mod = Module(:TraceGuidedFixture)
    Core.eval(
        mod,
        :(
            begin
                unrelated_fast(x) = x * 2
                failing_leaf(x) = error("boom $x")
                failing_mid(x; scale = 1) = failing_leaf(x) + scale
                entry_fn(x) = (y = unrelated_fast(x); failing_mid(y; scale = 2))
            end
        ),
    )
    entry = getfield(mod, :entry_fn)
    leaf_m = only(methods(getfield(mod, :failing_leaf)))
    mid_m = only(methods(getfield(mod, :failing_mid)))
    mid_kw_m = only(methods(Base.bodyfunction(mid_m)))
    unrelated_m = only(methods(getfield(mod, :unrelated_fast)))
    entry_m = only(methods(entry))
    file_base = basename(string(leaf_m.file))
    tb = [
        "error(s::String) at error.jl:44",
        "failing_leaf(x::Int64) at $file_base:$(leaf_m.line)",
        "failing_mid(x::Int64; scale::Int64) at $file_base:$(mid_m.line)",
    ]

    plan_tg = compute_debugger_plan(:trace_guided, entry, Any[3], tb, pwd())
    @test Base in plan_tg.compiled_modules
    @test Archer in plan_tg.compiled_modules
    @test !(mod in plan_tg.compiled_modules) # target's own module stays interpreted
    @test entry_m in plan_tg.interpreted_methods
    @test leaf_m in plan_tg.interpreted_methods
    @test mid_m in plan_tg.interpreted_methods
    @test mid_kw_m in plan_tg.interpreted_methods # keyword body method included too
    @test !(unrelated_m in plan_tg.interpreted_methods)
    @test resolve_failing_method(entry, Any[3], tb, Set{Module}([mod])) === leaf_m

    plan_ai = compute_debugger_plan(:all_interpreted, entry, Any[3], tb, pwd())
    @test isempty(plan_ai.compiled_modules) && isempty(plan_ai.interpreted_methods)

    plan_ac = compute_debugger_plan(:all_compiled, entry, Any[3], tb, pwd())
    @test mod in plan_ac.compiled_modules
    @test plan_ac.interpreted_methods == Set([entry_m])

    # LocalPreferences.toml overrides debugger and debugger_compile
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"P\"\n[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        write(
            joinpath(dir, "LocalPreferences.toml"),
            """
            [Archer]
            debugger = "infiltrator"
            debugger_compile = "user_only"
            """,
        )
        saved = Base.active_project()
        Base.set_active_project(joinpath(dir, "Project.toml"))
        try
            @test debugger_preference() === :infiltrator
            @test debugger_compile_preference() === :user_only
        finally
            Base.set_active_project(saved)
        end
    end
end
