# Parallel builds, with functions. The macro form is in
# ../parallel_macros/_targets.jl. Start Julia with threads (`julia -t 4`), then
#
#     make_targets(pipeline = :parallel_functions, jobs = 4)
#
# runs up to 4 targets and branches at once. Per-target options decide how a
# target shares those jobs.

using Archer
using ArcherExamples

assemble_pipeline(
    target(:inputs, () -> collect(1:8)),
    # 8 branches of half a second: about 4 s with jobs = 1, 1 s with jobs = 4
    target(:squares, inputs -> slow_square(inputs); pattern = :inputs),
    target(:total, squares -> sum(squares)),
    # occupies every job while it runs, so nothing runs alongside it;
    # `target_slots()` says how many it got
    target(:exclusive, () -> target_slots(); slots = :all),
    # runs in the task that called `make_targets`, never alongside another :main target
    target(:on_main, () -> not_thread_safe(); deployment = :main),
    # seeded, so the same whatever the jobs, the order or the worker
    target(:noise, () -> randn(3));
    seed = 1,
)
