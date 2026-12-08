# Examples

The repository's [`examples/`](https://github.com/arnold-c/Archer.jl/tree/main/examples)
directory is a small project with one pipeline per feature of Archer. Each pipeline is
written twice, once with functions (`target`, `map_targets`, ...) and once with macros
(`@target`, `@map_targets`, ...). The two forms declare the same targets and store the same values,
so you can read them side by side and pick the style you prefer. The pages in this section
walk through each one, and show the code as it is in the repository.

| Example | Pipelines | Shows |
| --- | --- | --- |
| [Basics](basics.md) | `basics_*` | targets and dependencies, input and output files, what rebuilds after an edit, early cutoff |
| [Dynamic branching](branching.md) | `branching_*` | `pattern`, branching over branches, `Cross`/`cross`, `Map`/`map`, `Head`/`head`, `Sample`/`sample` |
| [Static branching and fragments](mapping.md) | `mapping_*` | `map_targets` and `combine_targets` / `@map_targets`; targets declared apart from the pipeline (`@targets`) |
| [Replication and seeds](replication.md) | `replication_*` | `replicate_targets` / `@replicate_targets`, `map_replicate_targets` / `@replicate_targets` in `@map_targets`, the pipeline seed |
| [Errors](errors.md) | `errors_*` | error modes (`:trim`, `:null`, `:continue`), `retries`, and debugging a failure |
| [Parallel builds](parallel.md) | `parallel_*` | `jobs`, `slots`, `deployment`, seeds across jobs, `Distributed` workers |
| [MCMC chains with progress](mcmc_chains.md) | `progress_*` | MCMC chains as the targets of a map, `progress_reporter`, the live footer |
| [MCMC samplers with MCMCProgress.jl](mcmc_samplers.md) | `.test-progress-bar/` | `mcmc_progress_reporter` for samplers that report through MCMCProgress.jl |
| [Storage and cues](storage.md) | `storage_*` | `format = :jls` and `:file`, `Cue`, `cue_age`, `cue = :always` |
| [Several pipelines](imports.md) | `imports_*` | importing a target from another pipeline, reading pipelines from a script |

## The project

```
examples/
  Project.toml          # the project's environment (the ArcherExamples package)
  src/                  # the functions the pipelines call, one file per feature
  data/numbers.txt      # an input file
  pipelines/
    basics_functions/_targets.jl
    basics_macros/_targets.jl
    ...                 # <feature>_functions and <feature>_macros for each feature
  scripts/              # a script that reads results
  check.jl              # builds every pipeline and checks the two forms agree
  version_check.jl      # checks that hashes survive a Julia upgrade
```

The functions the pipelines call live in a package, `ArcherExamples` (`src/`), rather than
in the pipeline scripts. This is how an Archer project is meant to be laid out: a
`_targets.jl` only says which targets there are (see [Declaring
pipelines](../guide/pipelines.md)). Because the package is under the project directory,
Archer tracks its source: edit a function, with Revise loaded, and the targets that reach it
rebuild.

The project is itself an example of [several pipelines](../guide/multiple_pipelines.md):
each directory of `pipelines/` is a pipeline, with its own store in `_targets/<pipeline>/`.
Pipelines that write files put them in `output/`. Both directories are git-ignored, so
delete them to start over.

## Setting up

Clone the repository, then, from `examples/`:

```sh
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. -t 4
```

On Julia 1.10, which does not read the `[sources]` entry of `Project.toml`, run
`Pkg.develop(path = "..")` before `Pkg.instantiate()`.

```julia
julia> using Revise   # first, so edits to src/ reach the session
julia> using Archer
julia> pipeline_list()
18-element Vector{Symbol}:
 :basics_functions
 :basics_macros
 ⋮
```

Name the pipeline in each call, or make one current for the session with
[`use_pipeline_globally!`](@ref):

```julia
make_targets(pipeline = :basics_macros)
read_target(:summary; pipeline = :basics_macros)

use_pipeline_globally!(:basics_macros)   # from now on, calls without `pipeline` mean basics_macros
make_targets()
read_target(:summary)
```

The example pages use the macro pipelines; the function ones behave the same (swap
`_macros` for `_functions`). Calls without `pipeline` assume you have made the page's
pipeline current.

## Functions or macros

Each page shows both forms as tabs. They differ only in how dependencies are found: from
a function's argument names, or from the names an expression refers to (see [Declaring
pipelines](../guide/pipelines.md)). [`check.jl`](#Checking-every-example) checks that the
two forms of each pipeline store the same values.

## Calls for any pipeline

Besides what each page suggests, every example can be explored with `outdated_targets()`,
`target_status()`, `print(dot_graph())` and the other helpers in [Inspecting a
pipeline](../guide/inspecting.md). `plot_graph()` needs a Makie backend, which the
examples project does not include: `Pkg.add("GLMakie")`, then `using GLMakie`.

## Checking every example

From the repository root:

```sh
julia --project=examples -t 4 examples/check.jl
```

This builds every pipeline in a copy of `examples/`, so your own stores and output files
are left alone. It checks what each example page promises, and that both forms of each
pipeline store the same values. It ends with `All ... checks passed.`, or exits with status
1.

## Checking a Julia upgrade

`version_check.jl` builds both basics pipelines, then rebuilds them under other Julia
versions against the same stores (`examples/.version_check/`, or
`ARCHER_VERSION_CHECK_DIR`). Functions are hashed from their source and macro targets from
their expressions, so both are checked. With juliaup, from the repository root:

```sh
julia +1.10 examples/version_check.jl --reset    # reference build
julia +1.11 examples/version_check.jl            # must build nothing
julia +release examples/version_check.jl         # must build nothing
```

Each run prints how each target's code was hashed. `source` hashes are stable across Julia
versions, but `lowered` ones are not, so those targets may rebuild once (reported as
expected, not as a failure). A later run exits with status 1 if a source-hashed target was
rebuilt. See [How code is tracked](../guide/rebuilds.md#How-code-is-tracked).
