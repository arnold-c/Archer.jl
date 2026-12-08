## Executors run jobs away from the scheduler task and hand their results back.
## Phase 12 adds a distributed executor in a package extension.

"""
    BuildInfo

Read-only metadata handed to [`Executor`](@ref) lifecycle hooks (`start!(exec, info)`):
the pipeline being built, its store, its project root, and precomputed command/code hashes.
"""
struct BuildInfo
    pipeline::Pipeline
    store::Store
    root::String
    command_hashes::Dict{Symbol, CommandHash}
    code_hashes::Dict{Symbol, String}
end

"""
    Executor

Where jobs run. A custom executor `E <: Executor` implements:

- `Archer.capacity(::E)::Int` — total job slots
- `Archer.submit!(::E, job::Job, slots::Int, place)` — start `job` at `place` with `slots` granted
- `Archer.take_result!(::E)::JobResult` — wait for and return the next completed result

Optional hooks:
- `Archer.start!(::E, info::BuildInfo)` and `Archer.stop!(::E)` — bracket a build
- `Archer.slot_pool(::E)::SlotPool` — defaults to `SharedSlots(capacity(e))`
- `Archer.lost_workers(::E)` — places known to have disappeared
- `Archer.runs_inline(::E, target::Target)::Bool` — whether a target runs in the scheduler task
- `Archer.loads_args_remotely(::E)::Bool` — whether workers load upstream arguments directly from the store
"""
abstract type Executor end

start!(::Executor, ::BuildInfo) = nothing
stop!(::Executor) = nothing

"The [`SlotPool`](@ref) of a build on executor `e`: by default, its capacity shared."
slot_pool(e::Executor) = SharedSlots(capacity(e))

"Places of `e` known to have gone (dead workers), so no job is sent there."
lost_workers(::Executor) = Any[]

"Whether `e`'s workers load stored upstream arguments directly from the shared store."
loads_args_remotely(::Executor) = false

"""
    WorkerLost(pid, started = true)

The error of a job whose worker disappeared. The build stops sending jobs to
that worker (`pid`, any place identifier). A job that had `started` there fails;
one that had not is queued again, to run on another worker.
"""
struct WorkerLost{P} <: Exception
    pid::P
    started::Bool
end
WorkerLost(pid) = WorkerLost(pid, true)
Base.showerror(io::IO, e::WorkerLost) = print(
    io,
    "worker $(e.pid) died while running this job",
)

"""
    TaskExecutor(n)

Run up to `n` slots' worth of jobs at once as tasks in this process (what
`make_targets(; jobs = n)` uses).
"""
struct TaskExecutor <: Executor
    jobs::Int
    results::Channel{JobResult}
end
TaskExecutor(n::Union{Integer, Symbol}) = TaskExecutor(
    resolve_jobs(n),
    Channel{JobResult}(Inf),
)

capacity(e::TaskExecutor) = e.jobs
function submit!(e::TaskExecutor, job::Job, slots::Int, place)
    results = e.results
    Threads.@spawn put!(results, execute_granted(job, slots))
    return nothing
end
take_result!(e::TaskExecutor) = take!(e.results)

"Whether a target or job runs in the scheduler task instead of being submitted."
runs_inline(e::Executor, t::Target) = capacity(e) == 1 || t.deployment === :main
runs_inline(e::Executor, job::Job) = runs_inline(e, job.target)
runs_inline(e::Executor, sj::ScheduledJob) = runs_inline(e, sj.target)

"""
    DistributedExecutor(pids; script = joinpath(project_root(), "_targets.jl"),
                        slots_per_worker = 1)

Run jobs on `Distributed` worker processes (for example from `addprocs`,
ClusterManagers.jl or SlurmClusterManager.jl), each with `slots_per_worker`
slots. Needs `using Distributed`. Functions are never sent between processes:
each worker loads `script` itself and looks targets up by name, and the build
aborts if a worker's code hashes differ from the main process's. Workers write
objects to the store, which must be on a filesystem they share with the main
process (checked at start-up); only hashes and record fields come back, and the
main process alone writes metadata. Arguments are sent to the worker with the
job. `deployment = :main` targets still run in the main process.
"""
struct DistributedExecutor <: Executor
    pids::Vector{Int}
    script::String
    slots_per_worker::Int
    results::Channel{JobResult}
end
function DistributedExecutor(
    pids;
    script::AbstractString = default_script(),
    slots_per_worker::Integer = 1,
)
    isempty(pids) && throw(ArgumentError("DistributedExecutor needs at least one worker"))
    slots_per_worker >= 1 || throw(ArgumentError("slots_per_worker must be positive"))
    return DistributedExecutor(
        collect(Int, pids),
        abspath(script),
        Int(slots_per_worker),
        Channel{JobResult}(Inf),
    )
end

capacity(e::DistributedExecutor) = length(e.pids) * e.slots_per_worker
slot_pool(e::DistributedExecutor) = WorkerSlots(e.pids, e.slots_per_worker)
runs_inline(::DistributedExecutor, t::Target) = t.deployment === :main
runs_inline(::DistributedExecutor, job::Job) = job.target.deployment === :main
runs_inline(::DistributedExecutor, sj::ScheduledJob) = sj.target.deployment === :main
loads_args_remotely(::DistributedExecutor) = true

# Implemented by the Distributed extension.
function distributed_start! end
function distributed_submit! end
function distributed_lost end

function require_distributed()
    isempty(methods(distributed_start!)) &&
        error("DistributedExecutor needs `using Distributed`")
end
# Called dynamically: the methods only exist once the extension is loaded.
start!(e::DistributedExecutor, info::BuildInfo) = (
    require_distributed();
    Base.invokelatest(distributed_start!, e, info)
)
submit!(e::DistributedExecutor, job::Job, slots::Int, pid::Int) = Base.invokelatest(
    distributed_submit!,
    e,
    job,
    slots,
    pid,
)
take_result!(e::DistributedExecutor) = take!(e.results)
lost_workers(e::DistributedExecutor) = Base.invokelatest(distributed_lost, e)::Vector{Int}

## The worker side, called through Distributed by the extension.

"A job's result as sent back from a worker: no function, no value."
struct RemoteResult
    value_hash::String
    stored::NamedTuple
    seconds::Float64
    error::Union{Nothing, String}
    traceback::Vector{String}
    retried::Vector{String}
end

"Raised in the main process for a target that failed on a worker."
struct RemoteTargetError <: Exception
    msg::String
end
Base.showerror(io::IO, e::RemoteTargetError) = print(io, e.msg)

"Values computed on a worker stay in the store; consumers load them from there."
struct Unloaded end

const WORKER_PIPELINES = Dict{String, Pipeline}()
const WORKER_SCRIPT_HASHES = Dict{String, UInt}()

function worker_pipeline(script::AbstractString)
    key = String(script)
    digest = isfile(key) ? hash(read(key)) : UInt(0)
    if haskey(WORKER_PIPELINES, key) && get(WORKER_SCRIPT_HASHES, key, digest) == digest
        return WORKER_PIPELINES[key]
    end
    p = load_pipeline(key)
    WORKER_PIPELINES[key] = p
    WORKER_SCRIPT_HASHES[key] = digest
    return p
end

"Command and code hashes of every target, as a worker computes them."
function worker_hashes(script::AbstractString, root::AbstractString)
    cd(root)
    p = worker_pipeline(script)
    discovery = pipeline_discovery(p, root)
    return Dict(
        t.name => (something(command_hash(t).hash, ""), code_hash(discovery, t))
        for t in p.targets
    )
end

"Load a target's stored value on a worker directly from the shared store."
function load_worker_value(p::Pipeline, store::Store, root::AbstractString, name::Symbol)
    t = get_target(p, name)
    is_import(t) && return read_import(t.f::Import, root)
    return stored_value(store, name, value_kind(t))
end

"Load job arguments on a worker from a `RemoteArgSpec` (avoiding IPC transfer of stored objects)."
function load_remote_args(
    p::Pipeline,
    store::Store,
    root::AbstractString,
    spec::RemotePlainArgs,
)
    return Any[load_worker_value(p, store, root, d) for d in spec.deps]
end
function load_remote_args(
    p::Pipeline,
    store::Store,
    root::AbstractString,
    spec::RemoteBranchArgs,
)
    cache = Dict{Symbol, Any}()
    value_of(name) = get!(() -> load_worker_value(p, store, root, name), cache, name)
    function pick_val(pick::Pick)
        up = get_target(p, pick.name)
        up.pattern === nothing || return read_object(store, "$(up.name)/$(pick.element.id)")
        return branch_elements(value_of(up.name))[pick.index]
    end
    function dep_val(d::Symbol)
        picks = filter(pk -> pk.name == d, spec.picks)
        isempty(picks) && return value_of(d)
        length(picks) == 1 && return pick_val(only(picks))
        return Tuple(pick_val(pk) for pk in picks)
    end
    return Any[dep_val(d) for d in spec.deps]
end

"Run one job on a worker: the target comes from the worker's own pipeline."
function run_remote(
    script,
    root,
    store_root,
    name,
    key,
    branch,
    args,
    seed,
    reason,
    cmd,
    code,
    dep_hashes,
    pattern_use,
    slots,
    target_seed = seed,
    remote_args::Union{Nothing, RemoteArgSpec} = nothing,
)
    p = worker_pipeline(script)
    t = get_target(p, name)
    store = Store(store_root)
    actual_args, load_error = if remote_args !== nothing
        resolve_args(() -> load_remote_args(p, store, root, remote_args))
    else
        args, nothing
    end
    job = Job(
        t,
        key,
        branch,
        actual_args,
        load_error,
        seed,
        reason,
        cmd,
        code,
        dep_hashes,
        pattern_use,
        store,
        root,
        target_seed,
    )
    # the worker loaded the script after this function was compiled; a worker's
    # output is not the user's terminal, so its jobs count as concurrent (quiet)
    run() = Base.invokelatest(execute_granted, job, slots)
    r = with(run, BUILD_JOBS => 2)
    failed(r) || return RemoteResult(
        r.value_hash,
        r.stored,
        r.seconds,
        nothing,
        String[],
        r.retried,
    )
    return RemoteResult(
        "",
        (;),
        r.seconds,
        error_message(r.exception),
        user_frames(r.backtrace),
        r.retried,
    )
end

"The main process's `JobResult` for a worker's answer."
function from_remote(job::Job, rr::RemoteResult)
    rr.error === nothing && return JobResult(
        job,
        Unloaded(),
        rr.value_hash,
        rr.stored,
        rr.seconds,
        nothing,
        nothing,
        rr.retried,
    )
    return JobResult(
        job,
        nothing,
        "",
        (;),
        rr.seconds,
        RemoteTargetError(rr.error),
        rr.traceback,
        rr.retried,
    )
end

@testitem "a distributed build matches a task-based build" begin
    using Distributed
    pids = addprocs(2; exeflags = "--project=$(Base.active_project())")
    try
        mktempdir() do dir
            script = joinpath(dir, "_targets.jl")
            write(
                script,
                """
                assemble_pipeline(
                    target(:grid, () -> [1, 2, 3]),
                    target(:draws, grid -> grid + rand(); pattern = :grid),
                    target(:who, () -> Distributed.myid()),
                    target(:total, draws -> sum(draws)),
                    target(:files, () -> (write("out.txt", "x"); "out.txt"); format = :file),
                )
                """,
            )
            # the script uses Distributed too
            write(script, "using Distributed\n" * read(script, String))
            build(store; kwargs...) = make_targets(;
                script,
                store,
                root = dir,
                io = devnull,
                kwargs...,
            )
            local_store = joinpath(dir, "local")
            remote_store = joinpath(dir, "remote")
            build(local_store; jobs = 2)
            s = build(remote_store; executor = DistributedExecutor(pids; script))
            @test s.built == [:grid, :draws, :who, :total, :files]
            @test read_target(:who; store = remote_store) in pids
            for n in (:grid, :draws, :total, :files)
                @test read_target(n; store = remote_store) == read_target(n; store = local_store)
            end
            @test isempty(
                build(remote_store; executor = DistributedExecutor(pids; script)).built,
            )
            # editing the script on disk reloads it on live workers, and remote
            # errors preserve their traceback on the main process
            write(
                script,
                """
                using Distributed
                boom_remote() = error("remote boom")
                assemble_pipeline(
                    target(:grid, () -> [1, 2, 3]),
                    target(:draws, grid -> grid + rand(); pattern = :grid),
                    target(:who, () -> Distributed.myid()),
                    target(:total, draws -> sum(draws)),
                    target(:files, () -> (write("out.txt", "x"); "out.txt"); format = :file),
                    target(:fail, () -> boom_remote()),
                )
                """,
            )
            s_err = build(
                remote_store;
                executor = DistributedExecutor(pids; script),
                keep_going = true,
            )
            @test s_err.errored == [:fail]
            @test isempty(s_err.built)
            tb = target_traceback(:fail; store = remote_store)
            @test any(contains("boom_remote"), tb)
            # a worker running different code is rejected (`remotecall_eval` is
            # only exported from Julia 1.11)
            Distributed.remotecall_eval(Main, pids[1:1], :(empty!(Archer.WORKER_PIPELINES)))
            Distributed.remotecall_eval(
                Main,
                pids[1:1],
                :(
                    Archer.WORKER_PIPELINES[$script] = assemble_pipeline(target(
                        :grid,
                        () -> [9],
                    ))
                ),
            )
            @test_throws "different code" build(
                remote_store;
                executor = DistributedExecutor(pids; script),
                force = true,
            )
        end
    finally
        rmprocs(pids)
    end
    @test_throws "positive" DistributedExecutor([1]; slots_per_worker = 0)
end

@testitem "custom executors can use opaque place ids and BuildInfo" begin
    mutable struct StringPlaceExecutor <: Executor
        pool::WorkerSlots{String}
        results::Channel{JobResult}
        started_info::Union{Nothing, BuildInfo}
        places_seen::Vector{String}
    end
    StringPlaceExecutor(places::Vector{String}) = StringPlaceExecutor(
        WorkerSlots(places, 1),
        Channel{JobResult}(Inf),
        nothing,
        String[],
    )
    Archer.capacity(e::StringPlaceExecutor) = length(e.pool.pids)
    Archer.slot_pool(e::StringPlaceExecutor) = e.pool
    function Archer.start!(e::StringPlaceExecutor, info::BuildInfo)
        e.started_info = info
        return nothing
    end
    function Archer.submit!(e::StringPlaceExecutor, job::Job, slots::Int, place::String)
        push!(e.places_seen, place)
        put!(e.results, Archer.execute_granted(job, slots))
        return nothing
    end
    Archer.take_result!(e::StringPlaceExecutor) = take!(e.results)

    mktempdir() do dir
        store = joinpath(dir, "_targets")
        exec = StringPlaceExecutor(["node-a", "node-b"])
        p = assemble_pipeline(
            target(:a, () -> 10),
            target(:b, () -> 20),
            target(:c, (a, b) -> a + b),
        )
        s = make_targets(p; store, root = dir, io = devnull, executor = exec)
        @test s.built == [:a, :b, :c]
        @test read_target(:c; store) == 30
        @test exec.started_info isa BuildInfo
        @test exec.started_info.store.root == store
        @test !isempty(exec.places_seen)
        @test all(pl -> pl in ("node-a", "node-b"), exec.places_seen)
    end
end
