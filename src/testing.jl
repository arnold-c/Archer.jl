# Fixtures shared by test items. These only run under the test runner.

@testmodule SourceFixtures begin
    using Archer
    export load_source, build_source, outdated_source, read_values

    "Write `code` to a temp file and include it into a fresh module."
    function load_source(code::AbstractString; dir = mktempdir(), name = "src.jl")
        path = joinpath(dir, name)
        write(path, code)
        m = Module(:Fixture)
        Core.eval(m, :(using Archer))
        Base.include(m, path)
        return m, path
    end

    "Load `code` (which must define `p`) from `dir` and run `make_targets` on it with the store in `dir`."
    function build_source(code::AbstractString, dir::AbstractString; kwargs...)
        m, _ = load_source(code; dir)
        p = Base.invokelatest(
            getproperty,
            m,
            :p,
        ) # `m.p` was defined after this method was compiled
        return make_targets(
            p;
            store = joinpath(dir, "_targets"),
            root = dir,
            io = devnull,
            kwargs...,
        )
    end

    "Like `build_source`, but report what `outdated_targets` says about the store in `dir`."
    function outdated_source(code::AbstractString, dir::AbstractString; kwargs...)
        m, _ = load_source(code; dir)
        p = Base.invokelatest(getproperty, m, :p)
        return outdated_targets(p; store = joinpath(dir, "_targets"), root = dir, kwargs...)
    end

    read_values(dir, names...) = map(
        n -> read_target(n; store = joinpath(dir, "_targets")),
        names,
    )
end

@testmodule ObjectFixtures begin
    using Archer: Record, format_fields, write_meta, write_object
    export store_object

    """
        store_object(s, key, value, format)

    Write `value` as the object of `key` in `format`, with the metadata a build
    records for it, so that it reads back in that format with its options. Returns
    the object's path.
    """
    function store_object(s, key, value, format)
        path = write_object(s, key, value; format)
        write_meta(s, key, Record(; format_fields(format)...))
        return path
    end
end

@testmodule Properties begin
    using Supposition: Supposition, Data, @check, @composed
    using Random: Xoshiro
    export Data,
        @check,
        @composed,
        check_config,
        property_rng,
        check_result,
        sized,
        plain_values

    """
        check_config(; max_examples)

    Options for `@check config = ...`: no example database in the repo, and the
    report is not recorded in the test set (check it with [`check_result`](@ref)).
    Pass the seed separately, as `rng = property_rng()`.
    """
    check_config(; max_examples::Int) = Supposition.CheckConfig(;
        rng = property_rng(),
        max_examples,
        record = false,
        db = false,
    )

    """
        property_rng(seed = 1)

    The generator for `@check rng = ...`: a fixed seed, so every run tries the same
    examples (change it to explore others). It must be passed to `@check` itself:
    Supposition 0.3 replaces the `rng` of a `config` with a randomly seeded one.
    """
    property_rng(seed = 1) = Xoshiro(seed)

    """
        check_result(report)

    `holds`: whether the property `@check` returned `report` for held. Assert it
    with `@test check_result(report).holds`: the test item runner finishes its test
    set in a world that predates `using Supposition`, so a recorded report would
    count as no tests, and its failures would pass silently. (A field, rather than
    a call, keeps `@test` from printing the whole report; `@check` has already
    printed the counterexample.)
    """
    check_result(report) = (; holds = Supposition.results(report).ispass)

    """
        sized(gen, most)

    Vectors of `n` values of `gen`, with `n` uniform in `1:most` (`Data.Vectors`
    favours short ones). `n` is drawn after the values, so it shrinks on its own.
    """
    sized(gen, most) = map(
        (xs, n) -> xs[1:n],
        Data.Vectors(gen; min_size = most, max_size = most),
        Data.Integers(1, most),
    )

    """
        plain_values()

    Nested plain data: integers of two widths, floats (with `-0.0` and `Inf`),
    booleans, strings, symbols, characters, `nothing` and `missing`, in vectors,
    matrices, tuples, named tuples, pairs, dicts, sets and expressions. Scalars come
    from small domains, so that equal values are drawn often; containers hold
    `Any`, so their types depend only on their kind and shape.
    """
    function plain_values()
        scalars = Data.OneOf(
            Data.Integers(-2, 2),
            map(Int32, Data.Integers(-2, 2)),
            Data.SampledFrom([0.0, -0.0, 0.5, 1.0, Inf]),
            Data.Booleans(),
            Data.SampledFrom(["", "a", "ab", "b"]),
            Data.SampledFrom([:a, :ab, :b]),
            Data.SampledFrom(['a', 'b']),
            Data.Just(nothing),
            Data.Just(missing),
        )
        few(v) = Data.Vectors(v; max_size = 3)
        extend(v) = Data.OneOf(
            map(xs -> Any[xs...], few(v)),
            map(
                xs -> reshape(Any[xs; xs], 2, :),
                Data.Vectors(v; min_size = 1, max_size = 2),
            ),
            map(xs -> (xs...,), few(v)),
            map(xs -> NamedTuple{Tuple(Symbol.(:k, eachindex(xs)))}(Tuple(xs)), few(v)),
            map(Pair, v, v),
            map(xs -> Dict{Any, Any}(xs), Data.Vectors(Data.Pairs(v, v); max_size = 3)),
            map(xs -> Set{Any}(xs), few(v)),
            map((h, xs) -> Expr(h, xs...), Data.SampledFrom([:call, :tuple]), few(v)),
        )
        return Data.recursive(extend, scalars; max_layers = 3)
    end
end

@testmodule Schedules begin
    using Archer:
        Archer,
        Executor,
        Job,
        JobResult,
        SharedSlots,
        WorkerSlots,
        WorkerLost,
        execute_granted
    export ScriptedExecutor, Stuck, chooser, explore_schedules

    "The scheduler waited for a result while nothing was running: a deadlock."
    struct Stuck <: Exception end

    """
        ScriptedExecutor(choose; workers = 0, per_worker = 1, kill_at = 0, victim = 1,
                         silent = false, interrupt_at = 0)

    Runs each job when it is submitted, in the calling task, and hands results
    back in the order `choose(n)` picks (an index into the `n` finished jobs), so
    a test decides the order of events. With `workers = 0` the build has
    `per_worker` slots in this process (like `jobs = per_worker`); otherwise
    workers `1:workers` have `per_worker` slots each, and at take number
    `kill_at` worker `victim` dies: the jobs still running on it (listed in
    `lost`) come back as `WorkerLost`. Jobs sent to a dead worker are listed in
    `sent_to_dead`, unless the death is `silent`: then `lost_workers` does not
    report it, and a job sent there comes back as `WorkerLost` without having
    started, as when a Distributed worker dies idle just before a job is sent to
    it. Overfilling a place is an error. Take number `interrupt_at`
    raises an interrupt, and so does the next take after `crashed` is set (from a
    fault point inside a job). Results taken after an interrupt, as `abandon!`
    drains the running jobs, are listed in `drained`.
    """
    mutable struct ScriptedExecutor <: Executor
        const choose::Function
        const workers::Int
        const per_worker::Int
        const kill_at::Int
        const victim::Int
        const silent::Bool
        const interrupt_at::Int
        const done::Vector{Tuple{JobResult, Int, Int}} # result, place, slots
        const load::Dict{Int, Int}
        const dead::Vector{Int}
        const lost::Vector{String}
        const sent_to_dead::Vector{String}
        const drained::Vector{String}
        takes::Int
        crashed::Bool
        interrupted::Bool
    end
    ScriptedExecutor(
        choose;
        workers = 0,
        per_worker = 1,
        kill_at = 0,
        victim = 1,
        silent = false,
        interrupt_at = 0,
    ) = ScriptedExecutor(
        choose,
        workers,
        per_worker,
        kill_at,
        victim,
        silent,
        interrupt_at,
        Tuple{JobResult, Int, Int}[],
        Dict{Int, Int}(),
        Int[],
        String[],
        String[],
        String[],
        0,
        false,
        false,
    )

    Archer.capacity(e::ScriptedExecutor) = max(e.workers, 1) * e.per_worker
    Archer.slot_pool(e::ScriptedExecutor) = e.workers == 0 ?
        SharedSlots(e.per_worker) :
        WorkerSlots(1:e.workers, e.per_worker)
    Archer.lost_workers(e::ScriptedExecutor) = e.silent ? Int[] : copy(e.dead)
    Archer.runs_inline(::ScriptedExecutor, job::Job) = job.target.deployment === :main

    function Archer.submit!(e::ScriptedExecutor, job::Job, slots::Int, place::Int)
        e.load[place] = get(e.load, place, 0) + slots
        e.load[place] <= e.per_worker ||
            error("place $place overfilled: $(e.load[place]) > $(e.per_worker) slots")
        if place in e.dead
            e.silent || push!(e.sent_to_dead, job.key)
            unstarted = JobResult(
                job,
                nothing,
                "",
                (;),
                0.0,
                WorkerLost(place, false),
                nothing,
            )
            push!(e.done, (unstarted, place, slots))
        else
            push!(e.done, (execute_granted(job, slots), place, slots))
        end
        return nothing
    end

    function Archer.take_result!(e::ScriptedExecutor)
        isempty(e.done) && throw(Stuck())
        e.takes += 1
        e.takes == e.kill_at && kill!(e, e.victim)
        if e.crashed || e.takes == e.interrupt_at
            e.crashed = false # abandon!'s takes then drain the rest normally
            e.interrupted = true
            throw(InterruptException())
        end
        r, place, slots = popat!(e.done, e.choose(length(e.done)))
        e.load[place] -= slots
        e.interrupted && push!(e.drained, r.job.key)
        (place in e.dead && !(r.exception isa WorkerLost)) || return r
        return JobResult(r.job, nothing, "", (;), 0.0, WorkerLost(place), nothing)
    end

    function kill!(e::ScriptedExecutor, pid::Int)
        push!(e.dead, pid)
        append!(e.lost, (r.job.key for (r, place, _) in e.done if place == pid))
        return nothing
    end

    """
        explore_schedules(f; limit = 50_000)

    Call `f(choose)` once for every sequence of choices `choose(n)` can make
    (returning an index in `1:n`), so a deterministic `f`, such as a build on a
    `ScriptedExecutor`, runs under every order of events. Returns the number of
    runs; `limit` means not every sequence was tried.
    """
    function explore_schedules(f; limit = 50_000)
        todo = [Int[]] # choice prefixes not yet tried
        runs = 0
        while !isempty(todo) && runs < limit
            prefix = pop!(todo)
            taken = Int[]
            function choose(n)
                k = length(taken) + 1
                if k > length(prefix)
                    # a new decision: take 1 now, queue the others
                    foreach(i -> push!(todo, [taken; i]), 2:n)
                    push!(taken, 1)
                else
                    push!(taken, prefix[k])
                end
                return last(taken)
            end
            f(choose)
            runs += 1
        end
        return runs
    end

    "Replay `choices` drawn by Supposition, then always take the first job."
    chooser(choices) = (c = copy(choices); n -> isempty(c) ? 1 : mod1(popfirst!(c), n))
end

@testmodule JETChecks begin
    using Archer: Archer
    using TOML: TOML
    export JET_ENABLED, @test_call

    # JET is tied to specific Julia versions, so it only runs on stable releases
    # recent enough for the JET versions allowed in test/Project.toml. CI removes
    # JET from the test environment on older Julia versions (see CI.yml).
    const JET_ENABLED = VERSION >= v"1.12" && isempty(VERSION.prerelease)
    if JET_ENABLED
        using JET: JET
    end

    # Archer and its extensions (by name: they need not be loaded).
    const TARGET_MODULES = (
        Archer,
        Symbol.(keys(TOML.parsefile(pkgdir(Archer, "Project.toml"))["extensions"]))...,
    )

    """
        @test_call [broken = false] [skip = false] f(args...; kwargs...)

    `JET.@test_call`, reporting only problems in the code of Archer and its
    extensions; does nothing where JET does not run. `JET.test_package` analyses
    each method once, for its declared argument types, so it misses what only
    happens with the concrete types a real call passes; this analyses that call.
    """
    macro test_call(args...)
        JET_ENABLED || return nothing
        return esc(Expr(
            :macrocall,
            GlobalRef(JET, Symbol("@test_call")),
            __source__,
            :(target_modules = $TARGET_MODULES),
            args...,
        ))
    end
end
