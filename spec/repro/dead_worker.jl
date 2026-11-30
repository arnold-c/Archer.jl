# Bug 2: jobs sent to a dead worker (WorkerPool.tla, crash_before).
#
# One target kills its worker. Six independent targets should all build on the
# surviving worker; any of them failing means a job went to the dead one.

include("common.jl")
using Distributed

pids = addprocs(2; exeflags = "--project=$(Base.active_project())")
dir, script = project(
    """
using Distributed
work(i) = (sleep(0.2); i)
tar_pipeline(
    target(:crash, () -> exit()),
    $(join(("target(:t$i, () -> work($i))," for i in 1:6), "\n    "))
)
""",
)
s = try
    build(dir, script; executor = DistributedExecutor(pids; script), keep_going = true)
finally
    rmprocs(workers())
end
innocent = sort!([k for k in keys(s.errors) if k != "crash"])

verdict(
    "bug 2, jobs are sent to a worker that has died",
    !isempty(innocent),
    [
        "failed: $(sort!(collect(keys(s.errors))))"
        ["$k: $(first(split(s.errors[k], '\n')))" for k in innocent]
    ],
)
