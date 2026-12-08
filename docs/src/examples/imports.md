# Several pipelines

Pipelines `imports_macros` and `imports_functions`, and the script
[`scripts/compare_forms.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/scripts/compare_forms.jl).

The examples project is itself [several pipelines](../guide/multiple_pipelines.md), each
with its own store. `imports_*` imports `clean` from the basics pipeline of the same form:
the value is read from that pipeline's store, and never built here. Its consumers rebuild
when it changes there.

## The pipeline

```@eval
Main.example_forms("imports")
```

## Build it

The import must be built in its own pipeline first:

```julia
tar_make(pipeline = :basics_macros)
tar_make(pipeline = :imports_macros)
tar_read(:largest_two; pipeline = :imports_macros)   # [4.0, 3.0]
```

| Call or change | Gives |
| --- | --- |
| `tar_make(pipeline = :imports_macros)` before building `basics_macros` | an error: build `clean` in `basics_macros` first |
| `tar_make(pipeline = :basics_macros)`, then `tar_make(pipeline = :imports_macros)` | `clean` (imported) and `largest_two` |
| add a number to `data/numbers.txt` and build `basics_macros` | `tar_outdated(pipeline = :imports_macros)` gives `clean` as `:import_changed` |

## Reading pipelines from a script

A script that reads results, as an analysis or figure script would, chooses its pipeline
with [`tar_use_locally!`](@ref), which lasts only while the script runs. Build both basics
pipelines, then run it with `include("scripts/compare_forms.jl")`:

```@eval
Main.example_source("scripts/compare_forms.jl")
```

See [Importing a target from another
pipeline](../guide/multiple_pipelines.md#Importing-a-target-from-another-pipeline) and [The
current pipeline](../guide/multiple_pipelines.md#The-current-pipeline).
