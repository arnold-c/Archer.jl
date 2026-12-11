## Error handling: error modes (see the `error` option of `target`) and
## workspaces, which save what is needed to reproduce a failed call.

"""
    TargetError <: Exception

Thrown by [`make_targets`](@ref) when a target (or branch) fails and stops the
build. Wraps the target key (`target`), the underlying `exception`, and the
trimmed `traceback` of the target's own stack frames (as returned by
[`target_traceback`](@ref)), so the offending stacktrace is shown directly
instead of only Archer's internal scheduler frames.
"""
struct TargetError <: Exception
    target::String
    exception::Any
    traceback::Vector{String}
end

"""
    print_colored_frame(io::IO, text::AbstractString)

Render a formatted stacktrace frame line with syntax-like terminal colors when
`io` supports color: dim frame index and `::Type` annotations, bold cyan
function name, green source file, bold yellow line number, and magenta
`[inlined]` tags. Falls back to plain `print` when color is disabled.
"""
function print_colored_frame(io::IO, text::AbstractString)
    s = String(text)::String
    if !(get(io, :color, false)::Bool)
        print(io, s)
        return nothing
    end
    pos = firstindex(s)
    last_idx = lastindex(s)

    # 1. Optional leading frame index, e.g. "  [12] "
    m_idx = match(r"^(\s*\[\d+\]\s)", s)
    if m_idx !== nothing
        c1 = m_idx.captures[1]
        if c1 !== nothing
            printstyled(io, c1; color = :light_black)
            pos = nextind(s, ncodeunits(c1))
        end
    end
    pos > last_idx && return nothing
    rest = SubString(s, pos, last_idx)

    # 2. Split off trailing " at file:line [inlined]" if present
    loc_range = findlast(" at ", rest)
    sig_part = loc_range === nothing ? rest : SubString(rest, firstindex(rest), prevind(rest, first(loc_range)))
    loc_part = loc_range === nothing ? SubString(rest, 1, 0) : SubString(rest, first(loc_range), lastindex(rest))

    # 3. Color the signature: function name + arguments with dim ::Type annotations
    if !isempty(sig_part)
        print_colored_signature(io, sig_part)
    end

    # 4. Color the location: " at " + file + ":" + line + optional " [inlined]"
    if !isempty(loc_part)
        m_loc = match(r"^(\s+at\s+)(.+?)(:\d+|:\?)(\s+\[[^\]]+\])?$", loc_part)
        if m_loc === nothing
            printstyled(io, loc_part; color = :light_black)
        else
            at_str = m_loc.captures[1]
            file_str = m_loc.captures[2]
            line_str = m_loc.captures[3]
            tag_str = m_loc.captures[4]
            at_str === nothing || printstyled(io, at_str; color = :light_black)
            if file_str !== nothing
                file_color = file_str == "none" ? :light_black : :green
                printstyled(io, file_str; color = file_color)
            end
            if line_str !== nothing
                line_color = line_str == ":?" ? :light_black : :yellow
                printstyled(io, line_str; color = line_color, bold = line_color === :yellow)
            end
            tag_str === nothing || printstyled(io, tag_str; color = :magenta)
        end
    end
    return nothing
end

"Color a stack frame's function name and `(arg::Type, ...)` signature."
function print_colored_signature(io::IO, sig::AbstractString)
    s = String(sig)::String
    # Continuation lines (leading whitespace) jump straight into arg/type coloring
    if startswith(s, ' ')
        print_colored_arglist(io, s)
        return nothing
    end
    # Anonymous closure prefix "(::Main.ArcherScript.var\"#45#46\")(...)"
    if startswith(s, "(::")
        depth = 0
        split_at = 0
        i = firstindex(s)
        while i <= lastindex(s)
            c = s[i]
            c == '(' && (depth += 1)
            if c == ')'
                depth -= 1
                if depth == 0
                    split_at = i
                    break
                end
            end
            i = nextind(s, i)
        end
        if split_at > 0
            printstyled(io, SubString(s, firstindex(s), split_at); color = :light_black, bold = true)
            next_i = nextind(s, split_at)
            next_i <= lastindex(s) && print_colored_arglist(io, SubString(s, next_i, lastindex(s)))
            return nothing
        end
    end
    paren = findfirst('(', s)
    if paren === nothing
        fn_color = s == "kwcall" ? :light_black : :cyan
        printstyled(io, s; color = fn_color, bold = true)
        return nothing
    end
    fn_name = SubString(s, firstindex(s), prevind(s, paren))
    fn_color = fn_name == "kwcall" ? :light_black : :cyan
    printstyled(io, fn_name; color = fn_color, bold = true)
    print_colored_arglist(io, SubString(s, paren, lastindex(s)))
    return nothing
end

"Color an argument list, dimming punctuation and `::Type` annotations (respecting nested `{}`/`()`)."
function print_colored_arglist(io::IO, s::AbstractString)
    str = String(s)::String
    i = firstindex(str)
    last_idx = lastindex(str)
    while i <= last_idx
        c = str[i]
        if c == ':' && nextind(str, i) <= last_idx && str[nextind(str, i)] == ':'
            # Consume ::Type up to top-level ',' / ';' / ')'
            start_i = i
            i = nextind(str, nextind(str, i))
            depth_brace = 0
            depth_paren = 0
            while i <= last_idx
                ch = str[i]
                if ch == '{'
                    depth_brace += 1
                elseif ch == '}'
                    depth_brace = max(depth_brace - 1, 0)
                elseif ch == '('
                    depth_paren += 1
                elseif ch == ')'
                    depth_paren == 0 && depth_brace == 0 && break
                    depth_paren = max(depth_paren - 1, 0)
                elseif (ch == ',' || ch == ';') && depth_brace == 0 && depth_paren == 0
                    break
                end
                i = nextind(str, i)
            end
            end_i = i <= last_idx ? prevind(str, i) : last_idx
            printstyled(io, SubString(str, start_i, end_i); color = :light_black)
        elseif c in ('(', ')', ',', ';')
            printstyled(io, c; color = :light_black)
            i = nextind(str, i)
        else
            start_i = i
            i = nextind(str, i)
            while i <= last_idx
                ch = str[i]
                (ch in ('(', ')', ',', ';') || (ch == ':' && nextind(str, i) <= last_idx && str[nextind(str, i)] == ':')) && break
                i = nextind(str, i)
            end
            end_i = i <= last_idx ? prevind(str, i) : last_idx
            print(io, SubString(str, start_i, end_i))
        end
    end
    return nothing
end

function Base.showerror(io::IO, e::TargetError)
    if get(io, :color, false)::Bool
        printstyled(io, "Target `", e.target, "` failed: "; color = :red, bold = true)
    else
        print(io, "Target `", e.target, "` failed: ")
    end
    showerror(io, e.exception)
    if !isempty(e.traceback)
        if get(io, :color, false)::Bool
            printstyled(io, "\nTarget stacktrace:"; color = :cyan, bold = true)
        else
            print(io, "\nTarget stacktrace:")
        end
        for (i, frame) in enumerate(e.traceback)
            print(io, "\n")
            print_colored_frame(io, "  [$i] $frame")
        end
    end
    return nothing
end

"The message of error `e` as recorded in a target's metadata: at most `limit` characters."
error_message(e; limit::Int = 2000) = first(sprint(showerror, e), limit)
error_message(e::TargetError; limit::Int = 2000) =
    first("Target `$(e.target)` failed: $(error_message(e.exception; limit))", limit)

"""
    user_frames(backtrace)

The stack frames of a failure that belong to the target's own code: everything
inside the call Archer made, without Archer's or the `invokelatest` frames.
"""
function user_frames(backtrace)
    backtrace === nothing && return String[]
    backtrace isa Vector{String} && return backtrace
    frames = stacktrace(backtrace)
    # every target is called through `call_target`; what lies inside it is the user's
    ours(fr) = occursin("call_target", string(fr.func))
    stop = findfirst(ours, frames)
    user = frames[1:(stop === nothing ? end : stop - 1)]
    while !isempty(user) && between_frame(user[end])
        pop!(user)
    end
    return [string(fr) for fr in user]
end

# The frames between Archer and the user's function: scoped values (before Julia
# 1.11 from ScopedValues.jl, through the logger), world age, and Archer's own
# callables, such as the function of a `@target`. Before Julia 1.11 inlined frames
# have no module, so for them the file decides. (The user's function itself is
# called dynamically, so never inlined, and trimming stops there.)
function between_frame(fr)
    occursin("invokelatest", string(fr.func)) && return true
    fr.func in (:with, :invoke_in_world, :with_logstate, :with_logger) && return true
    plumbing = (@__MODULE__, ScopedValues)
    m = parentmodule(fr)
    m === nothing || return m in plumbing
    file = string(fr.file)
    return any(plumbing) do p
        dir = pkgdir(p)
        dir !== nothing && startswith(file, joinpath(dir, ""))
    end
end

"""
    errored_targets(; pipeline = nothing, store = nothing)

Targets (and branches) whose last build failed, as a vector of
`(; name, error, built_at)`, in `pipeline`'s store (or `store`, or the current
pipeline's).
"""
function errored_targets(;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
)
    s = as_store(store)
    rows = NamedTuple{(:name, :error, :built_at), Tuple{String, String, String}}[]
    for key in meta_keys(s)
        r = read_meta(s, key)::Record
        isempty(r.error) ||
            push!(rows, (name = key, error = r.error, built_at = r.built_at))
    end
    return rows
end

"""
    target_traceback(key; pipeline = nothing, store = nothing)

The stack frames of the target's (or branch's) last failure, from its own code
inward, without Archer's frames.
"""
function target_traceback(
    key;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
)
    r = read_meta(as_store(store), key)
    r === nothing && error("no record for `$key`")
    return r.traceback
end

## Capturing warnings

"""
Keeps the messages of warnings and errors, and passes records on to `parent` as
it would have handled them. Warnings are kept even when `parent` would drop
them, so silencing the console does not silence the record.
"""
struct WarningCollector <: Logging.AbstractLogger
    parent::Logging.AbstractLogger
    messages::Vector{String}
    lock::ReentrantLock
end
WarningCollector(parent) = WarningCollector(parent, String[], ReentrantLock())

Logging.min_enabled_level(l::WarningCollector) = min(
    Logging.min_enabled_level(l.parent),
    Logging.Warn,
)
Logging.shouldlog(l::WarningCollector, level, args...) = level >= Logging.Warn ||
    Logging.shouldlog(l.parent, level, args...)
Logging.catch_exceptions(l::WarningCollector) = Logging.catch_exceptions(l.parent)
function Logging.handle_message(
    l::WarningCollector,
    level,
    message,
    _module,
    group,
    id,
    args...;
    kwargs...,
)
    level >= Logging.Warn &&
        lock(() -> push!(l.messages, first(string(message), 500)), l.lock)
    parent_wants = level >= Logging.min_enabled_level(l.parent) &&
        Logging.shouldlog(l.parent, level, _module, group, id)
    parent_wants || return nothing
    return Logging.handle_message(
        l.parent,
        level,
        message,
        _module,
        group,
        id,
        args...;
        kwargs...,
    )
end

"Call `f()` and return its result with the warnings it logged (also from tasks it spawns)."
function collecting_warnings(f)
    collector = WarningCollector(ScopedValues.current_logger())
    value = ScopedValues.with_logger(f, collector)
    return value, collector.messages
end

workspace_path(s::Store, key) = key_path(s, "workspaces", key, ".jld2")

"""
    save_workspace!(store, result)

Save the arguments, seed and error of a failed job to `_targets/workspaces`, so
the call can be reproduced with [`rerun_target`](@ref). Arguments that cannot be
saved are listed under `unsaved` instead of failing the save.
"""
function save_workspace!(s::Store, r::JobResult)
    job = r.job
    names = job.target.deps
    args = Any[job.args...]
    length(args) == length(names) || (args = Any[nothing for _ in names]) # not loaded
    bt_str = r.backtrace === nothing ?
        "" :
        r.backtrace isa Vector{String} ?
        join(r.backtrace, "\n") :
        sprint(Base.show_backtrace, r.backtrace)
    err_str = error_message(r.exception)
    path = workspace_path(s, job.key)
    # Fast path: save all arguments in a single JLD2 write without pre-testing each one.
    try
        atomic_write(path) do tmp
            JLD2.jldsave(
                tmp;
                args = NamedTuple{Tuple(names)}(Tuple(args)),
                seed = job.seed,
                error = err_str,
                backtrace = bt_str,
                unsaved = String[],
            )
        end
        return path
    catch e
        e isa InterruptException && rethrow()
    end
    # Fallback: identify individual unserializable arguments and replace with `nothing`.
    unsaved = String[]
    for (i, value) in enumerate(args)
        savable(value) && continue
        push!(unsaved, string(names[i]))
        args[i] = nothing
    end
    atomic_write(path) do tmp
        JLD2.jldsave(
            tmp;
            args = NamedTuple{Tuple(names)}(Tuple(args)),
            seed = job.seed,
            error = err_str,
            backtrace = bt_str,
            unsaved,
        )
    end
    return path
end

function savable(value)
    path = tempname()
    try
        JLD2.jldsave(path; value)
        return true
    catch e
        e isa InterruptException && rethrow()
        return false
    finally
        rm(path; force = true)
    end
end

# Saving a workspace must never turn into a second failure.
function keep_workspace!(ctx, r::JobResult)
    try
        save_workspace!(ctx.store, r)
    catch e
        e isa InterruptException && rethrow()
        @warn "could not save the workspace of `$(r.job.key)`" exception = e
    end
    return nothing
end

delete_workspace!(s::Store, key) = rm(workspace_path(s, key); force = true)

function load_workspace(s::Store, key)
    path = workspace_path(s, key)
    isfile(path) || error("no workspace for `$key`: it has not failed since it last built")
    return JLD2.load(path)
end

"""
    target_workspace(key; pipeline = nothing, store = nothing)

The arguments of the last failed call of target `key` (or branch `"name/id"`) as a
`NamedTuple` named after its dependencies.
"""
target_workspace(
    key;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
) = load_workspace(as_store(store), key)["args"]

"""
    @target_workspace name [pipeline = ...] [store = ...]

Assign the arguments of the last failed call of `name` to global variables
named after its dependencies in the calling module (the names are only known at
run time, so unlike [`@load_targets`](@ref) they cannot be locals). Returns them as
a `NamedTuple`.
"""
macro target_workspace(name, options...)
    kwargs = [esc(Expr(:kw, o.args...)) for o in options]
    key = name isa Symbol ? QuoteNode(name) : name
    return quote
        local args = target_workspace($key; $(kwargs...))
        for (k, v) in pairs(args)
            Core.eval($__module__, Expr(:(=), k, QuoteNode(v)))
        end
        args
    end
end

"""
    rerun_target(p::Pipeline, key; store = default_store_path(), root = nothing)

Call target `key`'s current function on the arguments saved by its last failure,
with the same seed, in this session, to reproduce the error or verify a fix (for
interactive stepping under `Debugger.jl`, see [`debug_target`](@ref)). As in
`make_targets`, it runs with the working
directory set to the project `root` (default: the active project), so relative
paths mean the same. `rerun_target(key)` loads the current pipeline's script, or
the one `pipeline` names or `script` gives, and uses its store unless `store`
is given.
"""
function rerun_target(
    p::Pipeline,
    key;
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
)
    ws = load_workspace(as_store(store), key)
    t = get_target(p, target_of(key))
    isempty(ws["unsaved"]) ||
        @warn "these arguments could not be saved and are passed as `nothing`" ws["unsaved"]
    args = collect(Any, values(ws["args"]))
    return cd(() -> call_target(t.f, args, ws["seed"]), something(root, project_root()))
end
function rerun_target(
    key;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    root::Union{Nothing, AbstractString} = nothing,
)
    chosen = load_chosen(; pipeline, script, store, root)
    return rerun_target(chosen.pipeline, key; store = chosen.store, root)
end

@testitem "error modes: stop, continue and null on a chain" setup = [SourceFixtures] begin
    code(mode) = """
    p = assemble_pipeline(
        target(:bad, () -> error("boom"); error = :$mode),
        target(:after, bad -> something(bad, 0) + 1),
        target(:other, () -> 7),
    )
    """
    mktempdir() do dir
        @test_throws "boom" build_source(code("stop"), dir)
    end
    mktempdir() do dir
        s = build_source(code("continue"), dir)
        @test s.errored == [:bad] && s.blocked == [:after] && s.built == [:other]
    end
    mktempdir() do dir
        s = build_source(code("null"), dir)
        @test s.errored == [:bad] && s.built == [:after, :other]
        @test read_values(dir, :after) == (1,)
        # the failed target is retried, and its consumers rebuilt once it succeeds
        s = build_source(replace(code("null"), "error(\"boom\")" => "41"), dir)
        @test s.built == [:bad, :after]
        @test read_values(dir, :after) == (42,)
    end
end

@testitem "retries rerun a failing target within one build" begin
    attempts = Ref(0)
    flaky() = (attempts[] += 1; attempts[] < 3 ? error("flaky $(attempts[])") : attempts[])
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        io = IOBuffer()
        p = assemble_pipeline(target(:x, () -> flaky(); retries = 2, cue = :always))
        @test make_targets(p; store, root = dir, io).built == [:x]
        @test read_target(:x; store) == 3
        log = String(take!(io))
        @test occursin("x attempt 1 failed", log) && occursin("x attempt 2 failed", log)
        attempts[] = 0
        q = assemble_pipeline(target(:x, () -> flaky(); retries = 1, cue = :always))
        @test_throws "flaky 2" make_targets(q; store, root = dir, io = devnull)
    end
    @test_throws "must not be negative" target(:x, () -> 1; retries = -1)
end

@testitem "error = :trim drops failed branches and retries them" setup = [
    SourceFixtures,
] begin
    # a branch fails while its marker file exists, so fixing it changes no code
    code = """
    p = assemble_pipeline(
        target(:grid, () -> [1, 2, 3]),
        target(:fits, grid -> isfile("fail_\$grid") ? error("bad element") : grid * 10;
            pattern = :grid, error = :trim),
        target(:total, fits -> sum(fits)),
    )
    """
    mktempdir() do dir
        touch(joinpath(dir, "fail_2"))
        s = build_source(code, dir)
        @test s.built == [:grid, :fits, :total]
        @test length(s.trimmed[:fits]) == 1
        @test read_values(dir, :fits, :total) == ([10, 30], 40)
        @test outdated_source(code, dir)[1] == (name = :fits, reason = :errored)
        rm(joinpath(dir, "fail_2"))
        s = build_source(code, dir)
        @test isempty(s.trimmed) && length(s.branches[:fits]) == 1 # only the retried one
        @test read_values(dir, :total) == (60,)
    end
    @test_throws "needs a branching target" target(:x, () -> 1; error = :trim)
    @test_throws "error must be" target(:x, () -> 1; error = :ignore)
end

@testitem "failures keep a traceback of the user's frames; warnings are recorded" setup = [
    JETChecks,
] begin
    using Archer: read_meta, open_store
    inner(x) = x > 0 ? error("deep") : x
    outer(x) = inner(x) + 1
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(
            target(:w, () -> (@warn "careful"; 1)),
            target(:bad, w -> outer(w); error = :continue),
        )
        io = IOBuffer()
        s = @test_logs (:warn, "careful") match_mode = :any make_targets(
            p;
            store,
            root = dir,
            io,
        )
        @test read_meta(open_store(store), :w).warnings == ["careful"]
        @test occursin("1 with warnings", String(take!(io)))
        tb = target_traceback(:bad; store)
        @test any(f -> occursin("inner", f), tb) && any(f -> occursin("outer", f), tb)
        @test !any(f -> occursin("call_target", f) || occursin("execute", f), tb)
        @test only(errored_targets(; store)).name == "bad"
        @test_call target_traceback(:bad; store)
        @test_call errored_targets(; store)
        # a macro target's traceback ends at its own line, not in Archer
        q = @pipeline begin
            @target w = 1
            @target bad = outer(w) error = :continue
        end
        make_targets(q; store, root = dir, io = devnull, force = true)
        tb = target_traceback(:bad; store)
        @test any(f -> occursin("outer", f), tb)
        @test !any(f -> occursin("Archer.", f), tb)
    end
end

@testitem "warnings are recorded even when the console logger drops them" begin
    using Logging
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(target(:w, () -> (@warn "quiet"; 1)))
        with_logger(NullLogger()) do
            make_targets(p; store, root = dir, io = devnull)
        end
        @test Archer.read_meta(Archer.open_store(store), :w).warnings == ["quiet"]
    end
end

@testitem "a failed target leaves a workspace to rerun it from" setup = [JETChecks] begin
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p(fail) = assemble_pipeline(
            target(:x, () -> [1, 2, 3]),
            target(:y, x -> fail ? error("bad $(sum(x)) $(rand())") : sum(x)),
        )
        bad = p(true)
        err = try
            make_targets(bad; store, root = dir, io = devnull)
        catch e
            e
        end
        @test err isa TargetError
        @test err.target == "y"
        @test target_workspace(:y; store) == (x = [1, 2, 3],)
        rerun = try
            rerun_target(bad, :y; store)
        catch e
            e
        end
        @test sprint(showerror, rerun) == sprint(showerror, err.exception) # same seed, same error
        @test_call target_workspace(:y; store)
        @test_call rerun_target(bad, :y; store, root = dir)
        ws = @target_workspace y store = store
        # a new global is only visible to code compiled afterwards, as at the REPL
        @test Base.invokelatest(getproperty, @__MODULE__, :x) == [1, 2, 3] == ws.x
        make_targets(p(false); store, root = dir, io = devnull)
        @test_throws "no workspace" target_workspace(:y; store)
    end
end

@testitem "make_targets throws TargetError carrying the target's stacktrace" setup = [
    JETChecks,
] begin
    inner_fail() = error("oopsies")
    outer_fail() = inner_fail()
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(target(:failing, () -> outer_fail()))
        for jobs in (1, 2)
            err = try
                make_targets(p; store, root = dir, io = devnull, jobs)
                nothing
            catch e
                e
            end
            @test err isa TargetError
            @test err.target == "failing"
            @test err.exception isa ErrorException
            @test err.traceback == target_traceback(:failing; store)
            msg = sprint(showerror, err)
            @test occursin("Target `failing` failed: oopsies", msg)
            @test occursin("Target stacktrace:", msg)
            @test occursin("inner_fail", msg)
            @test occursin("outer_fail", msg)
            @test !occursin("run_jobs!", msg)
            # error_message keeps the concise first line without the stacktrace
            short = Archer.error_message(err; limit = 160)
            @test occursin("failing", short) && occursin("oopsies", short)
            @test !occursin("Target stacktrace:", short)
        end

        # Branching target failure also wraps the branch key and traceback
        branch_fail(x) = x < 0 ? error("neg $x") : x
        bp = assemble_pipeline(
            target(:xs, () -> [1, -2]),
            target(:ys, xs -> branch_fail(xs); pattern = :xs),
        )
        berr = try
            make_targets(bp; store = joinpath(dir, "_branch"), root = dir, io = devnull)
            nothing
        catch e
            e
        end
        @test berr isa TargetError
        @test startswith(berr.target, "ys/")
        @test any(f -> occursin("branch_fail", f), berr.traceback)
        @test occursin("branch_fail", sprint(showerror, berr))
        @test_call sprint(showerror, berr)
    end
end
