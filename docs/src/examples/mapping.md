# Static branching and fragments

Pipelines `mapping_macros` and `mapping_functions`, with helpers in
[`src/mapping.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/mapping.jl).

A noisy sine wave is smoothed with three window sizes. `@map` (or `tar_map`) declares
`smoothed` and `error` once per window, as `smoothed_short`, `error_short`,
`smoothed_medium`, and so on, and `best` combines the errors:

- With macros, `error` outside the `@map` is a `NamedTuple` of all its targets, keyed by
  suffix: `(short = ..., medium = ..., long = ...)`.
- With functions, [`tar_combine`](@ref) passes the group's values positionally, in order.

`report` is declared apart from the pipeline, as a [fragment](../guide/pipelines.md#Fragments)
(`@targets`) or a tuple of targets, and spliced in. It refers to `best`, which the
fragment does not declare: names are resolved when the pipeline is put together.

## The pipeline

```@eval
Main.example_forms("mapping")
```

```@eval
Main.example_source("src/mapping.jl")
```

## Build it

```julia
tar_use_globally!(:mapping_macros)
tar_make()
```

| Call or change | Gives |
| --- | --- |
| `tar_read(:best)`, `tar_read(:report)` | the window with the smallest error |
| `tar_make(names = [:error])` | a template name selects all of its targets |
| change `medium = 9` to `medium = 11` | `smoothed_medium`, `error_medium`, `best`; `report` only if the best window changed |
| add `huge = 61` to `WINDOWS` | `smoothed_huge`, `error_huge`, `best` |

See [Static branching](../guide/pipelines.md#Static-branching) for suffixes, nesting and
`prefix`, and [Branching](../guide/branching.md) for how static and dynamic branching
compare.
