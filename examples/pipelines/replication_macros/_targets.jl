# Replication and seeds, with macros. The function form is in
# ../replication_functions/_targets.jl.
#
#     make_targets(pipeline = :replication_macros)
#
# Every target runs with its own seed, derived from the pipeline's `seed` and
# its name, so random results do not depend on the order, the number of jobs
# or the worker. `@replicate_targets` evaluates an expression many times, in batches (one
# branch per batch), each replication with its own seed.

using Archer
using ArcherExamples

@pipeline seed = 2026 begin
    @target sample = randn(40) .+ 1.0
    # 100 bootstrap means, as 4 batches of 25: `boot_means_batch` (the batch
    # numbers), `boot_means_batches` (a branch per batch), and `boot_means`, all
    # 100 values, which is what consumers use
    @replicate_targets boot_means = bootstrap_mean(sample) batches = 4 reps = 25
    @target boot_interval = interval(boot_means)
    # `@replicate_targets` in a `@map_targets` replicates for each value: `detections_small`, ...
    @map_targets((small = 10, large = 50)) do n
        @replicate_targets detections = detects_shift(n) batches = 2 reps = 50
    end
    @target power = map(mean_of, detections)
end
