# Several pipelines

Pipelines `imports_macros` and `imports_functions`, and the script
[`scripts/compare_forms.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/scripts/compare_forms.jl).

`imports_*` uses `clean`, the cleaned numbers of the [basics](basics.md) pipeline of the same
form, without building it: the value is read from that pipeline's store.

## The pipeline

```@eval
Main.example_forms("imports")
```

## Build it

```julia
make_targets(pipeline = :basics_macros)    # first: builds clean
make_targets(pipeline = :imports_macros)
read_target(:largest_two; pipeline = :imports_macros)   # [4.0, 3.0]
```

The import follows `clean` as basics last built it, not the files it was built from, so
only a build of basics can make `largest_two` outdated:

| Call or change | Gives |
| --- | --- |
| `make_targets(pipeline = :imports_macros)` before building `basics_macros` | an error, before anything runs: build `clean` in `basics_macros` first |
| add `9.0` to `data/numbers.txt` | nothing here yet: `outdated_targets(pipeline = :imports_macros)` is empty until basics is rebuilt |
| then `make_targets(pipeline = :basics_macros)` | `clean` here is `:import_changed`, and the next build of `imports_macros` rebuilds `largest_two`: `[9.0, 4.0]` |
| rewrite `drop_missing` as `filter(x -> !isnan(x), xs)`, then build basics | nothing here: `clean`'s value is unchanged, so early cutoff reaches across pipelines too |

## Reading pipelines from a script

`compare_forms.jl` reads `summary` from both basics pipelines, as an analysis or figure
script would. Build both, then run it with `include("scripts/compare_forms.jl")`:

```@eval
Main.example_source("scripts/compare_forms.jl")
```

`use_pipeline_locally!` makes `basics_macros` current for this file only, so `@load_targets` reads
from it. Once the `include` returns, calls at the REPL use the session's pipeline again, as
if the script had never chosen one. See [The current
pipeline](../guide/multiple_pipelines.md#The-current-pipeline) for which choice wins.
