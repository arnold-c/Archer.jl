## Running jobs, one at a time or concurrently
##
## Only the scheduler task (the one that called `make_targets`) plans, commits and
## touches the `BuildContext`. Spawned jobs only `execute`, and hand their
## `JobResult` back through one `Channel`, the only object tasks share.

const CURRENT_SLOTS = ScopedValue{Int}(0)

"The key of the job running in this task (or a task it started), else `nothing`."
const CURRENT_JOB = ScopedValue{Union{Nothing, String}}(nothing)

"""
    target_slots()

The number of job slots granted to the target that is currently running (see
the `slots` option of [`target`](@ref) and `jobs` of [`make_targets`](@ref)), for
sizing the target's own parallelism, e.g.
`OhMyThreads.tmap(f, xs; ntasks = target_slots())`. Errors outside a target.
"""
function target_slots()
    slots = CURRENT_SLOTS[]
    slots == 0 && error("target_slots() is only available while a target is running")
    return slots
end

"How many of the `jobs` slots target `t` occupies while it runs."
job_slots(t::Target, jobs::Int) = t.slots === :all ? jobs : min(t.slots::Int, jobs)

"Resolve `make_targets`'s `jobs` option to a number of slots."
function resolve_jobs(jobs)
    jobs === :auto && return Threads.nthreads(:default)
    (jobs isa Integer && jobs >= 1) ||
        throw(ArgumentError("jobs must be a positive integer or `:auto`, got `$jobs`"))
    return Int(jobs)
end

"`jobs` as given to `make_targets`, or the preference when it is `nothing` (only then is the preference read)."
chosen_jobs(jobs) = jobs === nothing ? jobs_preference() : jobs

"""
Run `job` with `slots` granted. A spawned job never throws, so it always
reports back; a job run in the scheduler task (`inline`) rethrows an
interrupt (Ctrl-C), which stops the build.
"""
function execute_granted(job::Job, slots::Int; inline::Bool = false)
    try
        return with(() -> execute(job), CURRENT_SLOTS => slots, CURRENT_JOB => job.key)
    catch e
        inline && e isa InterruptException && rethrow()
        return JobResult(job, nothing, "", (;), 0.0, e, catch_backtrace())
    end
end

"""
    run_jobs!(ctx, queue, executor; keep_going)

Plan, execute and commit every target in `queue`, running up to `jobs` slots'
worth of jobs at once (the executor's capacity). Ready targets that need no job
(up to date, or blocked by a failed upstream) are settled first, wherever they
are in the queue. Ready jobs start strictly in queue order: when the next
one does not fit, the scheduler waits rather than letting smaller jobs overtake
it. With `jobs = 1`, and for `deployment = :main` targets, jobs run in this
task. After a failure without `keep_going`, nothing new starts, running jobs
are committed, and the failure is rethrown.
"""
function run_jobs!(
    ctx::BuildContext,
    queue::ReadyQueue,
    executor::Executor;
    keep_going::Bool,
    prefetch::Int = capacity(executor),
)
    jobs = capacity(executor)
    state = (
        ready_jobs = Job[],
        scheduled = ScheduledJob[],
        executor,
        running = Ref(0),
        pool = slot_pool(executor),
        prefetch = prefetch,
    )
    failure = Ref{Any}(nothing)
    try
        while true
            step!(state, queue, failure; finished = false)
            # start as much as fits before waiting for a result
            while failure[] === nothing
                settle_ready!(ctx, queue)
                plan_ready!(ctx, queue, state)
                prefetch_ready!(ctx, state)
                dispatch!(ctx, queue, state, failure; jobs, keep_going) || break
            end
            if state.running[] == 0
                idle = isempty(state.ready_jobs) && isempty(state.scheduled) && !has_ready(queue)
                (failure[] !== nothing || idle) && break
                continue
            end
            r = take_result!(executor)
            state.running[] -= 1
            release!(state.pool, r.job.key)
            if r.exception isa WorkerLost
                lose!(state.pool, r.exception.pid)
                if !r.exception.started
                    requeue!(ctx, state, r)
                    continue
                end
            end
            handle_result!(ctx, queue, r, failure; keep_going)
        end
        step!(state, queue, failure; finished = true)
    catch e
        e isa InterruptException || rethrow()
        abandon!(ctx, state)
        rethrow()
    end
    failure[] === nothing || throw(failure[])
    return nothing
end

"""
A function that tests set to watch the scheduler: it is called with a
snapshot at each turn of the loop in `run_jobs!`, and once more when
the loop ends (`finished`). `nothing` otherwise.
"""
const SCHEDULER_STEP = ScopedValue{Union{Nothing, Function}}(nothing)

function step!(state, queue::ReadyQueue, failure; finished::Bool)
    f = SCHEDULER_STEP[]
    f === nothing && return nothing
    f((;
        running = state.running[],
        pending = length(state.ready_jobs) + length(state.scheduled),
        ready = length(queue.ready),
        failed = failure[] !== nothing,
        finished,
    ))
    return nothing
end

"""
Settle the ready targets that need no job, and those that become ready as a
result: they never wait for a slot, so a build reports every up-to-date target
before its first job, and a target whose upstream was rebuilt to the same value
is settled as soon as that upstream finishes.
"""
function settle_ready!(ctx::BuildContext, queue::ReadyQueue)
    settled = true
    while settled
        settled = false
        for name in copy(queue.ready)
            t = get_target(ctx.pipeline, name)
            needs_job(ctx, t) && continue
            remove_ready!(queue, name)
            plan!(ctx, t) # records it as up to date or blocked
            finish_target!(ctx, queue, name)
            settled = true
        end
    end
    return nothing
end

# Branching targets are planned as usual: whether a branch needs a job is
# decided branch by branch.
function needs_job(ctx::BuildContext, t::Target)
    is_import(t) &&
        return false # settled before any job starts, so a failed check stops at once
    t.pattern === nothing || return true
    isempty(upstream_failures(ctx, t)) || return false
    d = decision_for!(ctx, t)
    return d.reason !== nothing && d.cached === nothing
end

# Plan ready targets until some job is waiting to start (or nothing is ready).
function plan_ready!(ctx::BuildContext, queue::ReadyQueue, state)
    while isempty(state.ready_jobs) && isempty(state.scheduled) && has_ready(queue)
        name = pop_ready!(queue)
        jobs = plan!(ctx, get_target(ctx.pipeline, name))
        if isempty(jobs) && !haskey(ctx.branching, name)
            finish_target!(ctx, queue, name)
        else
            foreach(job -> event!(ctx, job.key, :queued), jobs)
            queued!(ctx.display, length(jobs))
            append!(state.scheduled, jobs)
        end
    end
end

# Materialize at most `state.prefetch` upcoming scheduled jobs so memory stays
# bounded to running + lookahead jobs even for targets with thousands of branches.
function prefetch_ready!(ctx::BuildContext, state)
    while length(state.ready_jobs) < state.prefetch && !isempty(state.scheduled)
        sj = popfirst!(state.scheduled)
        push!(state.ready_jobs, materialize_job(ctx, sj, state.executor))
    end
    return nothing
end

pending_count(state) = length(state.ready_jobs) + length(state.scheduled)

# Start pending jobs in order while they fit; returns whether any job started.
function dispatch!(ctx::BuildContext, queue::ReadyQueue, state, failure; jobs, keep_going)
    started = false
    foreach(pid -> lose!(state.pool, pid), lost_workers(state.executor))
    while pending_count(state) > 0
        if !live(state.pool)
            failure[] = something(failure[], NoWorkersLeft(pending_count(state)))
            return started
        end
        next_target = isempty(state.ready_jobs) ?
            first(state.scheduled).target :
            first(state.ready_jobs).target
        slots = job_slots(next_target, jobs)
        fits(state.pool, slots) || return started
        job = isempty(state.ready_jobs) ?
            materialize_job(ctx, popfirst!(state.scheduled), state.executor) :
            popfirst!(state.ready_jobs)
        log_start!(ctx, job)
        started = true
        if runs_inline(state.executor, job)
            r = execute_granted(job, slots; inline = true)
            handle_result!(ctx, queue, r, failure; keep_going)
            return started # planning may have new work now
        end
        grant = acquire!(state.pool, job.key, slots)
        state.running[] += 1
        submit!(state.executor, job, grant.slots, grant.place)
        prefetch_ready!(ctx, state)
    end
    return started
end

"Queue a job again whose worker died before the job started, to run elsewhere."
function requeue!(ctx::BuildContext, state, r::JobResult)
    job = r.job
    finished!(ctx.display, job)
    log!(
        ctx,
        "↻ $(job.key): worker $(r.exception.pid) died before the job started; queued again",
    )
    event!(ctx, job.key, :queued)
    queued!(ctx.display, 1)
    pushfirst!(state.ready_jobs, job)
    return nothing
end

"Every worker of the build has died, with `pending` jobs still to start."
struct NoWorkersLeft <: Exception
    pending::Int
end
Base.showerror(io::IO, e::NoWorkersLeft) = print(
    io,
    "every worker has died; $(e.pending) job(s) could not start",
)

function handle_result!(
    ctx::BuildContext,
    queue::ReadyQueue,
    r::JobResult,
    failure;
    keep_going,
)
    finished!(ctx.display, r.job)
    done = try
        commit!(ctx, r; keep_going = keep_going || failure[] !== nothing)
    catch e
        e isa InterruptException && rethrow()
        failure[] === nothing && (failure[] = e)
        true
    end
    done && finish_target!(ctx, queue, r.job.target.name)
    return nothing
end

function finish_target!(ctx::BuildContext, queue::ReadyQueue, name::Symbol)
    t = get_target(ctx.pipeline, name)
    release!(ctx, t)
    target_done!(ctx.display, t)
    ctx.observe(ctx)
    finish!(queue, name)
    return nothing
end

# On interrupt: commit nothing more, but wait for running jobs (they cannot be
# killed) unless interrupted again.
function abandon!(ctx::BuildContext, state)
    state.running[] == 0 && return
    log!(
        ctx,
        "interrupted: waiting for $(state.running[]) running job(s); interrupt again to abandon them",
    )
    try
        foreach(_ -> take_result!(state.executor), 1:state.running[])
    catch
    end
end

"Sort the summary's lists into build order, whatever order jobs finished in."
function sort_summary!(s::BuildSummary, p::Pipeline)
    position = Dict(name => i for (i, name) in enumerate(p.order))
    for list in (s.built, s.restored, s.skipped, s.errored, s.blocked)
        sort!(list; by = n -> position[n])
    end
    return s
end

@testmodule Concurrency begin
    using Archer
    export reset!, meet, enter_exit, LOG, build

    const EVENTS = Dict{Symbol, Base.Event}()
    const LOG = Tuple{Symbol, Symbol, UInt}[]
    const LOG_LOCK = ReentrantLock()

    reset!() = (empty!(EVENTS); empty!(LOG); nothing)

    "Signal `me`, then wait (up to `timeout` seconds) for `other`: only succeeds when both run concurrently."
    function meet(me::Symbol, other::Symbol; timeout = 10.0)
        lock(LOG_LOCK) do
            notify(get!(Base.Event, EVENTS, me))
            get!(Base.Event, EVENTS, other)
        end
        ev = lock(() -> EVENTS[other], LOG_LOCK)
        return timedwait(() -> ev.set, timeout; pollint = 0.01) === :ok
    end

    "Log entry and exit around a short pause; returns the slots granted."
    function enter_exit(name::Symbol; pause = 0.05)
        lock(() -> push!(LOG, (name, :enter, objectid(current_task()))), LOG_LOCK)
        sleep(pause)
        slots = target_slots()
        lock(() -> push!(LOG, (name, :exit, objectid(current_task()))), LOG_LOCK)
        return slots
    end

    build(p, dir; kwargs...) = make_targets(
        p;
        store = joinpath(dir, "_targets"),
        root = dir,
        io = devnull,
        kwargs...,
    )

    "Names that ran at some point while `name` ran, and the most that ran alongside it at once."
    function overlapping(name)
        running = Set{Symbol}()
        seen = Set{Symbol}()
        most = 0
        for (n, event, _) in LOG
            event === :enter ? push!(running, n) : delete!(running, n)
            if name in running
                others = setdiff(running, [name])
                union!(seen, others)
                most = max(most, length(others))
            end
        end
        return (; seen, most)
    end
    export overlapping
end

@testitem "independent targets run concurrently with jobs > 1" tags = [
    :concurrency,
] setup = [Concurrency] begin
    reset!()
    p = assemble_pipeline(
        target(:a, () -> Concurrency.meet(:a, :b)),
        target(:b, () -> Concurrency.meet(:b, :a)),
        target(:both, (a, b) -> a && b),
    )
    mktempdir() do dir
        s = build(p, dir; jobs = 2)
        @test s.built == [:a, :b, :both] # sorted into build order
        @test read_target(:both; store = joinpath(dir, "_targets"))
    end
    reset!()
    q = assemble_pipeline(
        target(:a, () -> Concurrency.meet(:a, :b; timeout = 0.2)),
        target(:b, () -> Concurrency.meet(:b, :a; timeout = 0.2)),
    )
    mktempdir() do dir
        build(q, dir; jobs = 1)
        @test !read_target(:a; store = joinpath(dir, "_targets")) # one job at a time
    end
end

@testitem "deployment = :main runs in the calling task, one at a time" tags = [
    :concurrency,
] setup = [Concurrency] begin
    reset!()
    p = assemble_pipeline(
        target(:m1, () -> Concurrency.enter_exit(:m1); deployment = :main),
        target(:m2, () -> Concurrency.enter_exit(:m2); deployment = :main),
        target(:s1, () -> Concurrency.enter_exit(:s1)),
        target(:s2, () -> Concurrency.enter_exit(:s2)),
    )
    mktempdir() do dir
        build(p, dir; jobs = 4)
    end
    tasks = Dict(n => t for (n, e, t) in LOG if e === :enter)
    me = objectid(current_task())
    @test tasks[:m1] == me && tasks[:m2] == me
    @test tasks[:s1] != me
    @test !(:m2 in overlapping(:m1).seen)
end

@testitem "slots = :all runs alone, is not overtaken, and sees all slots" tags = [
    :concurrency,
] setup = [Concurrency] begin
    reset!()
    p = assemble_pipeline(
        target(:a, () -> Concurrency.enter_exit(:a)),
        target(:b, () -> Concurrency.enter_exit(:b)),
        target(:big, () -> Concurrency.enter_exit(:big); slots = :all),
        target(:c, () -> Concurrency.enter_exit(:c)),
        target(:pair, () -> Concurrency.enter_exit(:pair; pause = 0.3); slots = 2),
        target(:d, () -> Concurrency.enter_exit(:d)),
        target(:e, () -> Concurrency.enter_exit(:e)),
        target(:f, () -> Concurrency.enter_exit(:f)),
    )
    mktempdir() do dir
        build(p, dir; jobs = 4)
        store = joinpath(dir, "_targets")
        @test read_target(:big; store) == 4
        @test read_target(:a; store) == 1
        @test read_target(:pair; store) == 2
    end
    @test isempty(overlapping(:big).seen)
    entered = [n for (n, e, _) in LOG if e === :enter]
    # a and b started first; c is declared after big, so it waits for big
    @test findfirst(==(:big), entered) < findfirst(==(:c), entered)
    @test 1 <= overlapping(:pair).most <= 2
end

@testitem "a failure lets running jobs commit, then stops the build" tags = [
    :concurrency,
] setup = [Concurrency] begin
    p = assemble_pipeline(
        target(:bad, () -> error("boom")),
        target(:slow, () -> (sleep(0.3); 1)),
        target(:after, slow -> slow + 1),
    )
    mktempdir() do dir
        @test_throws "boom" build(p, dir; jobs = 2)
        store = joinpath(dir, "_targets")
        @test read_target(:slow; store, on_outdated = :ignore) == 1
        @test !isfile(joinpath(store, "meta", "after.toml"))
        s = build(p, dir; jobs = 2, keep_going = true)
        @test s.errored == [:bad] && s.built == [:after] && s.skipped == [:slow]
    end
end

@testitem "branches run as concurrent jobs" tags = [:concurrency] setup = [
    Concurrency,
] begin
    reset!()
    p = assemble_pipeline(
        target(:grid, () -> [:x, :y]),
        target(
            :met,
            grid -> Concurrency.meet(grid, grid === :x ? :y : :x);
            pattern = :grid,
        ),
    )
    mktempdir() do dir
        s = build(p, dir; jobs = 2)
        @test length(s.branches[:met]) == 2
        @test all(read_target(:met; store = joinpath(dir, "_targets")))
    end
end

@testitem "property: builds respect dependencies, slots and failures at any jobs" tags = [
    :verification,
] setup = [Properties, Schedules] begin
    using Archer: open_store, read_events, SCHEDULER_STEP

    # Each target adds its number to its dependencies' values (`nothing`, from a
    # failed `error = :null` target, counts as 0), or fails. Every choice shrinks
    # towards the first value it is sampled from: the simplest.
    spec_target = @composed (
        back = Data.Vectors(Data.Integers(1, 4); max_size = 3),
        slots = Data.SampledFrom([1, 1, 2, :all]),
        main = Data.SampledFrom([false, false, false, true]),
        fails = Data.SampledFrom([false, false, false, true]),
        error = Data.SampledFrom([:stop, :continue, :null]),
        pause = Data.SampledFrom([0.0, 0.002, 0.01]),
    ) -> (; back, slots, main, fails, error, pause)
    # dependencies are drawn as how far back they are, so pipelines are acyclic
    dep_indices(i, s) = sort!(unique(i - k for k in s.back if k < i))
    name(i) = Symbol(:t, i)
    index(n) = parse(Int, String(n)[2:end])

    # (target, :enter or :exit, slots granted, task) in the order they happened
    const LOG = Tuple{Symbol, Symbol, Int, UInt}[]
    const LOG_LOCK = ReentrantLock()
    note!(entry) = lock(() -> push!(LOG, entry), LOG_LOCK)
    function run_logged(n, i, s, xs)
        note!((n, :enter, target_slots(), objectid(current_task())))
        try
            sleep(s.pause)
            s.fails && error("planned failure of $n")
            return i + sum(x -> something(x, 0), xs; init = 0)
        finally
            note!((n, :exit, 0, objectid(current_task())))
        end
    end

    function pipeline(spec)
        targets = map(enumerate(spec)) do (i, s)
            n = name(i)
            return target(
                n,
                (xs...) -> run_logged(n, i, s, xs);
                deps = name.(dep_indices(i, s)),
                slots = s.slots,
                deployment = s.main ? :main : :spawn,
                s.error,
            )
        end
        return assemble_pipeline(targets...)
    end

    "Each target's outcome and value, worked out from the pipeline alone."
    function model(spec)
        outcome, value = Symbol[], Union{Nothing, Int}[]
        for (i, s) in enumerate(spec)
            deps = dep_indices(i, s)
            blocks(d) = outcome[d] === :blocked ||
                (outcome[d] === :errored && spec[d].error !== :null)
            push!(outcome, any(blocks, deps) ? :blocked : s.fails ? :errored : :built)
            push!(
                value,
                outcome[i] === :built ?
                    i + sum(d -> something(value[d], 0), deps; init = 0) :
                    nothing,
            )
        end
        return outcome, value
    end

    granted(s, jobs) = s.slots === :all ? jobs : min(s.slots, jobs)

    "Whether the targets that ran waited for their dependencies, got their slots and never exceeded `jobs`."
    function ran_well(spec, jobs, me)
        position = Dict((n, ev) => k for (k, (n, ev, _, _)) in enumerate(LOG))
        entered = [(n, slots, task) for (n, ev, slots, task) in LOG if ev === :enter]
        allunique(first.(entered)) || return false # nothing runs twice
        for (n, slots, task) in entered
            i = index(n)
            s = spec[i]
            slots == granted(s, jobs) || return false
            (s.main || jobs == 1) && task != me && return false # runs in the calling task
            for d in dep_indices(i, s)
                get(position, (name(d), :exit), typemax(Int)) < position[(n, :enter)] ||
                    return false
            end
        end
        used = 0
        for (n, ev, _, _) in LOG
            used += (ev === :enter ? 1 : -1) * granted(spec[index(n)], jobs)
            used <= jobs || return false
        end
        return true
    end

    "The last outcome the store's events give each target, and whether events are well ordered."
    function event_outcomes(store, keep_going, spec)
        events = filter(e -> !isempty(e.key), read_events(open_store(store)))
        final = Dict{Symbol, Symbol}()
        running = Set{String}()
        stopped = false
        for e in events
            if e.status === :started
                stopped &&
                    return final, false # nothing starts once a failure stops the build
                push!(running, e.key)
            elseif e.status in (:built, :errored, :blocked, :skipped)
                delete!(running, e.key)
                final[Symbol(e.key)] = e.status
                stopped |= e.status === :errored &&
                    !keep_going &&
                    spec[index(e.key)].error === :stop
            end
        end
        return final, isempty(running) # every job that started was committed
    end

    expected(outcome, o) = Set(name(i) for i in eachindex(outcome) if outcome[i] === o)

    "The scheduler turned more often than its jobs can explain."
    struct Livelock <: Exception end

    """
    Call `build()` while watching the scheduler. Returns its result (or the
    exception it threw), and whether the scheduler ended tidily: nothing running,
    and nothing left unless it failed. More than `10 × njobs + 10` turns throw
    `Livelock`, so a livelock fails the property instead of hanging it.
    """
    function watched(build, njobs)
        turns = Ref(0)
        tidy = Ref(false)
        function watch(s)
            (turns[] += 1) > 10 * njobs + 10 && throw(Livelock())
            s.finished &&
                (tidy[] = s.running == 0 && (s.failed || s.pending == s.ready == 0))
            return nothing
        end
        result = try
            Archer.with(build, SCHEDULER_STEP => watch)
        catch e
            e
        end
        result isa Livelock && return result, false
        return result, tidy[]
    end

    report = @check config = check_config(;
        max_examples = 60,
    ) rng = property_rng() function builds_respect_the_schedule(
        spec = sized(spec_target, 8),
        jobs = Data.SampledFrom([1, 2, 4]),
        keep_going = Data.Booleans(),
        executor = Data.SampledFrom([:tasks, :scripted]),
        choices = Data.Vectors(Data.Integers(1, 8); max_size = 20),
    )
        empty!(LOG)
        outcome, value = model(spec)
        stops = !keep_going &&
            any(i -> outcome[i] === :errored && spec[i].error === :stop, eachindex(spec))
        dir = mktempdir()
        store = joinpath(dir, "_targets")
        # the scripted executor runs a job when it is submitted, so the log's
        # slot check is trivial there; it checks its own slots instead
        scripted = executor === :scripted ?
            ScriptedExecutor(chooser(choices); per_worker = jobs) :
            nothing
        result, tidy = watched(length(spec)) do
            make_targets(
                pipeline(spec);
                store,
                root = dir,
                io = devnull,
                jobs,
                keep_going,
                executor = scripted,
            )
        end
        tidy || return false
        if result isa Exception
            (stops && occursin("planned failure", sprint(showerror, result))) ||
                throw(result)
        end
        summary = result isa Exception ? nothing : result
        stops == (summary === nothing) || return false
        ran_well(spec, jobs, objectid(current_task())) || return false
        final, ordered = event_outcomes(store, keep_going, spec)
        ordered || return false
        # every outcome recorded is the model's; without a stop, every target has one
        all(n -> final[n] === outcome[index(n)], keys(final)) || return false
        stops && return true
        length(final) == length(spec) || return false
        Set(summary.built) == expected(outcome, :built) || return false
        Set(summary.errored) == expected(outcome, :errored) || return false
        Set(summary.blocked) == expected(outcome, :blocked) || return false
        return all(
            i -> read_target(name(i); store) == value[i],
            filter(i -> outcome[i] === :built, eachindex(spec)),
        )
    end
    @test check_result(report).holds

    # An interrupt at any take: nothing finishing after it is committed, and one
    # clean build then gives every target the model's outcome and value.
    interrupts = @check config = check_config(;
        max_examples = 60,
    ) rng = property_rng() function interrupted_builds_recover(
        spec = sized(spec_target, 8),
        jobs = Data.SampledFrom([1, 2, 4]),
        choices = Data.Vectors(Data.Integers(1, 8); max_size = 20),
        interrupt_at = Data.Integers(1, 8),
    )
        empty!(LOG)
        outcome, value = model(spec)
        dir = mktempdir()
        store = joinpath(dir, "_targets")
        build(; kwargs...) = make_targets(
            pipeline(spec);
            store,
            root = dir,
            io = devnull,
            keep_going = true,
            kwargs...,
        )
        e = ScriptedExecutor(chooser(choices); per_worker = jobs, interrupt_at)
        result, tidy = watched(() -> build(; executor = e), length(spec))
        result isa Exception && !(result isa InterruptException) && throw(result)
        # an interrupted build skips its last step; one that was not must be tidy
        (e.interrupted || tidy) || return false
        committed = Set(
            ev.key
            for ev in read_events(open_store(store))
            if ev.status in (:built, :errored)
        )
        isdisjoint(committed, e.drained) || return false
        summary, tidy = watched(() -> build(; jobs), length(spec))
        summary isa Exception && throw(summary)
        tidy || return false
        Set(summary.errored) == expected(outcome, :errored) || return false
        Set(summary.blocked) == expected(outcome, :blocked) || return false
        Set([summary.built; summary.skipped]) == expected(outcome, :built) || return false
        return all(
            i -> read_target(name(i); store) == value[i],
            filter(i -> outcome[i] === :built, eachindex(spec)),
        )
    end
    @test check_result(interrupts).holds
end

@testitem "property: a lost worker fails only the jobs that were on it" tags = [
    :verification,
] setup = [Properties, Schedules] begin
    using Archer: open_store, read_events, NoWorkersLeft

    spec_target = @composed (
        back = Data.Vectors(Data.Integers(1, 4); max_size = 3),
        slots = Data.SampledFrom([1, 1, 2, :all]),
    ) -> (; back, slots)
    dep_indices(i, s) = sort!(unique(i - k for k in s.back if k < i))
    name(i) = Symbol(:t, i)
    pipeline(spec) = assemble_pipeline((
        target(
            name(i),
            (xs...) -> i + sum(xs; init = 0);
            deps = name.(dep_indices(i, s)),
            slots = s.slots,
        )
        for (i, s) in enumerate(spec)
    )...)
    "Each target's value when built: its number plus its dependencies' values."
    function values_of(spec)
        v = Int[]
        for (i, s) in enumerate(spec)
            push!(v, i + sum(d -> v[d], dep_indices(i, s); init = 0))
        end
        return v
    end
    "The targets downstream of `failed`, which a keep-going build blocks."
    function blocked_by(spec, failed)
        blocked = Set{Symbol}()
        for (i, s) in enumerate(spec)
            any(d -> name(d) in failed || name(d) in blocked, dep_indices(i, s)) &&
                push!(blocked, name(i))
        end
        return blocked
    end

    report = @check config = check_config(;
        max_examples = 80,
    ) rng = property_rng() function lost_worker_fails_only_its_jobs(
        spec = sized(spec_target, 6),
        workers = Data.Integers(1, 3),
        per_worker = Data.Integers(1, 2),
        kill_at = Data.Integers(1, 8),
        victim = Data.Integers(1, 3),
        silent = Data.Booleans(),
        choices = Data.Vectors(Data.Integers(1, 8); max_size = 20),
    )
        # a silent death is only noticed when a job reaches the dead worker:
        # that job never started, so it must run elsewhere rather than fail
        e = ScriptedExecutor(
            chooser(choices);
            workers,
            per_worker,
            kill_at,
            victim = mod1(victim, workers),
            silent,
        )
        dir = mktempdir()
        store = joinpath(dir, "_targets")
        summary = try
            make_targets(
                pipeline(spec);
                store,
                root = dir,
                io = devnull,
                executor = e,
                keep_going = true,
            )
        catch err
            err isa NoWorkersLeft || rethrow()
            nothing
        end
        isempty(e.sent_to_dead) || return false
        events = read_events(open_store(store))
        lost = Set(Symbol.(e.lost))
        Set(Symbol(ev.key) for ev in events if ev.status === :errored) == lost ||
            return false
        # the build stops only once no worker is left
        summary === nothing && return length(e.dead) == workers
        blocked = blocked_by(spec, lost)
        Set(summary.errored) == lost && Set(summary.blocked) == blocked || return false
        v = values_of(spec)
        built = [i for i in eachindex(spec) if !(name(i) in lost || name(i) in blocked)]
        Set(summary.built) == Set(name.(built)) || return false
        return all(i -> read_target(name(i); store, on_outdated = :ignore) == v[i], built)
    end
    @test check_result(report).holds
end

@testitem "every schedule of a small pipeline builds the same store" tags = [
    :verification,
    :concurrency,
] setup = [Schedules] begin
    pipelines = [
        "diamond" => assemble_pipeline(
            target(:a, () -> 1),
            target(:b, a -> a + 1),
            target(:c, a -> a * 10),
            target(:d, (b, c) -> b + c),
        ),
        "slots = :all" => assemble_pipeline(
            target(:x, () -> 1),
            target(:y, () -> 2),
            target(:big, x -> x * 100; slots = :all),
            target(:z, y -> y + 1),
            target(:w, (big, z) -> big + z),
        ),
        "two :main targets" => assemble_pipeline(
            target(:m1, () -> 1; deployment = :main),
            target(:m2, () -> 2; deployment = :main),
            target(:s1, () -> 3),
            target(:s2, () -> 4),
            target(:sum, (m1, m2, s1, s2) -> m1 + m2 + s1 + s2),
        ),
        "three branches" => assemble_pipeline(
            target(:grid, () -> [1, 2, 3]),
            target(:each, grid -> grid * 2; pattern = :grid),
            target(:total, each -> sum(each)),
        ),
    ]
    # two slots shared in this process, and two workers with one each
    executors = [
        choose -> ScriptedExecutor(choose; per_worker = 2),
        choose -> ScriptedExecutor(choose; workers = 2, per_worker = 1),
    ]
    values(p, store) = Dict(n => read_target(n; store, on_outdated = :ignore) for n in p.order)
    build(p, store; kwargs...) = make_targets(
        p;
        store,
        root = dirname(store),
        io = devnull,
        kwargs...,
    )
    limit = 5_000
    for (label, p) in pipelines, executor in executors
        reference = joinpath(mktempdir(), "_targets")
        build(p, reference; jobs = 1)
        expected = values(p, reference)
        mismatches = 0
        runs = explore_schedules(; limit) do choose
            store = joinpath(mktempdir(), "_targets")
            s = build(p, store; executor = executor(choose))
            (s.built == p.order && values(p, store) == expected) || (mismatches += 1)
        end
        # every schedule was explored, and there was a choice to make
        @test (label, 1 < runs < limit) == (label, true)
        @test (label, mismatches) == (label, 0)
    end
end

@testitem "an interrupt in a job run in the scheduler task stops the build" tags = [
    :concurrency,
] begin
    using Archer: open_store, read_meta
    interrupted() = throw(InterruptException())
    # with one slot every job runs in the scheduler task; with more, :main ones do
    alone = assemble_pipeline(target(:a, interrupted), target(:b, () -> 2))
    main = assemble_pipeline(target(:a, interrupted; deployment = :main), target(:b, () -> 2))
    for (p, jobs) in ((alone, 1), (main, 2)), keep_going in (false, true)
        mktempdir() do dir
            store = joinpath(dir, "_targets")
            @test_throws InterruptException make_targets(
                p;
                store,
                root = dir,
                io = devnull,
                jobs,
                keep_going,
            )
            @test read_meta(open_store(store), :a) === nothing # not recorded as a failure
        end
    end
end

@testitem "up-to-date targets are reported before the first job starts" begin
    # `slow` is rebuilt; `b` and `c` are up to date but declared after it, so a
    # queue taken strictly in order would build `slow` first.
    pipeline(v) = assemble_pipeline(
        target(:a, () -> 1),
        target(:slow, () -> v),
        target(:b, a -> a + 1),
        target(:c, b -> b + 1),
        target(:d, slow -> slow),
    )
    for jobs in (1, 2)
        mktempdir() do dir
            store = joinpath(dir, "_targets")
            make_targets(pipeline(1); store, root = dir, io = devnull, jobs)
            io = IOBuffer()
            s = make_targets(pipeline(2); store, root = dir, io, jobs, progress = :lines)
            lines = split(String(take!(io)), '\n')
            first_job = findfirst(l -> occursin(r"[▶✔] slow", l), lines)
            up_to_date(n) = findfirst(l -> occursin("· $n up to date", l), lines)
            @test all(n -> up_to_date(n) < first_job, (:a, :b, :c))
            @test s.built == [:slow, :d]
            @test s.skipped == [:a, :b, :c]
        end
    end
end

@testitem "jobs = :auto gives one slot per default thread" begin
    using Archer: TaskExecutor, capacity
    @test capacity(TaskExecutor(:auto)) == Threads.nthreads(:default)
    @test capacity(TaskExecutor(3)) == 3
    @test_throws "jobs must be a positive integer" TaskExecutor(:many)
end

@testitem "the jobs default comes from the Archer preference" begin
    using Archer: jobs_preference
    @test jobs_preference() == 1
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        prefer(value) = write(
            joinpath(dir, "LocalPreferences.toml"),
            "[Archer]\njobs = $value\n",
        )
        pushfirst!(LOAD_PATH, dir)
        try
            prefer("4")
            @test jobs_preference() == 4
            prefer("\"auto\"")
            @test jobs_preference() == :auto
            for bad in ("0", "\"many\"", "2.5")
                prefer(bad)
                @test_throws "the `jobs` preference of Archer" jobs_preference()
            end
            # an explicit `jobs` never reads the (here invalid) preference
            @test Archer.chosen_jobs(2) == 2
            @test Archer.chosen_jobs(:auto) == :auto
            @test_throws "the `jobs` preference of Archer" Archer.chosen_jobs(nothing)
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "the package never reasons about thread ids" begin
    banned = ["thread" * "id(", "@" * "threads"]
    dir = joinpath(pkgdir(Archer), "src")
    for file in readdir(dir; join = true)
        text = read(file, String)
        @test !any(b -> occursin(b, text), banned)
    end
end
