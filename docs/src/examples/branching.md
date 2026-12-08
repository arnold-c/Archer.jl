# Dynamic branching

Pipelines `branching_macros` and `branching_functions`, with helpers in
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

`draws` runs once per element of `sizes` (a *branch* each), and `means` once per branch of
`draws`. Pattern combinators combine the elements of several targets. A consumer of a
branching target that is not itself branching receives the vector of its branch values.

## The pipeline

```@eval
Main.example_forms("branching")
```

```@eval
Main.example_source("src/branching.jl")
```

## Build it

```julia
tar_use_globally!(:branching_macros)
tar_make()
```

| Call or change | Gives |
| --- | --- |
| `tar_read(:means)` | 3 means, one per size |
| `tar_read(:grid_means)` | 6 means: `cross(sizes, rates)` / `Cross(:sizes, :rates)` |
| `tar_read(:paired)` | `[(10, 0.5), (100, 2.0)]`: `map(head(sizes, 2), rates)` / `Map(Head(:sizes, 2), :rates)` |
| `tar_read(:picked)` | two sizes, `sample(sizes, 2)` / `Sample(:sizes, 2)`, the same two on every build |
| add `10000` to `sizes` | one new branch of `draws` and of `means`, two of `grid_means`, and `overall_mean`; the existing branches are kept |

Branches are named after a hash of their element (`draws/3931e98c`), so reordering or
extending `sizes` rebuilds only what is new. See [Branching](../guide/branching.md) for
the patterns, and for when to choose static branching instead.
