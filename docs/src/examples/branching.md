# Dynamic branching

Pipelines `branching_macros` and `branching_functions`, with helpers in
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

`draws` runs once per element of `sizes`, `means` once per branch of `draws`, and the
last three targets combine the elements of `sizes` and `rates` in different ways.

## The pipeline

```@eval
Main.example_forms("branching")
```

```@eval
Main.example_source("src/branching.jl")
```

Inside a branching target, the pattern's name means one element: `exponential_draws(sizes)`
is called with `10`, then `100`, then `1000`. In `grid_means`, both `sizes` and `rates` are
single elements, so `exponential_draws(sizes, rates)` gets one size and one rate.

## Build it

```julia
use_pipeline_globally!(:branching_macros)
make_targets()
```

| Call or change | Gives |
| --- | --- |
| `read_target(:draws)` | a vector of 3 vectors, of 10, 100 and 1000 draws |
| `read_target(:means)` | 3 means, one per size, in the order of `sizes` |
| `read_target(:overall_mean)` | one number: `overall_mean` is not branching, so it receives all of `means` |
| `read_target(:grid_means)` | 6 means, for `(10, 0.5)`, `(10, 2.0)`, `(100, 0.5)`, ...: the last pattern varies fastest |
| `read_target(:paired)` | `[(10, 0.5), (100, 2.0)]`: the first two sizes, paired with the rates by position |
| `read_target(:picked)` | two of the sizes, the same two on every build, since the sample uses the target's seed |
| add `10000` to `sizes` | one new branch each of `draws` and `means`, two of `grid_means`, then `overall_mean`, and `picked` if the sample from the longer list differs; the existing branches are kept |

`target_metadata()` lists each branch with its name, such as `draws/3931e98c`. See
[Branching](../guide/branching.md) for the patterns and branch names.
