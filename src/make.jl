"""
    BuildSummary

Names of targets that were `built`, restored from cache (`restored`), found up
to date (`skipped`), failed (`errored`) or not attempted because an upstream
target failed (`blocked`), each in build order. `branches` maps each branching
target to the ids of the branches that were (re)built in this run, and `trimmed`
each `error = :trim` target to the ids of the failed branches left out of its
value. `errors` maps the key of every target (`"name"`) and branch (`"name/id"`)
that failed in this run to its error message.
"""
struct BuildSummary
    built::Vector{Symbol}
    restored::Vector{Symbol}
    skipped::Vector{Symbol}
    errored::Vector{Symbol}
    blocked::Vector{Symbol}
    branches::Dict{Symbol, Vector{String}}
    trimmed::Dict{Symbol, Vector{String}}
    errors::Dict{String, String}
end
BuildSummary() = BuildSummary(
    Symbol[],
    Symbol[],
    Symbol[],
    Symbol[],
    Symbol[],
    Dict{Symbol, Vector{String}}(),
    Dict{Symbol, Vector{String}}(),
    Dict{String, String}(),
)

function Base.show(io::IO, s::BuildSummary)
    print(
        io,
        "BuildSummary(built = ",
        s.built,
        isempty(s.restored) ? "" : ", restored = " * string(s.restored),
        ", skipped = ",
        s.skipped,
        ", errored = ",
        s.errored,
        ", blocked = ",
        s.blocked,
        isempty(s.branches) ? "" : ", branches = " * string(s.branches),
        isempty(s.trimmed) ? "" : ", trimmed = " * string(s.trimmed),
        isempty(s.errors) ? "" : ", errors = " * string(s.errors),
        ")",
    )
end

"""
Whether a target that does not branch must be built (`reason`, `nothing` when
it is up to date), with the upstream value hashes, the seed it is judged by,
and `(action_hash, record)` if a cached build can satisfy it without running.
"""
struct Decision
    reason::Union{Nothing, Symbol}
    dep_hashes::Dict{Symbol, String}
    seed::Union{Nothing, UInt64}
    cached::Union{Nothing, Tuple{String, Record}}
end

"State for one `make_targets` run."
struct BuildContext
    pipeline::Pipeline
    store::Store
    cache::Union{Nothing, TargetCache}
    root::String
    forced::Set{Symbol}
    invalidated::Set{Symbol}
    display::BuildDisplay
    discovery::Discovery
    commands::Dict{Symbol, CommandHash}
    codes::Dict{Symbol, String}
    values::Dict{Symbol, Any}
    value_hashes::Dict{Symbol, String}
    remaining::Dict{Symbol, Int}
    branching::Dict{Symbol, BranchProgress}
    decisions::Dict{Symbol, Decision} # made once a target's dependencies finish
    nulled::Set{Symbol} # failed `error = :null` targets: consumers get `nothing`
    warned::Set{String} # keys of jobs that logged warnings
    run_id::String # identifies this run's progress events
    summary::BuildSummary
    observe::Function
    log_io::Union{Nothing, IOStream}
    events_io::Union{Nothing, IOStream}
    log_lock::ReentrantLock
end

"""
    passes_values(f)

Whether target function `f` is called with the values of its dependencies (the
default). A function that reads them from the store itself, such as a report's
renderer, returns `false`: its dependencies then only count through their
value hashes, and their values are neither loaded nor kept in memory for it.
"""
passes_values(f) = true

"The dependencies whose values `t`'s function receives."
value_deps(t::Target) = passes_values(t.f) ? t.deps : Symbol[]

# How many selected targets still need each target's value in this run.
function consumer_counts(p::Pipeline, selected)
    counts = Dict{Symbol, Int}(name => 0 for name in selected)
    for name in selected, d in value_deps(get_target(p, name))
        counts[d] += 1
    end
    return counts
end

function BuildContext(
    p::Pipeline,
    store::Store,
    cache::Union{Nothing, TargetCache},
    root::AbstractString,
    forced,
    invalidated::Set{Symbol},
    display::BuildDisplay,
    discovery::Discovery,
    selected,
    observe::Function,
)
    return BuildContext(
        p,
        store,
        cache,
        String(root),
        Set{Symbol}(forced),
        invalidated,
        display,
        discovery,
        Dict{Symbol, CommandHash}(),
        Dict{Symbol, String}(),
        Dict{Symbol, Any}(),
        Dict{Symbol, String}(),
        consumer_counts(p, selected),
        Dict{Symbol, BranchProgress}(),
        Dict{Symbol, Decision}(),
        Set{Symbol}(),
        Set{String}(),
        new_run_id(),
        BuildSummary(),
        observe,
        nothing,
        nothing,
        ReentrantLock(),
    )
end

function open_build_logs(s::Store)
    lp = log_path(s)
    ep = events_path(s)
    mkpath(dirname(lp))
    mkpath(dirname(ep))
    return open(lp, "a"), open(ep, "a")
end

function close_build_logs!(ctx::BuildContext)
    ctx.log_io === nothing || close(ctx.log_io)
    ctx.events_io === nothing || close(ctx.events_io)
    return nothing
end

function log!(ctx::BuildContext, message::AbstractString)
    show_line(ctx.display, message)
    write_log(ctx, message)
    return nothing
end

"""
How code running in the build's tasks logs a line, as the build logs its own
(`log!`): to its display and its log file. `nothing` outside a build, or on a
worker process.
"""
const BUILD_LOG = ScopedValue{Union{Nothing, Function}}(nothing)

function write_log(ctx::BuildContext, message::AbstractString)
    if ctx.log_io !== nothing
        lock(ctx.log_lock) do
            println(ctx.log_io, message)
            flush(ctx.log_io)
        end
        return nothing
    end
    return write_log(ctx.store, message)
end
write_log(s::Store, message::AbstractString) = open(
    io -> println(io, message),
    log_path(s),
    "a",
)

"""
    stored_value(store, name, kind)

The stored value of a finished target of `kind`: `:file` gives its path(s),
`:branches` the vector of its branch values, `:object` its object.
"""
function stored_value(s::Store, name::Symbol, kind::Symbol)
    kind === :import && return read_import(s, name)
    if kind === :file
        rec = read_meta(s, name)::Record
        fmt_sym = Symbol(rec.format)
        return has_external_format(fmt_sym) ?
            external_value(external_format(Val(fmt_sym)), rec) :
            file_value(rec)
    end
    kind === :branches && return load_branches(s, name)
    return read_object(s, name)
end

"The kind of value a target stores, from its definition (see [`stored_value`](@ref))."
value_kind(t::Target) = is_external(t) ? :file : t.pattern === nothing ? :object : :branches

"The stored value of a finished target during a build: its kind comes from the pipeline."
function retrieve_value(ctx::BuildContext, name::Symbol)
    t = get_target(ctx.pipeline, name)
    is_import(t) && return read_import(t.f::Import, ctx.root)
    return stored_value(ctx.store, name, value_kind(t))
end

"Value of a finished target, loaded from the store on first use."
get_value!(ctx::BuildContext, name::Symbol) = get!(
    () -> retrieve_value(ctx, name),
    ctx.values,
    name,
)

command_for!(ctx::BuildContext, t::Target) = get!(
    () -> command_hash(t),
    ctx.commands,
    t.name,
)
code_for!(ctx::BuildContext, t::Target) = get!(
    () -> code_hash(ctx.discovery, t),
    ctx.codes,
    t.name,
)

function check_supported(p::Pipeline, names)
    for name in names
        t = get_target(p, name)
        (t.pattern !== nothing && is_external(t)) &&
            error(
                "target `$name`: a branching target cannot also be a file target; " *
                    "branch over a file target and write files from a plain target instead",
            )
    end
end

"Warn once about targets whose code could only be hashed in a Julia-version-dependent way."
function warn_weak_hashes(ctx::BuildContext, names)
    kinds = Dict(n => command_for!(ctx, get_target(ctx.pipeline, n)).kind for n in names)
    lowered = [n for n in names if kinds[n] == :lowered]
    unknown = [n for n in names if kinds[n] == :unknown]
    isempty(lowered) ||
        @warn "no source found for these targets; their lowered code is hashed instead, so a Julia upgrade will rebuild them" targets = lowered
    isempty(unknown) ||
        @warn "the code of these targets cannot be hashed, so they are always rebuilt" targets = unknown
end

# Hash all code up front, so that problems are reported before anything is built.
function prepare!(ctx::BuildContext, selected; check_stale::Bool)
    maybe_revise()
    for name in selected
        t = get_target(ctx.pipeline, name)
        command_for!(ctx, t)
        code_for!(ctx, t)
    end
    check_stale && check_stale_session(ctx.discovery.files)
    warn_weak_hashes(ctx, selected)
end

"The last recorded build time of each target, used to prioritise the critical path."
function last_seconds(s::Store, names)
    seconds = Dict{Symbol, Float64}()
    for name in names
        record = read_meta(s, name)
        record === nothing || (seconds[name] = record.seconds)
    end
    return seconds
end

# Returns the names to force: all of them if the Manifest changed and the user asked for that.
function manifest_forced(store::Store, root::AbstractString, selected, track_manifest::Bool)
    changes = manifest_changes(store, root)
    changes === nothing && return Symbol[]
    summary = isempty(changes) ? "no package versions changed" : join(changes, "; ")
    if track_manifest
        @info "the Manifest changed ($summary); rebuilding everything"
        return selected
    end
    @warn "the Manifest changed since the last build ($summary); results may be stale. " *
        "Rebuild with make_targets(force = true), invalidate_targets(), or set track_manifest = true."
    return Symbol[]
end

"`keep_going` as given to `make_targets`, or from the `on_error` preference when it is `nothing` (only then is the preference read)."
chosen_keep_going(keep_going) = keep_going === nothing ?
    on_error_preference() === :continue :
    keep_going

"`notify` as given to `make_targets`, or from the `notify` preference when it is `nothing` (only then is the preference read)."
chosen_notify(notify) = notify === nothing ? notify_preference() : check_notify(notify)

"`error_viewer` as given to `make_targets`, or from the `error_viewer` preference when it is `nothing`."
chosen_error_viewer(viewer) =
    viewer === nothing ? error_viewer_preference() : check_error_viewer(viewer)

"""
    make_targets(p::Pipeline; names = nothing, force = false, store = default_store_path(),
             root = nothing, keep_going = nothing, track_manifest = false,
             check_stale = true, jobs = nothing, executor = nothing,
             check_mutation = false, cache = nothing, cache_dir = nothing,
             io = stdout, progress = :auto, notify = nothing)

Build the targets of `p` that are outdated, in dependency order, and return a
[`BuildSummary`](@ref). With `names`, only those targets and everything they
depend on are considered. With `force = true`, all of those are rebuilt whatever
their status. An error stops the run and is rethrown, unless `keep_going` is
set, in which case independent targets are still built, the failed targets'
descendants are blocked, and every failure is returned in the summary: its
`errors` maps each failed target or branch to its message, and the log ends
with the same list. Without
`keep_going`, it is the `on_error` preference of Archer: `"stop"` (the
default) or `"continue"` (keep going). Set it for a project in
`LocalPreferences.toml`:

```toml
[Archer]
on_error = "continue"
```

When a run finishes with errors, `error_viewer` (or the `error_viewer`
preference, default `"none"`) decides how to present their full stacktraces:
`:picker` opens [`pick_errors`](@ref) in an interactive terminal, `:print`
writes them to `io`, `:log` writes them to `error_log` (default `.targets.log`
in `root`), and `:both` does both.

Targets that need no build never wait for a job: every target that is up to
date is reported before the first job starts, and a target whose upstream was
rebuilt to the same value is settled as soon as that upstream finishes. To see
what a build would do without building, call [`outdated_targets`](@ref) with the
same `names`.

`root` is the project directory whose code counts as user code (default: the
active project); `p.track` adds more. When the Manifest changes, a warning
names the packages that moved, or with `track_manifest = true` everything is
rebuilt. With `check_stale`, the run errors if a tracked source file changed on
disk after this session loaded it (unless Revise is loaded), since the hashes
would then describe code the session is not running.

Values are kept in memory only while a target in this run still needs them, so
memory use follows the width of the pipeline, not its length.

With `jobs = n`, up to `n` independent targets and branches run at once, each
as a Julia task; targets on the longest remaining path (by their last build
times) start first. `jobs = :auto` is one job per thread of the default
threadpool (`Threads.nthreads(:default)`, so `1` when Julia runs on one
thread). `jobs` counts tasks, not threads: more jobs than threads still overlap
targets that wait on I/O (downloads, files, external commands), but CPU-bound
targets only take turns, so start Julia with threads (e.g. `julia -t 8`) to
run them in parallel. Without `jobs` (or `executor`), it is the `jobs`
preference of Archer, else `1`; only then is the preference read. Set it for a
project in `LocalPreferences.toml`:

```toml
[Archer]
jobs = "auto"   # or a number such as 4
```

A target occupies its `slots` of the `n` while it runs, and `deployment = :main`
targets run in the calling task. Concurrent targets share the process: they
must not `cd`, change `ENV` or mutate their arguments (consumers of one upstream
share its value), and BLAS-heavy targets may want `BLAS.set_num_threads(1)`.
After a failure, running jobs are finished and committed before the error is
rethrown; on interrupt, running jobs are waited for (interrupt again to abandon
them).

`check_mutation = true` hashes every argument before and after each call and
errors, naming the target and argument, if a target modified its input. It is
costly, so it is off by default; turn it on in tests and CI.

`cache = true` (or the `cache` preference of Archer) keeps every built value in
the historical cache, and restores an outdated target from it, without running
it, when its inputs match a version built before; the summary lists those as
`restored`. `cache` can also be a [`TargetCache`](@ref), and `cache_dir` moves the
cache from `<store>/cache`. See [`restore_targets`](@ref).

Progress is logged to `io` and to `log/progress.log` in the store, one line per
finished target or branch: `✔ name 1.2s (reason)` in green, `✖ name: error`
in red. With `progress = :live` (the default `:auto` picks it when `io` is a
terminal), the jobs still running stay in a footer below the log, each with a
spinner and its time so far, above a count of the targets done, running and
queued; console log messages from targets are printed above the footer, but
what targets print straight to `stdout` can disturb it until the next redraw.
MCMC samplers reporting through MCMCProgress.jl can show their runs under their
target in the footer: see [`mcmc_progress_reporter`](@ref).
With `progress = :lines`, a `▶ name (reason)` line also marks each start.

With `notify` (or the `notify` preference in `LocalPreferences.toml`, off by
default), a terminal notification is emitted to `io` when the build finishes or
fails, provided `io` is a terminal: `true` or `:auto` detects the terminal's
protocol, or choose `:osc9`, `:osc777`, `:osc99`, `:bell`, or `false`/`:off`.
Inside `tmux` or GNU `screen`, OSC payloads are wrapped in DCS passthrough.
Set `notify_min_seconds` in `LocalPreferences.toml` to skip notifications for
short runs:

```toml
[Archer]
notify = "auto"          # or "osc777", "osc9", "osc99", "bell", false
notify_min_seconds = 10
```
"""
make_targets(p::Pipeline; kwargs...) = Base.invokelatest(build_pipeline, p; kwargs...)

# The build itself. `make_targets` enters it in the latest world: a pipeline script
# (or code it includes) is usually loaded after the caller was compiled, and the
# build touches user bindings and types outside the target calls too (printing
# stack frames and errors, saving values), which in an older world is a
# world-age violation from Julia 1.12 on.
function build_pipeline(p::Pipeline;
    names = nothing,
    force::Bool = false,
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    cache::Union{Nothing, Bool, TargetCache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    keep_going::Union{Nothing, Bool} = nothing,
    track_manifest::Bool = false,
    check_stale::Bool = true,
    jobs::Union{Nothing, Integer, Symbol} = nothing,
    executor::Union{Nothing, Executor} = nothing,
    prefetch::Union{Nothing, Integer} = nothing,
    check_mutation::Bool = false,
    io::IO = stdout,
    input::IO = stdin,
    progress::Union{Symbol, BuildDisplay} = :auto,
    notify::Union{Nothing, Bool, Symbol} = nothing,
    error_viewer::Union{Nothing, Symbol} = nothing,
    error_log::Union{Nothing, AbstractString} = nothing,
    observe::Function = ctx -> nothing,
    owner::Union{
        Nothing,
        Tuple{Symbol, String},
    } = nothing, # (name, script), from `make_targets(; pipeline)`
)
    exec = executor === nothing ? TaskExecutor(chosen_jobs(jobs)) : executor
    continues = chosen_keep_going(keep_going)
    notify_mode = chosen_notify(notify)
    viewer_mode = chosen_error_viewer(error_viewer)
    min_notify = notify_mode === :off ? 0.0 : notify_min_seconds_preference()
    slots = capacity(exec)
    lookahead = prefetch === nothing ? slots : Int(prefetch)
    lookahead >= 0 || throw(ArgumentError("prefetch must be non-negative, got $lookahead"))
    rootdir = something(root, project_root())
    s = store isa Store ? store : open_store(store)
    c = open_cache(s; cache, cache_dir)
    # one build per store: nothing below runs while another holds it
    return with_store_lock(s, "make_targets") do
        owner === nothing || claim_store!(s, owner..., rootdir)
        selected = selected_order(p, names)
        record_groups!(s, p.groups)
        check_supported(p, selected)
        log_io, events_io = open_build_logs(s)
        ctx = BuildContext(
            p,
            s,
            c,
            rootdir,
            Set{Symbol}(),
            invalidated_targets(s),
            open_display(progress, io, [get_target(p, n) for n in selected]),
            pipeline_discovery(p, rootdir),
            Dict{Symbol, CommandHash}(),
            Dict{Symbol, String}(),
            Dict{Symbol, Any}(),
            Dict{Symbol, String}(),
            consumer_counts(p, selected),
            Dict{Symbol, BranchProgress}(),
            Dict{Symbol, Decision}(),
            Set{Symbol}(),
            Set{String}(),
            new_run_id(),
            BuildSummary(),
            observe,
            log_io,
            events_io,
            ReentrantLock(),
        )
        t0 = time()
        try
            prepare!(ctx, selected; check_stale)
            union!(
                ctx.forced,
                force ? selected : manifest_forced(s, rootdir, selected, track_manifest),
            )
            # Relative paths in file targets are relative to the project root.
            priority = slots == 1 ?
                Dict{Symbol, Float64}() :
                critical_path(p, selected, last_seconds(s, selected))
            queue = ReadyQueue(p, selected; priority)
            event!(ctx, "", :run_started)
            try
                with(
                    CHECK_MUTATION => check_mutation,
                    BUILD_JOBS => slots,
                    BUILD_LOG => (line -> log!(ctx, line)),
                ) do
                    cd(rootdir) do
                        info = BuildInfo(p, s, rootdir, ctx.commands, ctx.codes)
                        start!(exec, info)
                        try
                            showing(
                                () -> run_jobs!(
                                    ctx,
                                    queue,
                                    exec;
                                    keep_going = continues,
                                    prefetch = lookahead,
                                ),
                                ctx.display,
                            )
                        finally
                            stop!(exec)
                        end
                    end
                end
            finally
                event!(ctx, "", :run_finished)
            end
            sm = sort_summary!(ctx.summary, p)
            if isempty(sm.errored)
                record_manifest!(s, rootdir)
                if c !== nothing
                    keep_last = cache_keep_last_preference()
                    keep_last === nothing ||
                        cache_prune(c; keep_last, protected_blobs = active_store_blobs(s))
                end
            end
            log_errors!(ctx)
            log!(
                ctx,
                "summary: $(length(sm.built)) built" *
                    (isempty(sm.restored) ? "" : ", $(length(sm.restored)) restored") *
                    ", $(length(sm.skipped)) up to date, " *
                    "$(length(sm.errored)) errored, $(length(sm.blocked)) blocked" *
                    (isempty(ctx.warned) ? "" : ", $(length(ctx.warned)) with warnings"),
            )
            notify_build_done(
                io,
                notify_mode,
                min_notify,
                sm,
                ctx.warned,
                rootdir,
                owner,
                time() - t0,
            )
            handle_build_errors(
                ctx,
                sm;
                error_viewer = viewer_mode,
                error_log,
                input,
                io,
            )
            return sm
        catch e
            if !(e isa InterruptException)
                notify_build_failed(
                    io,
                    notify_mode,
                    min_notify,
                    e,
                    rootdir,
                    owner,
                    time() - t0,
                )
            end
            rethrow()
        finally
            close_build_logs!(ctx)
        end
    end
end

"List every failure of the run once more, in build order, so they can be read together."
function log_errors!(ctx::BuildContext)
    errors = ctx.summary.errors
    isempty(errors) && return nothing
    position = Dict(name => i for (i, name) in enumerate(ctx.pipeline.order))
    keys_in_order = sort!(collect(keys(errors)); by = k -> (position[target_of(k)], k))
    log!(ctx, "failures in this run:")
    foreach(k -> log!(ctx, error_line(k, errors[k])), keys_in_order)
    return nothing
end

"The script of the current pipeline (see [`pipeline_script`](@ref))."
default_script() = pipeline_script(current_pipeline())

"""
    load_pipeline(script; included = Set{String}())

Load a pipeline script into a fresh module, so no state leaks from the REPL
between runs. Every file the load includes (the script too) is added to
`included`, as an absolute path.
"""
function load_pipeline(script::AbstractString; included::Set{String} = Set{String}())
    isfile(script) || error("no pipeline script at $script")
    script = normpath(abspath(script))
    # a bare module plus `using Base`: from Julia 1.15 a standard module already
    # binds `include` and `eval`, so the definitions below could not replace them
    m = register_script!(script, Module(:ArcherScript, false))
    Core.eval(m, :(using Base))
    Core.eval(m, :(using Archer))
    # top-level `@pipeline`/`@targets` blocks run a line at a time: much faster to lower
    split = ex -> split_toplevel(m, ex)
    load = PipelineLoad(m, script, split, included)
    # scripts reasonably expect `include`/`eval`; `include` also splits included
    # files, and notes them (relative paths are relative to the including file)
    Core.eval(
        m,
        :(
            include(path::AbstractString) = $include_into(
                $load,
                isabspath(path) ?
                    path :
                    joinpath(something(Base.source_dir(), pwd()), path),
            )
        ),
    )
    Core.eval(m, :(eval(ex) = Core.eval($m, ex)))
    p = with(() -> include_into(load, script), LOADING => load)
    p isa Pipeline ||
        error(
            "$script must end with a `assemble_pipeline(...)` call, but returned `$(typeof(p))`",
        )
    return p
end

"""
    make_targets(; pipeline = nothing, script = nothing, store = nothing, kwargs...)

Load a pipeline's script into a fresh module and build the [`Pipeline`](@ref)
its last expression returns, into the pipeline's store. `pipeline` names the
pipeline (`:default` is the project's `_targets.jl`, any other name
`pipelines/<name>/_targets.jl`); `script` gives the script instead; without
either, it is the current pipeline. Its store is `_targets/<name>/`, unless
`store` is given. A pipeline's store belongs to it: building it as another
pipeline is an error. Building a pipeline in `pipelines/` warns about anything
in its directory that is not code its script includes. Other keywords are
those of `make_targets(p::Pipeline)`.
"""
function make_targets(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    fresh::Bool = false,
    kwargs...,
)
    chosen = resolve_pipeline(; pipeline, script, store, root)
    fresh && return make_targets_fresh(chosen.script; store = chosen.store, root, kwargs...)
    included = Set{String}()
    p = load_pipeline(chosen.script; included)
    rootdir = something(root, project_root())
    check_pipeline_dir(chosen.script, included, rootdir)
    owner = chosen.name === nothing ? nothing : (chosen.name, chosen.script)
    return make_targets(p; store = chosen.store, root, owner, kwargs...)
end

# Drop a value from memory once its last consumer in this run has finished.
function release!(ctx::BuildContext, t::Target)
    for d in value_deps(t)
        ctx.remaining[d] -= 1
        ctx.remaining[d] <= 0 && delete!(ctx.values, d)
    end
    return nothing
end

const SUMMARY_LISTS = (:built, :restored, :skipped, :errored, :blocked)

function write_summary(path::AbstractString, s::BuildSummary)
    d = Dict{String, Any}(string(f) => string.(getfield(s, f)) for f in SUMMARY_LISTS)
    d["branches"] = Dict(string(k) => v for (k, v) in s.branches)
    d["trimmed"] = Dict(string(k) => v for (k, v) in s.trimmed)
    d["errors"] = s.errors
    open(io -> TOML.print(io, d), path, "w")
end

function read_summary(path::AbstractString)
    d = TOML.parsefile(path)
    lists = [Symbol.(get(d, string(f), String[])) for f in SUMMARY_LISTS]
    ids(key) = Dict{Symbol, Vector{String}}(
        Symbol(k) => Vector{String}(v)
        for (k, v) in get(d, key, Dict())
    )
    errors = Dict{String, String}(get(d, "errors", Dict()))
    return BuildSummary(lists..., ids("branches"), ids("trimmed"), errors)
end

"""
Build in a new Julia process, like the R package's `callr` default: no state from
the current session (stale code, redefined functions) can leak in. Requires the
pipeline to come from a script, since a `Pipeline` cannot cross processes.
"""
function make_targets_fresh(
    script::AbstractString;
    names = nothing,
    force::Bool = false,
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    cache::Union{Nothing, Bool, TargetCache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    keep_going::Union{Nothing, Bool} = nothing,
    track_manifest::Bool = false,
    check_stale::Bool = true,
    jobs::Union{Nothing, Integer, Symbol} = nothing,
    prefetch::Union{Nothing, Integer} = nothing,
    check_mutation::Bool = false,
    io::IO = stdout,
    progress::Union{Symbol, BuildDisplay} = :auto,
    notify::Union{Nothing, Bool, Symbol} = nothing,
    error_viewer::Union{Nothing, Symbol} = nothing,
    error_log::Union{Nothing, AbstractString} = nothing,
)
    progress isa Symbol ||
        throw(ArgumentError("`fresh = true` requires `progress` to be a Symbol (`:auto`, `:live`, or `:lines`)"))
    check_progress(progress)
    notify_mode = chosen_notify(notify)
    viewer_mode = chosen_error_viewer(error_viewer)
    notify_mode === :off || notify_min_seconds_preference()
    summary_path = tempname()
    store_path = store isa Store ? store.root : String(store)
    cache_arg = cache isa LocalTargetCache ? true : cache
    cache_dir_arg = cache isa LocalTargetCache ?
        cache.root :
        (cache_dir === nothing ? nothing : String(cache_dir))
    error_log_arg = error_log === nothing ? nothing : String(error_log)
    program = """
    using Archer
    summary = make_targets(;
        script = $(repr(abspath(script))),
        names = $(repr(names)),
        force = $(repr(force)),
        store = $(repr(store_path)),
        root = $(repr(root === nothing ? nothing : String(root))),
        cache = $(repr(cache_arg)),
        cache_dir = $(repr(cache_dir_arg)),
        keep_going = $(repr(chosen_keep_going(keep_going))),
        track_manifest = $(repr(track_manifest)),
        check_stale = $(repr(check_stale)),
        jobs = $(repr(chosen_jobs(jobs))),
        prefetch = $(repr(prefetch)),
        check_mutation = $(repr(check_mutation)),
        progress = $(repr(progress)),
        notify = $(repr(notify_mode)),
        error_viewer = $(repr(viewer_mode)),
        error_log = $(repr(error_log_arg)),
    )
    Archer.write_summary($(repr(summary_path)), summary)
    """
    project = Base.active_project()
    threads = Threads.nthreads(:default)
    cmd = `$(Base.julia_cmd()) --startup-file=no --threads=$threads --project=$project -e $program`
    try
        # the child writes to `io` itself, so with `progress = :auto` it sees a terminal too
        run(pipeline(cmd; stdout = io, stderr = io))
    catch e
        e isa InterruptException && rethrow()
        error("the fresh build failed; see the output above for the cause")
    end
    try
        return read_summary(summary_path)
    finally
        rm(summary_path; force = true)
    end
end

"""
    plan!(ctx, t) -> Vector{ScheduledJob}

Decide what target `t` needs: nothing if an upstream failed or it is up to date
(both recorded right away), else lightweight [`ScheduledJob`](@ref) descriptors
whose arguments are loaded lazily before dispatch. A branching target may need
several jobs, or none.
"""
function plan!(ctx::BuildContext, t::Target)
    sm = ctx.summary
    upstream_failed = upstream_failures(ctx, t)
    if !isempty(upstream_failed)
        push!(sm.blocked, t.name)
        event!(ctx, t.name, :blocked)
        log!(ctx, "⊘ $(t.name) skipped: upstream $(join(upstream_failed, ", ")) failed")
        return ScheduledJob[]
    end
    is_import(t) && return plan_import!(ctx, t)
    cmd = command_for!(ctx, t)
    code = code_for!(ctx, t)
    t.pattern === nothing || return plan_branching!(ctx, t, cmd, code)
    decision = decision_for!(ctx, t)
    if decision.reason === nothing
        ctx.value_hashes[t.name] = stored_value_hash(ctx.store, t.name)
        push!(sm.skipped, t.name)
        event!(ctx, t.name, :skipped)
        log!(ctx, "· $(t.name) up to date")
        return ScheduledJob[]
    end
    if decision.cached !== nothing && ctx.cache !== nothing
        ah, cached_rec = decision.cached
        if restore_object_from_cache!(ctx.store, ctx.cache, t.name, ah, cached_rec)
            ctx.value_hashes[t.name] = cached_rec.value_hash
            push!(sm.restored, t.name)
            event!(ctx, t.name, :restored)
            log!(ctx, styled"{info:↺ $(t.name) (cached)}")
            return ScheduledJob[]
        end
    end
    return [ScheduledJob(
        t,
        string(t.name),
        0,
        decision.seed,
        decision.seed,
        decision.reason,
        cmd,
        code,
        decision.dep_hashes,
        pattern_use_of(ctx.pipeline, t.name),
        nothing,
    )]
end

"Materialize a [`ScheduledJob`](@ref) into a runnable [`Job`](@ref), loading its arguments lazily."
function materialize_job(ctx::BuildContext, sj::ScheduledJob, exec::Executor)
    t = sj.target
    if loads_args_remotely(exec) &&
            !runs_inline(exec, sj) &&
            !any(d -> d in ctx.nulled, value_deps(t))
        remote_args = sj.branch_spec === nothing ?
            RemotePlainArgs(value_deps(t)) :
            RemoteBranchArgs(t.deps, sj.branch_spec.picks)
        return Job(
            t,
            sj.key,
            sj.branch,
            Any[],
            nothing,
            sj.seed,
            sj.reason,
            sj.cmd,
            sj.code,
            sj.dep_hashes,
            sj.pattern_use,
            ctx.store,
            ctx.root,
            sj.target_seed,
            remote_args,
        )
    end
    args, load_error = if sj.branch_spec === nothing
        resolve_args(() -> Any[get_value!(ctx, d) for d in value_deps(t)])
    else
        resolve_args(() -> Any[branch_arg(ctx, sj.branch_spec, d) for d in t.deps])
    end
    return Job(
        t,
        sj.key,
        sj.branch,
        args,
        load_error,
        sj.seed,
        sj.reason,
        sj.cmd,
        sj.code,
        sj.dep_hashes,
        sj.pattern_use,
        ctx.store,
        ctx.root,
        sj.target_seed,
        nothing,
    )
end

"The dependencies of `t` that failed (and give no `nothing` instead) or were blocked."
upstream_failures(ctx::BuildContext, t::Target) = filter(
    d -> (d in ctx.summary.errored && !(d in ctx.nulled)) || d in ctx.summary.blocked,
    t.deps,
)

decision_for!(ctx::BuildContext, t::Target) = get!(
    () -> decide(ctx, t),
    ctx.decisions,
    t.name,
)

"Decide whether target `t` must be built; all its dependencies have finished."
function decide(ctx::BuildContext, t::Target)
    dep_hashes = Dict{Symbol, String}(d => ctx.value_hashes[d] for d in t.deps)
    seed = resolve_seed(ctx.pipeline, t)
    cmd = command_for!(ctx, t)
    code = code_for!(ctx, t)
    seed_str = seed_string(seed)
    reason = outdated_reason(
        ctx.store,
        t,
        cmd,
        code,
        dep_hashes;
        seed = seed_str,
        forced = t.name in ctx.forced,
        root = ctx.root,
        refresh_signatures = true,
    )
    cached = nothing
    if reason !== nothing &&
            ctx.cache !== nothing &&
            !(t.name in ctx.invalidated) &&
            can_read_cache(t, cmd, reason)
        ah = action_hash(t, cmd, code, dep_hashes; seed = seed_str)
        rec = lookup_cached(ctx.cache, t, ah)
        rec === nothing || (cached = (ah, rec))
    end
    return Decision(reason, dep_hashes, seed, cached)
end

# Load a job's arguments; a failure becomes the job's error rather than ending the run.
function resolve_args(load)
    try
        return load(), nothing
    catch e
        e isa InterruptException && rethrow()
        return Any[], e
    end
end

"""
    commit!(ctx, result; keep_going) -> Bool

Record a job's outcome. Returns whether its target is now finished (a
branching target finishes with its last branch). Without `keep_going`, a
failure is rethrown after it is recorded.
"""
function commit!(ctx::BuildContext, r::JobResult; keep_going::Bool)
    job = r.job
    for (i, message) in enumerate(r.retried)
        log!(ctx, "↻ $(job.key) attempt $i failed, retrying: $message")
    end
    failed(r) ? keep_workspace!(ctx, r) : delete_workspace!(ctx.store, job.key)
    isempty(get(r.stored, :warnings, String[])) || push!(ctx.warned, job.key)
    job.branch > 0 && return commit_branch!(ctx, r; keep_going)
    t = job.target
    if failed(r)
        record_job_failure!(ctx, r)
        push!(ctx.summary.errored, t.name)
        event!(ctx, t.name, :errored; r.seconds)
        log!(ctx, done_line(r))
        t.error === :null && null_value!(ctx, t)
        stops_build(t, keep_going) &&
            throw(TargetError(job.key, r.exception, user_frames(r.backtrace)))
        return true
    end
    fault_point(:before_record, job.key)
    rec = job_record(r)
    write_meta(ctx.store, t.name, rec)
    clear_if_invalidated!(ctx, t.name)
    cache_if_enabled!(ctx, t, t.name, job.cmd, job.code, job.dep_hashes, job.seed, rec)
    # a value computed on another process is loaded from the store when needed
    ctx.remaining[t.name] > 0 && !(r.value isa Unloaded) && (ctx.values[t.name] = r.value)
    ctx.value_hashes[t.name] = r.value_hash
    push!(ctx.summary.built, t.name)
    event!(ctx, t.name, :built; r.seconds)
    log!(ctx, done_line(r))
    return true
end

function clear_if_invalidated!(ctx::BuildContext, name::Symbol)
    if name in ctx.invalidated
        delete!(ctx.invalidated, name)
        clear_invalidated!(ctx.store, (name,))
    end
    return nothing
end

function cache_if_enabled!(
    ctx::BuildContext,
    t::Target,
    key,
    cmd::CommandHash,
    code::AbstractString,
    dep_hashes::AbstractDict{Symbol, String},
    seed::Union{Nothing, UInt64},
    rec::Record,
)
    if ctx.cache !== nothing && cacheable(t, cmd)
        ah = action_hash(t, cmd, code, dep_hashes; seed = seed_string(seed), key)
        cache_store_object!(ctx.store, ctx.cache, key, ah, rec)
    end
    return nothing
end

"Whether a failure of `t` stops the build (see the `error` option of [`target`](@ref))."
stops_build(t::Target, keep_going::Bool) = !keep_going && t.error === :stop

const NULL_VALUE_HASH = canonical_hash((:null_value,))

"Give the consumers of failed target `t` `nothing` instead of blocking them."
function null_value!(ctx::BuildContext, t::Target)
    push!(ctx.nulled, t.name)
    get(ctx.remaining, t.name, 0) > 0 && (ctx.values[t.name] = nothing)
    ctx.value_hashes[t.name] = NULL_VALUE_HASH
    return nothing
end

function log_start!(ctx::BuildContext, job::Job)
    event!(ctx, job.key, :started)
    write_log(ctx, start_line(job))
    started!(ctx.display, job)
    return nothing
end

"Record a failed job in its target's (or branch's) metadata and in the run's summary."
function record_job_failure!(ctx::BuildContext, r::JobResult)
    job = r.job
    record_failure!(ctx, job.target, r.exception; key = job.key, r.backtrace)
    ctx.summary.errors[job.key] = error_message(r.exception)
    return nothing
end

# Record the failure but leave the last good object in place.
function record_failure!(ctx::BuildContext, t::Target, e; key = t.name, backtrace = nothing)
    previous = something(read_meta(ctx.store, key), Record(; format = record_format(t)))
    message = error_message(e)
    write_meta(
        ctx.store,
        key,
        update(previous; error = message, traceback = user_frames(backtrace)),
    )
end

@testitem "a second run with no changes builds nothing" setup = [SourceFixtures] begin
    mktempdir() do dir
        code = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> raw + 1),
            target(:model, clean -> clean * 2),
        )
        """
        first_run = build_source(code, dir)
        @test first_run.built == [:raw, :clean, :model]
        @test read_values(dir, :raw, :clean, :model) == (10, 11, 22)
        second = build_source(code, dir)
        @test isempty(second.built)
        @test second.skipped == [:raw, :clean, :model]
    end
end

@testitem "editing a function rebuilds it and affected descendants only" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(clean; note = "") = """
        $note
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> $clean),
            target(:model, clean -> clean * 2),
            target(:other, raw -> raw - 1),
        )
        """
        build_source(code("raw + 1"), dir)
        # reformatting and moving code changes nothing
        @test isempty(build_source(code("raw  +  1"; note = "# a comment\n\n"), dir).built)
        # a behavioral change rebuilds the target and what depends on its output
        s = build_source(code("raw + 2"), dir)
        @test s.built == [:clean, :model]
        @test s.skipped == [:raw, :other]
        @test read_values(dir, :model) == (24,)
    end
end

@testitem "an unchanged rebuilt output stops propagation (early cutoff)" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(clean) = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> $clean),
            target(:model, clean -> clean * 2),
        )
        """
        build_source(code("raw + 1"), dir)
        s = build_source(code("1 + raw"), dir) # new code, same output
        @test s.built == [:clean]
        @test s.skipped == [:raw, :model]
    end
end

@testitem "a deleted object rebuilds only that target" setup = [SourceFixtures] begin
    using Archer: open_store, delete_object
    mktempdir() do dir
        code = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> raw + 1),
            target(:model, clean -> clean * 2),
        )
        """
        build_source(code, dir)
        delete_object(open_store(joinpath(dir, "_targets")), :clean)
        s = build_source(code, dir)
        @test s.built == [:clean]
        @test s.skipped == [:raw, :model]
    end
end

@testitem "names selects ancestors and force rebuilds them" setup = [SourceFixtures] begin
    mktempdir() do dir
        code = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> raw + 1),
            target(:model, clean -> clean * 2),
            target(:other, () -> 5),
        )
        """
        @test build_source(code, dir; names = [:clean]).built == [:raw, :clean]
        @test build_source(code, dir).built == [:model, :other]
        s = build_source(code, dir; names = [:model], force = true)
        @test s.built == [:raw, :clean, :model]
        @test s.skipped == Symbol[]
        @test build_source(code, dir; force = true).built == [:raw, :clean, :model, :other]
        @test_throws "did you mean `model`" build_source(code, dir; names = [:modle])
    end
end

@testitem "a failing target keeps its previous object and stops the run" setup = [
    SourceFixtures,
] begin
    using Archer: open_store, read_meta
    mktempdir() do dir
        code(body) = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:model, raw -> $body),
            target(:report, model -> model + 1),
        )
        """
        build_source(code("raw * 2"), dir)
        @test_throws TargetError build_source(code("error(\"boom\")"), dir)
        @test read_values(dir, :model, :report) == (20, 21) # last good objects kept
        record = read_meta(open_store(joinpath(dir, "_targets")), :model)
        @test occursin("boom", record.error)
        # fixing the function rebuilds the errored target on the next run
        s = build_source(code("raw * 3"), dir)
        @test s.built == [:model, :report]
        @test read_values(dir, :report) == (31,)
    end
end

@testitem "keep_going builds independent targets and blocks descendants" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code = """
        p = assemble_pipeline(
            target(:bad, () -> error("nope")),
            target(:after_bad, bad -> bad),
            target(:good, () -> 1),
            target(:after_good, good -> good + 1),
        )
        """
        s = build_source(code, dir; keep_going = true)
        @test s.errored == [:bad]
        @test s.blocked == [:after_bad]
        @test s.built == [:good, :after_good]
        @test read_values(dir, :after_good) == (2,)
        # every error of the run is returned, and listed again at the end of the log
        @test s.errors == Dict("bad" => "nope")
        @test occursin("errors = ", repr(s))
        log = read(joinpath(dir, "_targets", "log", "progress.log"), String)
        @test occursin("failures in this run:\n✖ bad: nope\nsummary:", log)
        path = tempname()
        Archer.write_summary(path, s)
        @test Archer.read_summary(path).errors == s.errors
        @test isempty(build_source(code, dir; keep_going = true, names = [:good]).errors)
    end
end

@testitem "the on_error preference decides whether a build keeps going" setup = [
    SourceFixtures,
] begin
    using Archer: on_error_preference, chosen_keep_going
    @test on_error_preference() == :stop
    @test chosen_keep_going(nothing) == false
    code = """
    p = assemble_pipeline(
        target(:bad, () -> error("nope")),
        target(:good, () -> 1),
    )
    """
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        prefer(value) = write(
            joinpath(dir, "LocalPreferences.toml"),
            "[Archer]\non_error = $value\n",
        )
        pushfirst!(LOAD_PATH, dir)
        try
            prefer("\"continue\"")
            @test on_error_preference() == :continue
            s = build_source(code, mktempdir())
            @test s.errored == [:bad] && s.built == [:good]
            # an explicit `keep_going` wins over the preference
            @test_throws "nope" build_source(code, mktempdir(); keep_going = false)
            prefer("\"stop\"")
            @test_throws "nope" build_source(code, mktempdir())
            for bad in ("\"ignore\"", "true")
                prefer(bad)
                @test_throws "the `on_error` preference of Archer" on_error_preference()
            end
            # an explicit `keep_going` never reads the (here invalid) preference
            @test chosen_keep_going(true) && !chosen_keep_going(false)
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "make_targets() loads _targets.jl into a fresh module" setup = [JETChecks] begin
    using Archer: build_pipeline, load_pipeline, open_store
    mktempdir() do dir
        script = joinpath(dir, "_targets.jl")
        write(script, "assemble_pipeline(target(:x, () -> 41), target(:y, x -> x + 1))\n")
        store = joinpath(dir, "_targets")
        s = make_targets(; script, store, io = devnull)
        @test s.built == [:x, :y]
        @test read_target(:y; store) == 42
        @test isempty(make_targets(; script, store, io = devnull).built)
        @test_call make_targets(; script, store, io = devnull)
        # `make_targets(p)` enters the build through `invokelatest`, which JET does
        # not follow, so check the build itself
        p = load_pipeline(script)
        @test_call build_pipeline(p; store, root = dir, io = devnull)
        @test_call build_pipeline(
            p;
            names = [:y],
            force = true,
            keep_going = true,
            jobs = 2,
            check_mutation = true,
            store = open_store(store),
            root = dir,
            io = devnull,
            progress = :lines,
        )
        write(script, "1 + 1\n")
        @test_throws "must end with" make_targets(; script, store, io = devnull)
    end
end

@testitem "a pipeline script can include helper files" begin
    mktempdir() do dir
        write(joinpath(dir, "helpers.jl"), "double(x) = 2x\n")
        script = joinpath(dir, "_targets.jl")
        write(
            script,
            "include(joinpath(@__DIR__, \"helpers.jl\"))\nassemble_pipeline(target(:x, () -> double(21)))\n",
        )
        store = joinpath(dir, "_targets")
        @test make_targets(; script, store, root = dir, io = devnull).built == [:x]
        @test read_target(:x; store) == 42
    end
end

@testitem "make_targets writes a progress log" setup = [SourceFixtures] begin
    mktempdir() do dir
        build_source("p = assemble_pipeline(target(:a, () -> 1))", dir)
        log = read(joinpath(dir, "_targets", "log", "progress.log"), String)
        @test occursin("▶ a (missing)", log)
        @test occursin(r"✔ a [0-9.]+s \(missing\)", log)
        @test occursin("summary: 1 built", log)
    end
end

@testitem "editing code a target reaches rebuilds exactly its consumers" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(; helper = "x + 1", extra = "") = """
        $extra
        helper(x) = $helper
        unused(x) = x
        mid(x) = helper(x) * 2
        p = assemble_pipeline(
            target(:a, () -> mid(1)),
            target(:b, a -> a + 1),
            target(:c, () -> 5),
            target(:d, () -> mid(2)),
        )
        """
        @test build_source(code(), dir).built == [:a, :b, :c, :d]
        @test isempty(
            build_source(code(; helper = "x +  1", extra = "# moved\n"), dir).built,
        )
        @test isempty(build_source(code(; extra = "unused(x) = x + 100"), dir).built)
        s = build_source(code(; helper = "x + 2"), dir) # two calls deep
        @test s.built == [:a, :b, :d]
        @test s.skipped == [:c]
    end
end

@testitem "adding a method or changing a global rebuilds consumers, with early cutoff" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(; methods = "", alpha = "2") = """
        const ALPHA = $alpha
        h(x::Int) = x + ALPHA
        $methods
        p = assemble_pipeline(
            target(:a, () -> h(1)),
            target(:b, a -> a * 10),
        )
        """
        build_source(code(), dir)
        s = build_source(
            code(; methods = "h(x::String) = 0"),
            dir,
        ) # new method, same output
        @test s.built == [:a]
        @test s.skipped == [:b]
        s = build_source(code(; methods = "h(x::String) = 0", alpha = "3"), dir)
        @test s.built == [:a, :b]
        @test read_values(dir, :b) == (40,)
    end
end

@testitem "the stale-session guard stops a run on edited but unreloaded code" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        m, path = load_source(
            "h(x) = x + 1\np = assemble_pipeline(target(:a, () -> h(1)))\n";
            dir,
        )
        p = Base.invokelatest(getproperty, m, :p)
        run(; kwargs...) = make_targets(
            p;
            store = joinpath(dir, "_targets"),
            root = dir,
            io = devnull,
            kwargs...,
        )
        @test run().built == [:a]
        write(
            path,
            "h(x) = x + 2\np = assemble_pipeline(target(:a, () -> h(1)))\n",
        ) # edited, not reloaded
        Archer.with_revise_assumed(false) do
            @test_throws "Revise" run()
        end
        Archer.with_revise_assumed(true) do
            # with Revise the check is off
            @test run() isa BuildSummary
        end
        @test run(; check_stale = false) isa
            BuildSummary # opting out hashes the new file anyway
    end
end

@testitem "a changed Manifest warns, or rebuilds everything when asked" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        manifest(version) = write(
            joinpath(dir, "Manifest.toml"),
            "manifest_format = \"2.0\"\n[[deps.Foo]]\nuuid = \"x\"\nversion = \"$version\"\n",
        )
        code = "p = assemble_pipeline(target(:a, () -> 1), target(:b, a -> a + 1))"
        manifest("1.0.0")
        @test build_source(code, dir).built == [:a, :b]
        @test isempty(build_source(code, dir).built)
        manifest("1.1.0")
        @test_logs (:warn, r"Foo 1\.0\.0 → 1\.1\.0") build_source(code, dir)
        @test isempty(build_source(code, dir).built) # warned once
        manifest("2.0.0")
        s = @test_logs (:info, r"rebuilding everything") build_source(
            code,
            dir;
            track_manifest = true,
        )
        @test s.built == [:a, :b]
    end
end

@testitem "outdated_targets explains what a build would do" setup = [
    SourceFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        code(clean) = """
        p = assemble_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> $clean),
            target(:model, clean -> clean * 2),
        )
        """
        before = outdated_source(code("raw + 1"), dir)
        @test before ==
            [
                (name = :raw, reason = :missing),
                (name = :clean, reason = :upstream_outdated),
                (name = :model, reason = :upstream_outdated),
            ]
        build_source(code("raw + 1"), dir)
        @test isempty(outdated_source(code("raw + 1"), dir))
        @test outdated_source(code("raw + 2"), dir) ==
            [
                (name = :clean, reason = :command_changed),
                (name = :model, reason = :upstream_outdated),
            ]
        @test outdated_source(code("raw + 2"), dir; names = [:raw]) == []
        m, _ = load_source(code("raw + 2"); dir)
        p = Base.invokelatest(getproperty, m, :p)
        store = joinpath(dir, "_targets")
        @test_call outdated_targets(p; store, root = dir)
        @test_call outdated_targets(p; names = [:raw], store, root = dir)
    end
end

@testitem "oracle: incremental builds always equal a clean build" setup = [
    SourceFixtures,
    Properties,
] begin
    # A target is a small integer function of its dependencies. Random edits change
    # a coefficient, the shared modulus, or only the formatting or operand order,
    # so some edits change outputs, some change code only, and some change nothing.
    # Two vectors built from t1 are mapped over by branching targets (`m` over
    # v1, `x` over both crossed, `h` over the first two of v2), which `total` sums;
    # edits also grow, shrink or shift the vectors and change the branches' code.
    # Supposition shrinks a failure to a smallest pipeline and list of edits.
    function render(spec)
        lines = [
            "const MODULUS = $(spec.modulus)",
            "wrap(x) = mod(x, MODULUS)",
            spec.noise,
            "p = assemble_pipeline(",
        ]
        for (i, t) in enumerate(spec.targets)
            args = join(("t$d" for d in t.deps), ", ")
            terms = ["$(t.a)", ("$(t.b) * t$d" for d in t.deps)...]
            t.swap && (terms = reverse(terms))
            push!(lines, "    target(:t$i, ($args) -> wrap($(join(terms, " + ")))),")
        end
        (; len1, len2, off1, off2, c1, c2, c3) = spec.branching
        append!(
            lines,
            [
                "    target(:v1, t1 -> [wrap(t1 + $off1 + k) for k in 1:$len1]),",
                "    target(:v2, t1 -> [wrap(t1 + $off2 + k) for k in 1:$len2]),",
                "    target(:m, v1 -> wrap($c1 * v1); pattern = :v1),",
                "    target(:x, (v1, v2) -> wrap($c2 * v1 + v2); pattern = Cross(:v1, :v2)),",
                "    target(:h, v2 -> wrap(v2 + $c3); pattern = Head(:v2, 2)),",
                "    target(:total, (m, x, h) -> wrap(sum(m) + sum(x) + sum(h))),",
                ")",
            ],
        )
        return join(lines, "\n") * "\n"
    end
    branch_fields = (:len1, :len2, :off1, :off2, :c1, :c2, :c3)
    branch_bounds = (len1 = 4, len2 = 4, off1 = 50, off2 = 50, c1 = 9, c2 = 9, c3 = 9)
    branching = map(
        (vs...) -> NamedTuple{branch_fields}(vs),
        (Data.Integers(1, branch_bounds[f]) for f in branch_fields)...
    )
    job_counts = Data.SampledFrom([1, 4])

    Target3 = NamedTuple{(:deps, :a, :b, :swap), Tuple{Vector{Int}, Int, Int, Bool}}
    # dependencies are drawn as how far back they are, so pipelines are acyclic
    raw_target = @composed (
        back = Data.Vectors(Data.Integers(1, 5); max_size = 2),
        a = Data.Integers(1, 50),
        b = Data.Integers(1, 9),
    ) -> (; back, a, b)
    specs = map(
        sized(raw_target, 6),
        Data.Integers(1001, 1050),
        branching,
    ) do raws, modulus, branching
        targets = [
            Target3((sort(unique(i - k for k in r.back if k < i)), r.a, r.b, false))
            for (i, r) in enumerate(raws)
        ]
        return (; modulus, noise = "", targets, branching)
    end

    # an edit of the pipeline, then a build with `jobs`
    edits = @composed (
        kind = Data.Integers(1, 6),
        target = Data.Integers(1, 7),
        value = Data.Integers(1, 1000),
        jobs = job_counts,
    ) -> (; kind, target, value, jobs)
    function apply_edit(spec, e)
        i = mod1(e.target, length(spec.targets))
        t = spec.targets[i]
        targets = copy(spec.targets)
        if e.kind == 1
            targets[i] = merge(t, (a = mod1(e.value, 50),))
        elseif e.kind == 2
            targets[i] = merge(t, (b = mod1(e.value, 9),))
        elseif e.kind == 3
            targets[i] = merge(t, (swap = !t.swap,)) # same value, different code
        end
        modulus = e.kind == 4 ? 1000 + mod1(e.value, 50) : spec.modulus
        noise = e.kind == 5 ? "# edit $(e.value)" : spec.noise # comment only
        branching = spec.branching
        if e.kind == 6
            field = branch_fields[mod1(e.target, length(branch_fields))]
            branching = merge(branching, (field => mod1(e.value, branch_bounds[field]),))
        end
        return (; modulus, noise, targets, branching)
    end

    # the combinations of element values each branching target maps over
    function combinations(dir)
        v1, v2 = read_values(dir, :v1, :v2)
        return (m = Set(v1), x = Set((a, b) for a in v1 for b in v2), h = Set(first(v2, 2)))
    end
    coefficient = (m = :c1, x = :c2, h = :c3)

    """
    Build `spec` into `dir`, where `previous` was built last (or `nothing`). The
    build matches `outdated_targets`'s prediction, which may only overstate targets
    downstream of an outdated one; it builds just the branches whose combination
    of elements is new, or all of a target's branches if its code changed; it
    leaves nothing outdated; and the values equal those of a clean build.
    """
    function agrees_with_clean(spec, previous, dir; jobs)
        code = render(spec)
        predicted = outdated_source(code, dir)
        before = previous === nothing ? nothing : combinations(dir)
        s = build_source(code, dir; jobs)
        issubset(s.built, [o.name for o in predicted]) || return false
        issubset([o.name for o in predicted if o.reason !== :upstream_outdated], s.built) ||
            return false
        if previous !== nothing
            after = combinations(dir)
            for name in (:m, :x, :h)
                f = coefficient[name]
                recoded = spec.modulus != previous.modulus ||
                    spec.branching[f] != previous.branching[f]
                expected = recoded ? after[name] : setdiff(after[name], before[name])
                length(get(s.branches, name, String[])) == length(expected) || return false
            end
        end
        isempty(outdated_source(code, dir)) || return false
        clean = mktempdir()
        build_source(code, clean)
        names = [
            [Symbol("t$i") for i in eachindex(spec.targets)]
            [:v1, :v2, :m, :x, :h, :total]
        ]
        return read_values(dir, names...) == read_values(clean, names...)
    end

    report = @check config = check_config(;
        max_examples = 8,
    ) rng = property_rng() function incremental_equals_clean(
        spec = specs,
        steps = sized(edits, 12),
        jobs = job_counts,
    )
        dir = mktempdir()
        agrees_with_clean(spec, nothing, dir; jobs) || return false
        for e in steps
            previous, spec = spec, apply_edit(spec, e)
            agrees_with_clean(spec, previous, dir; jobs = e.jobs) || return false
        end
        return true
    end
    @test check_result(report).holds
end

@testitem "values are dropped from memory once their last consumer has run" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        chain = """
        p = assemble_pipeline(
            target(:a, () -> collect(1:100)),
            target(:b, a -> sum(a)),
            target(:c, b -> b + 1),
            target(:d, c -> c + 1),
        )
        """
        sizes = Int[]
        build_source(chain, dir; observe = ctx -> push!(sizes, length(ctx.values)))
        @test sizes == [1, 1, 1, 0] # never more than one finished value held

        diamond = """
        p = assemble_pipeline(
            target(:raw, () -> 1),
            target(:left, raw -> raw + 1),
            target(:right, raw -> raw + 2),
            target(:both, (left, right) -> left + right),
        )
        """
        sizes = Int[]
        build_source(diamond, dir; observe = ctx -> push!(sizes, length(ctx.values)))
        @test sizes == [1, 2, 2, 0] # raw is released after its last consumer

        sizes = Int[]
        @test isempty(
            build_source(
                diamond,
                dir;
                observe = ctx -> push!(sizes, length(ctx.values)),
            ).built,
        )
        @test all(==(0), sizes) # an up-to-date run loads no object at all
    end
end

@testitem "a target that reads the store itself gets no values and holds none" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(n) = """
        struct Reader end
        (::Reader)(values...) = length(values)
        Archer.passes_values(::Reader) = false
        p = assemble_pipeline(
            target(:a, () -> $n),
            target(:reader, Reader(); deps = [:a], source = :(read_store())),
        )
        """
        sizes = Int[]
        observe = ctx -> push!(sizes, length(ctx.values))
        @test build_source(code(1), dir; observe).built == [:a, :reader]
        @test read_values(dir, :reader) == (0,)
        @test sizes == [0, 0] # nothing kept for a consumer that does not take values
        @test isempty(build_source(code(1), dir).built)
        @test build_source(code(2), dir).built == [:a, :reader] # still a dependency
    end
end

@testitem "a fresh build runs in a new process and reports the same summary" begin
    mktempdir() do dir
        script = joinpath(dir, "_targets.jl")
        write(script, "assemble_pipeline(target(:x, () -> 41), target(:y, x -> x + 1))\n")
        store = joinpath(dir, "_targets")
        s = make_targets(; script, store, root = dir, fresh = true, io = devnull)
        @test s.built == [:x, :y]
        @test read_target(:y; store) == 42
        again = make_targets(;
            script,
            store,
            root = dir,
            fresh = true,
            io = devnull,
            names = [:y],
        )
        @test isempty(again.built) && again.skipped == [:x, :y]
        write(script, "assemble_pipeline(target(:x, () -> error(\"boom\")))\n")
        @test_throws "fresh build failed" make_targets(;
            script,
            store,
            root = dir,
            fresh = true,
            force = true,
            io = devnull,
        )
    end
end
