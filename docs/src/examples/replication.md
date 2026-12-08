# Replication and seeds

Pipelines `replication_macros` and `replication_functions`, with helpers in
[`src/replication.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/replication.jl).

`boot_means` runs a bootstrap 100 times, as 4 batches of 25, and `boot_interval` takes the
central 95% of the results. `detections` simulates a test 100 times for each of two sample
sizes, and `power` is the share of simulations in which the test detected the shift.

## The pipeline

```@eval
Main.example_forms("replication")
```

```@eval
Main.example_source("src/replication.jl")
```

`bootstrap_mean` uses `mean_of` from
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

`boot_interval` depends on `boot_means`, which holds all 100 values. `@replicate_targets` also declares
`boot_means_batch` and `boot_means_batches`, which hold the batches (see
[Replication](../guide/pipelines.md#Replication)).

For each sample size, `detections` declares `detections_small` and `detections_large`, each
with 2 batches of 50. With macros, `detections` after the `@map_targets` is a `NamedTuple` of the
two, so `map(mean_of, detections)` gives `(small = ..., large = ...)`. In the function form,
`detections.detections` is that group, which [`combine_targets`](@ref) passes as two arguments.

## Build it

```julia
use_pipeline_globally!(:replication_macros)
make_targets()
```

| Call or change | Gives |
| --- | --- |
| `read_target(:boot_means)` | 100 values |
| `read_target(:boot_interval)` | `(lower = ..., upper = ...)` |
| `read_target(:power)` | `(small = ..., large = ...)`: the larger sample detects the shift more often |
| `batches = 5` for `boot_means` | one new batch, so 125 values; the first 100 are kept, unchanged |
| `reps = 50` for `boot_means` | every batch reruns, keeping its first 25 values and adding 25, so 200 values |
| a new `seed` | every random target rebuilds (`:seed_changed`) |

Each batch is a branch with its own seed, derived from the pipeline's `seed`, the target's
name and the batch number, and each replication's seed is derived from its batch's seed and
its position in the batch. So a new batch leaves the existing ones alone, and more
replications per batch extend each batch. The seeds do not depend on how a target is declared, which is
why both forms store the same values.

The pipeline's `seed = 2026` is arbitrary: any fixed value gives reproducible numbers.
Inside a target,
[`target_seed`](@ref)`()` gives its seed, for code that needs its own random number generator,
such as `StableRNG(target_seed())` when results must not change across Julia versions.
