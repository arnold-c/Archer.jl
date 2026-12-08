# Storage and cues

Pipelines `storage_macros` and `storage_functions`, with helpers in
[`src/storage.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/storage.jl).

A target's `format` says how its value is stored: with JLD2 by default, with Julia's
`Serialization` (`:jls`), as a path to a file (`:file`), or as a table (`:arrow`,
`:parquet`, `:csv`). Its `cue` changes when it counts as outdated.

## The pipeline

```@eval
Main.example_forms("storage")
```

```@eval
Main.example_source("src/storage.jl")
```

## Build it

```julia
tar_use_globally!(:storage_macros)
tar_make()
```

| Call or change | Gives |
| --- | --- |
| `tar_make()`, twice | the second rebuilds only `build_time` (`cue = :always`) |
| `tar_outdated()` a minute later | `checked_at` is `:expired` (`cue = cue_age(Minute(1))`) |
| edit `expensive_total` in `src/storage.jl` | `total` is not rebuilt: `Cue(code = false)` ignores edits to the code it calls |
| change `table`'s format to `:jld2` | `table` rebuilds (`:format_changed`) |
| delete `output/storage_macros.csv` | `table_file` rebuilds |

Tables can also be stored as `:arrow`, `:parquet` or `:csv`, once Arrow.jl, Parquet2.jl or
CSV.jl is added to the environment and loaded in `_targets.jl`. See [Kinds of
targets](../guide/target_kinds.md) for the formats, and [Cues](../guide/rebuilds.md#Cues)
for the cues.
