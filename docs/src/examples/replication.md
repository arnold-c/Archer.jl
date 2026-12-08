# Replication and seeds

Pipelines `replication_macros` and `replication_functions`, with helpers in
[`src/replication.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/replication.jl).

`boot_means` runs a bootstrap 100 times, as 4 branches of 25. `detections` estimates a
test's power by simulation, replicated for each of two sample sizes, and `power` collects
the estimates. Every target, branch and replication runs with its own seed, derived from
the pipeline's `seed` and its name, so the two forms store the same random numbers.

## The pipeline

```@eval
Main.example_forms("replication")
```

`@rep` (or [`tar_rep`](@ref)) declares three targets: `boot_means_batch` (the batch
numbers), `boot_means_batches` (a branch per batch) and `boot_means`, the vector of all 100
values, which is what consumers should use. Inside a `@map`, `@rep` replicates for each
value, as [`tar_map_rep`](@ref) does.

```@eval
Main.example_source("src/replication.jl")
```

`bootstrap_mean` calls `mean_of` from
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

## Build it

```julia
tar_use_globally!(:replication_macros)
tar_make()
```

| Call or change | Gives |
| --- | --- |
| `tar_read(:boot_means)` | 100 values |
| `tar_read(:boot_interval)` | the central 95% of them |
| `tar_read(:power)` | `(small = ..., large = ...)` |
| `batches = 5` for `boot_means` | one new batch; the first 100 values are kept |
| a new `seed` | every random target rebuilds (`:seed_changed`) |

Inside a target, [`tar_seed`](@ref)`()` gives its seed, e.g. for `StableRNG(tar_seed())`
when results must not change across Julia versions. See
[Replication](../guide/pipelines.md#Replication) and [Random
seeds](../guide/builds.md#Random-seeds).
