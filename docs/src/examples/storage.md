# Storage and cues

Pipelines `storage_macros` and `storage_functions`, with helpers in
[`src/storage.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/storage.jl).

`table` is stored with `Serialization` rather than the default JLD2, and `table_file` writes
it out as a CSV file. The other targets each have a `cue` that changes when they count as
outdated.

## The pipeline

```@eval
Main.example_forms("storage")
```

```@eval
Main.example_source("src/storage.jl")
```

## Build it

```julia
use_pipeline_globally!(:storage_macros)
make_targets()
```

| Call or change | Gives |
| --- | --- |
| `make_targets()`, twice | the second rebuilds only `build_time` (`cue = :always`) |
| `outdated_targets()` a minute later | `checked_at` is `:expired` (`cue = cue_age(Minute(1))`) |
| edit `expensive_total` in `src/storage.jl` | nothing: `Cue(code = false)` ignores edits to the code `total` calls |
| change `make_table(1000)` to `make_table(500)` | `table`, `table_file` and `total`: `Cue(code = false)` still follows changes upstream |
| change `table`'s format to `:jld2` | `table` (`:format_changed`), then `table_file` and `total` |
| delete `output/storage_macros.csv` | `table_file` |

Changing a format also rebuilds the consumers, even though the table itself is the same.
A value is compared by the hash of its stored file, and the same table stored another way
gives a different file.

`Cue(code = false)` is for code you trust not to change results, such as a refactor of a
slow simulation. Archer does not tell you when it skipped an edit: `outdated_targets()` does
not list `total`. When an edit does change results, rebuild it yourself with
`make_targets(names = [:total], force = true)`.

## Tables

`make_table` returns a vector of named tuples, which is a table to
[Tables.jl](https://github.com/JuliaData/Tables.jl), so it can also be stored as Arrow,
Parquet or CSV. For CSV, add CSV.jl to the examples project (`Pkg.add("CSV")`), add
`using CSV` to the pipeline's `_targets.jl`, and set `format = :csv`. `read_target(:table)` then
returns a `CSV.File` rather than the vector. See [Kinds of
targets](../guide/target_kinds.md#Values) for every format.
