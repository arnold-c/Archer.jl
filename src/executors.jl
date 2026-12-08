## Executors run jobs away from the scheduler task and hand their results back.
## Phase 12 adds a distributed executor in a package extension.

"""
    Executor

Where jobs run. An executor has a `capacity` (slots) and a
`slot_pool` that decides where each job runs; `submit!(exec, job,
slots, place)` starts a job there with `slots` granted, and
`take_result!(exec)` waits for the next [`JobResult`](@ref).
`lost_workers(exec)` names places that have gone since the build started.
`start!` and `stop!` bracket a build. See [`TaskExecutor`](@ref).
"""
abstract type Executor end

start!(::Executor, ctx) = nothing
stop!(::Executor) = nothing

"The [`SlotPool`](@ref) of a build on executor `e`: by default, its capacity shared."
slot_pool(e::Executor) = SharedSlots(capacity(e))

"Places of `e` known to have gone (dead workers), so no job is sent there."
lost_workers(::Executor) = Int[]

"""
    WorkerLost(pid, started = true)

The error of a job whose worker process died. The build stops sending jobs to
that worker. A job that had `started` there fails; one that had not is queued
again, to run on another worker.
"""
struct WorkerLost <: Exception
    pid::Int
    started::Bool
end
WorkerLost(pid::Int) = WorkerLost(pid, true)
Base.showerror(io::IO, e::WorkerLost) = print(
    io,
    "worker $(e.pid) died while running this job",
)

"""
    TaskExecutor(n)

Run up to `n` slots' worth of jobs at once as tasks in this process (what
`tar_make(; jobs = n)` uses).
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
function submit!(e::TaskExecutor, job::Job, slots::Int, ::Int)
    results = e.results
    Threads.@spawn put!(results, execute_granted(job, slots))
    return nothing
end
take_result!(e::TaskExecutor) = take!(e.results)

"Whether `job` runs in the scheduler task instead of being submitted."
runs_inline(e::Executor, job::Job) = capacity(e) == 1 || job.target.deployment === :main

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
runs_inline(::DistributedExecutor, job::Job) = job.target.deployment === :main

# Implemented by the Distributed extension.
function distributed_start! end
function distributed_submit! end
function distributed_lost end

function require_distributed()
    isempty(methods(distributed_start!)) &&
        error("DistributedExecutor needs `using Distributed`")
end
# Called dynamically: the methods only exist once the extension is loaded.
start!(e::DistributedExecutor, ctx) = (
    require_distributed();
    Base.invokelatest(distributed_start!, e, ctx)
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
    discovery = Discovery(user_roots(root, p.track))
    return Dict(
        t.name => (something(command_hash(t).hash, ""), code_hash(discovery, t))
        for t in p.targets
    )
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
)
    t = get_target(worker_pipeline(script), name)
    job = Job(
        t,
        key,
        branch,
        args,
        nothing,
        seed,
        reason,
        cmd,
        code,
        dep_hashes,
        pattern_use,
        Store(store_root),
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
                tar_pipeline(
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
            build(store; kwargs...) = tar_make(;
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
            @test tar_read(:who; store = remote_store) in pids
            for n in (:grid, :draws, :total, :files)
                @test tar_read(n; store = remote_store) == tar_read(n; store = local_store)
            end
            @test isempty(
                build(remote_store; executor = DistributedExecutor(pids; script)).built,
            )
            # a worker running different code is rejected (`remotecall_eval` is
            # only exported from Julia 1.11)
            Distributed.remotecall_eval(Main, pids[1:1], :(empty!(Archer.WORKER_PIPELINES)))
            Distributed.remotecall_eval(
                Main,
                pids[1:1],
                :(
                    Archer.WORKER_PIPELINES[$script] = tar_pipeline(target(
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
