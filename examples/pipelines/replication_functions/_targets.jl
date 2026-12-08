# Replication and seeds, with functions. The macro form is in
# ../replication_macros/_targets.jl.
#
#     make_targets(pipeline = :replication_functions)
#
# Every target runs with its own seed, derived from the pipeline's `seed` and
# its name, so random results do not depend on the order, the number of jobs
# or the worker. `replicate_targets` runs a function many times, in batches (one branch
# per batch), each replication with its own seed.

using Archer
using ArcherExamples

# `map_replicate_targets` is `replicate_targets` for each value, as `map_targets` does: `detections_small`, ...
detections = map_replicate_targets(
    :detections,
    n -> detects_shift(n),
    (small = 10, large = 50);
    batches = 2,
    reps = 50,
)

assemble_pipeline(
    target(:sample, () -> randn(40) .+ 1.0),
    # 100 bootstrap means, as 4 batches of 25: `boot_means_batch` (the batch
    # numbers), `boot_means_batches` (a branch per batch), and `boot_means`, all
    # 100 values, which is what consumers use
    replicate_targets(:boot_means, sample -> bootstrap_mean(sample); batches = 4, reps = 25),
    target(:boot_interval, boot_means -> interval(boot_means)),
    detections,
    combine_targets(
    :power,
    (small, large) -> map(mean_of, (; small, large)),
    detections.detections,
);
    seed = 2026,
)
