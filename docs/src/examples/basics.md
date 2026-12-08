# Basics

Pipelines `basics_macros` and `basics_functions`, with helpers in
[`src/basics.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/basics.jl).

An input file is read, cleaned, rescaled and summarised, and the summary is written to an
output file:

```
numbers_file → numbers → clean → scaled → summary → summary_file
```

## The pipeline

```@eval
Main.example_forms("basics")
```

```@eval
Main.example_source("src/basics.jl")
```

The input file is a target of its own, `numbers_file`, rather than a path written into
`numbers`. As a [file target](../guide/target_kinds.md#Files), its value is the path but its
contents are tracked, so editing `data/numbers.txt` rebuilds `numbers`. A path written
inside `numbers` would be only a string to Archer, and edits to the file would go unseen.

`write_summary` returns the path it wrote, since that is a file target's value.

## Build it

```julia
use_pipeline_globally!(:basics_macros)
make_targets()            # 6 built
read_target(:summary)    # (n = 4, mean = 5.5, max = 8.0)
make_targets()            # builds nothing: everything is up to date
```

`data/numbers.txt` holds `3.0 1.5 NaN 4.0 2.5`: `clean` drops the `NaN`, and `scaled`
doubles the rest.

## What rebuilds

Make one change at a time, look at `outdated_targets()`, then `make_targets()`. Load Revise before
the first build, so that edits to `src/` reach the session (see the warning in [Running
builds](../guide/builds.md)). Both basics pipelines call the same helpers,
so an edit to `src/basics.jl` outdates both.

| Change | Rebuilds |
| --- | --- |
| add a comment or blank lines to `src/basics.jl` | nothing: comments and layout are not code |
| in `rescale`, change the factor `2` to `3` | `scaled` (`:code_changed`), then `summary` and `summary_file` |
| rewrite `drop_missing` as `filter(x -> !isnan(x), xs)` | `clean` only: its value is unchanged, so its consumers are not rebuilt (*early cutoff*) |
| add a number to `data/numbers.txt` | `numbers_file` and everything after it |
| `touch("data/numbers.txt")` | nothing: contents decide, not modification times |
| edit or delete `output/basics_macros.txt` | `summary_file`, which writes it again |
