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

`numbers_file` and `summary_file` are [file targets](../guide/target_kinds.md#Files): their
value is a path, and the file's contents decide what rebuilds. The functions they call are
in the `ArcherExamples` package:

```@eval
Main.example_source("src/basics.jl")
```

## Build it

```julia
tar_use_globally!(:basics_macros)
tar_make()            # 6 built
tar_read(:summary)    # (n = 4, mean = 5.5, max = 8.0)
tar_make()            # builds nothing: everything is up to date
```

`data/numbers.txt` holds `3.0 1.5 NaN 4.0 2.5`: `clean` drops the `NaN`, and `scaled`
doubles the rest.

## What rebuilds

Make one change at a time, look at `tar_outdated()`, then `tar_make()`. Edits to `src/`
reach both basics pipelines, since they share the helpers. They need Revise loaded before
the first build: without it, the session keeps running the code it loaded, while
`tar_make` hashes the edited files. Restart Julia, or build with `fresh = true`, if you
started without it.

| Change | Rebuilds |
| --- | --- |
| nothing | nothing |
| add a comment or blank lines to `src/basics.jl` | nothing: comments and layout are not code |
| in `rescale`, change the factor `2` to `3` | `scaled` (`:code_changed`), then `summary` and `summary_file` |
| rewrite `drop_missing` as `filter(x -> !isnan(x), xs)` | `clean` only: its value is unchanged, so its consumers are not rebuilt (*early cutoff*) |
| add a number to `data/numbers.txt` | `numbers_file` and everything after it |
| `touch("data/numbers.txt")` | nothing: contents decide, not modification times |
| delete `output/basics_macros.txt` | `summary_file` |

[What triggers a rebuild](../guide/rebuilds.md) gives the full rules.
