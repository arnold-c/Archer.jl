module ArcherDistributedExt

# Loaded once Distributed is: implements DistributedExecutor.

using Distributed:
    Distributed,
    ProcessExitedException,
    RemoteChannel,
    procs,
    remotecall_eval,
    remotecall_fetch
using Archer: Archer, BuildInfo, DistributedExecutor, Job, JobResult

function Archer.distributed_start!(e::DistributedExecutor, info::BuildInfo)
    remotecall_eval(Main, e.pids, :(using Archer))
    check_shared_store(e, info.store.root)
    check_same_code(e, info)
    return nothing
end

# Workers must see the main process's store, since they write objects into it.
function check_shared_store(e::DistributedExecutor, store_root::String)
    token = string(rand(UInt64); base = 16)
    path = joinpath(store_root, "worker-check-" * token)
    write(path, token)
    try
        for pid in e.pids
            seen = remotecall_fetch(p -> isfile(p) ? read(p, String) : "", pid, path)
            seen == token ||
                error(
                    "worker $pid cannot see the store at $store_root; workers need a shared filesystem",
                )
        end
    finally
        rm(path; force = true)
    end
end

# A worker running other code would record wrong hashes.
function check_same_code(e::DistributedExecutor, info::BuildInfo)
    p = info.pipeline
    main = Dict(
        t.name => (
            something(info.command_hashes[t.name].hash, ""),
            info.code_hashes[t.name],
        )
        for t in p.targets
        if haskey(info.command_hashes, t.name)
    )
    for pid in e.pids
        theirs = remotecall_fetch(Archer.worker_hashes, pid, e.script, info.root)
        differing = sort!([n for (n, h) in main if get(theirs, n, nothing) != h])
        isempty(differing) ||
            error(
                "worker $pid loaded different code for $(join(differing, ", ")) than this process; " *
                    "make sure workers load the same script and packages",
            )
    end
end

Archer.distributed_lost(e::DistributedExecutor) = setdiff(e.pids, procs())

function Archer.distributed_submit!(e::DistributedExecutor, job::Job, slots::Int, pid::Int)
    if job.load_error !== nothing
        # nothing to send: fail here
        put!(e.results, Archer.execute(job))
        return nothing
    end
    results = e.results
    started = RemoteChannel(() -> Channel{Bool}(1))
    @async begin
        r = try
            rr = remotecall_fetch(
                run_announced,
                pid,
                started,
                e.script,
                job.root,
                job.store.root,
                job.target.name,
                job.key,
                job.branch,
                job.args,
                job.seed,
                job.reason,
                job.cmd,
                job.code,
                job.dep_hashes,
                job.pattern_use,
                slots,
                job.target_seed,
                job.remote_args,
            )
            Archer.from_remote(job, rr)
        catch err
            lost = err isa ProcessExitedException
            JobResult(
                job,
                nothing,
                "",
                (;),
                0.0,
                lost ? Archer.WorkerLost(pid, isready(started)) : err,
                lost ? nothing : catch_backtrace(),
            )
        end
        put!(results, r)
    end
    return nothing
end

# On the worker: tell the main process the job has arrived before running it,
# so a job whose worker dies before that can be sent to another worker.
function run_announced(started::RemoteChannel, args...)
    put!(started, true)
    return Archer.run_remote(args...)
end

end
