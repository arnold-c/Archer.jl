# Archer.jl

[![Docs](https://img.shields.io/badge/docs-stable-blue.svg)](https://archer.callumarnold.com/stable/)
[![Docs](https://img.shields.io/badge/docs-dev-blue.svg)](https://archer.callumarnold.com/dev/)
[![Build Status](https://github.com/arnold-c/Archer.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/arnold-c/Archer.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Coverage](https://codecov.io/gh/arnold-c/Archer.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/arnold-c/Archer.jl)
[![Aqua](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

A pipeline toolkit for Julia in the spirit of R's
[`targets`](https://docs.ropensci.org/targets/). Declare an analysis as named
**targets**, each produced by a function of upstream targets. Every result is cached
and each run rebuilds only what changed — the code, the data flowing in, or the input
files — with support for static and dynamic branching, Quarto and Typst documents, multiple
pipelines, historical caching, and parallel or distributed execution.

## Installation

```julia
using Pkg
Pkg.add("Archer")
```

## Quick example

Keep functions and types in a project module or package, and declare the pipeline in
`_targets.jl` at the project root:

```julia
# _targets.jl
using Archer
using MyAnalysis            # defines clean, fit_model, summarize, ...

@pipeline begin
    @target raw_file   = "data/raw.csv"            format = :file
    @target clean_data = clean(CSV.read(raw_file, DataFrame))
    @target grid       = vec([(alpha = a, depth = d) for a in (0.1, 0.5), d in 2:4])
    @target fits       = fit_model(clean_data, grid)    pattern = grid
    @target summary    = summarize(fits)
end
```

Run it from the project root:

```julia
using Archer
make_targets()                    # builds everything
make_targets()                    # builds nothing: everything is up to date
read_target(:summary)             # the stored value
@load_targets clean_data fits     # clean_data = read_target(:clean_data), ...
outdated_targets()                # what would rebuild, and why
target_status()                   # each target and its status, in colour
```

Edit `clean` and the next `make_targets()` rebuilds `clean_data` and whatever depends on
it; if `clean_data` comes out unchanged, nothing downstream rebuilds. Pipelines can also
be declared with plain functions (`assemble_pipeline` and `target`) instead of macros.

## Documentation

See the [full documentation](https://archer.callumarnold.com) for the
[Quick start](https://archer.callumarnold.com/stable/tutorial),
user guides covering
[declaring pipelines](https://archer.callumarnold.com/stable/guide/pipelines),
[branching](https://archer.callumarnold.com/stable/guide/branching),
[target kinds, Quarto reports and Typst documents](https://archer.callumarnold.com/stable/guide/target_kinds),
[several pipelines](https://archer.callumarnold.com/stable/guide/multiple_pipelines),
[rebuild rules](https://archer.callumarnold.com/stable/guide/rebuilds),
[historical caching](https://archer.callumarnold.com/stable/guide/cache),
[running builds](https://archer.callumarnold.com/stable/guide/builds),
[parallel, distributed and Slurm execution](https://archer.callumarnold.com/stable/guide/parallel),
and [inspecting pipelines](https://archer.callumarnold.com/stable/guide/inspecting),
plus runnable [examples](https://archer.callumarnold.com/stable/examples/) and the
[API reference](https://archer.callumarnold.com/stable/api).

## Development

Tests are `@testitem`s living alongside the code in `src/`, with Aqua and JET checks in
[`test/runtests.jl`](test/runtests.jl). Run them with `Pkg.test()` or `juliati` (see
[`justfile`](justfile) for property, concurrency, and docs recipes, and
[`docs/src/developers/docs.md`](docs/src/developers/docs.md) for writing docs).
