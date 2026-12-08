# Parallel builds, with macros. The function form is in
# ../parallel_functions/_targets.jl. Start Julia with threads (`julia -t 4`), then
#
#     make_targets(pipeline = :parallel_macros, jobs = 4)
#
# runs up to 4 targets and branches at once. Per-target options decide how a
# target shares those jobs.

using Archer
using ArcherExamples

@pipeline seed = 1 begin
    @target inputs = collect(1:8)
    # 8 branches of half a second: about 4 s with jobs = 1, 1 s with jobs = 4
    @target squares = slow_square(inputs) pattern = inputs
    @target total = sum(squares)
    # occupies every job while it runs, so nothing runs alongside it;
    # `target_slots()` says how many it got
    @target exclusive = target_slots() slots = :all
    # runs in the task that called `make_targets`, never alongside another :main target
    @target on_main = not_thread_safe() deployment = :main
    # seeded, so the same whatever the jobs, the order or the worker
    @target noise = randn(3)
end
