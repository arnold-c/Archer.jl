# Archer.jl

Archer.jl is a pipeline toolkit for Julia in the spirit of R's
[`targets`](https://docs.ropensci.org/targets/). You declare an analysis as named
**targets**, each produced by a function of upstream targets. Every result is cached, and
each run rebuilds only what changed: the code, the data flowing in, or the input files.

## Installation

Install Archer.jl directly from GitHub:

```julia
import Pkg
Pkg.add(url = "https://github.com/arnold-c/Archer.jl")
```

## A first pipeline

Keep functions and types in a project module or package, and keep the pipeline description
in `_targets.jl` at the project root. Its last expression returns the pipeline:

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

Each `@target`'s dependencies are the targets its expression refers to: `clean_data`
depends on `raw_file`, and `summary` on `fits`. `pattern = grid` runs `fit_model` once per
element of `grid` (see [Branching](guide/branching.md)).

Run it from the project root:

```julia
using Archer
make_targets()                    # builds everything
make_targets()                    # builds nothing: everything is up to date
read_target(:summary)            # the stored value
@load_targets clean_data fits     # clean_data = read_target(:clean_data), ...
outdated_targets()                # what would rebuild, and why
target_status()                  # each target and its status, in colour
```

Edit `clean`, and the next `make_targets()` rebuilds `clean_data` and whatever depends on it. If
`clean_data` comes out the same as before, nothing downstream rebuilds.

The same pipeline can be written with plain functions instead of macros. A target's
dependencies are then the argument names of its function:

```julia
assemble_pipeline(
    target(:raw_file, () -> "data/raw.csv"; format = :file),
    target(:clean_data, raw_file -> clean(CSV.read(raw_file, DataFrame))),
    target(:grid, () -> vec([(alpha = a, depth = d) for a in (0.1, 0.5), d in 2:4])),
    target(:fits, (clean_data, grid) -> fit_model(clean_data, grid); pattern = :grid),
    target(:summary, fits -> summarize(fits)),
)
```

## Where next

- [Quick start](tutorial.md): the core features, step by step: a project, a first build, the
  graph, a code change, and debugging a failed target.
- [Declaring pipelines](guide/pipelines.md): the macro and function forms, fragments, static
  branching and replication.
- [Branching](guide/branching.md): static against dynamic branching, and branching over
  several parameters.
- [Kinds of targets](guide/target_kinds.md): values, storage formats, files, URLs, Quarto
  reports and Typst documents.
- [Running builds](guide/builds.md): selecting targets, fresh builds, errors, seeds and
  notifications.
- [Parallel and distributed builds](guide/parallel.md): jobs, tasks, threads, slots and
  worker processes, and how they fit together.
- [Running on a Slurm cluster](guide/slurm.md): workers from a Slurm allocation, with
  SlurmClusterManager.jl.
- [What triggers a rebuild](guide/rebuilds.md): how changes are detected, and cues.
- [Inspecting a pipeline](guide/inspecting.md): reading results and viewing the graph.
- [Large pipelines](guide/large_pipelines.md): keeping loads and reads fast.
- [Examples](examples/index.md): a runnable pipeline for each feature, in both forms,
  including [MCMC chains with progress](examples/mcmc_chains.md).
- [API reference](api.md).
