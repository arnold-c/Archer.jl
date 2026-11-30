# Bug 1: per-worker oversubscription (WorkerPool.tla, slots_before).
#
# Two workers with 2 slots each, and jobs a (1 slot), b (1 slot), c (2 slots).
# a and b go to different workers; c fits in the 2 free slots overall, but on
# neither worker. Each job waits at a gate until all three have started, so the
# three only meet if c was placed on a worker without room for it.

include("common.jl")
using Distributed

const PER_WORKER = 2
pids = addprocs(2; exeflags = "--project=$(Base.active_project())")
dir, script = project(
    """
using Distributed
function gate(name)
    mkpath("gate")
    touch(joinpath("gate", string(name)))
    met = timedwait(() -> length(readdir("gate")) >= 3, 10.0; pollint = 0.05) === :ok
    return (; pid = myid(), slots = tar_slots(), met)
end
tar_pipeline(
    target(:a, () -> gate(:a)),
    target(:b, () -> gate(:b)),
    target(:c, () -> gate(:c); slots = 2),
)
""",
)
runs = try
    executor = DistributedExecutor(pids; script, slots_per_worker = PER_WORKER)
    build(dir, script; executor)
    Dict(n => tar_read(n; store = store_of(dir)) for n in (:a, :b, :c))
finally
    rmprocs(workers())
end
load = Dict{Int, Int}()
foreach(r -> load[r.pid] = get(load, r.pid, 0) + r.slots, values(runs))
together = all(r -> r.met, values(runs))

verdict(
    "bug 1, a worker runs more than its slots",
    together && any(>(PER_WORKER), values(load)),
    [
        "$n on worker $(r.pid) with $(r.slots) slot(s); met the others: $(r.met)"
        for (n, r) in sort!(collect(runs); by = first)
    ],
)
