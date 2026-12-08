# Static branching and fragments

Pipelines `mapping_macros` and `mapping_functions`, with helpers in
[`src/mapping.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/mapping.jl).

A noisy sine wave is smoothed with three window sizes, and `best` picks the window with the
smallest error. `@map_targets` (or `map_targets`) declares `smoothed` and `error` once per window:
`smoothed_short`, `error_short`, `smoothed_medium`, and so on. `report` is declared apart
from the pipeline and spliced in.

## The pipeline

```@eval
Main.example_forms("mapping")
```

```@eval
Main.example_source("src/mapping.jl")
```

Both forms hand `best_window` the errors as a `NamedTuple` keyed by window, so that it can
name the best one. With macros, that is what `error` means outside the `@map_targets`. With
functions, [`combine_targets`](@ref) passes the three errors as separate arguments, in the order
of `WINDOWS`, so the function form puts the keys back with `NamedTuple{keys(WINDOWS)}`.

`windows.error` is the group of `error` targets that `map_targets` made, by template name.

`report` refers to `best`, which its fragment does not declare. That is allowed: names are
resolved when the pipeline is put together (see [Fragments](../guide/pipelines.md#Fragments)).

## Build it

```julia
use_pipeline_globally!(:mapping_macros)
make_targets()
```

| Call or change | Gives |
| --- | --- |
| `read_target(:best)` | the window with the smallest error, and its error |
| `read_target(:error_short)` | one window's error |
| `make_targets(names = [:error])` | a template name selects all of its targets, and what they need |
| change `medium = 9` to `medium = 11` | `smoothed_medium`, `error_medium` and `best`; `report` only if `best`'s value changed, that is if `medium` is or becomes the best window |
| add `huge = 61` to `WINDOWS` | `smoothed_huge`, `error_huge` and `best`; the other windows are kept |

`signal` is random, but runs with its own seed (see [Random
seeds](../guide/builds.md#Random-seeds)), so `make_targets(force = true)` draws the same noise
and picks the same window.
