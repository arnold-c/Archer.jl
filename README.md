# Archer

[![Build Status](https://github.com/arnold-c/Archer.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/arnold-c/Archer.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Aqua](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

A pipeline toolkit for Julia in the spirit of R's
[`targets`](https://docs.ropensci.org/targets/). Declare an analysis as named
**targets**, each produced by a function of upstream targets. Every result is cached
(as a JLD2 file) and each run rebuilds only what changed: the code, the data
flowing in, or the input files. Independent targets and branches can run in
parallel, as Julia tasks or on `Distributed` worker processes.

The full documentation is at <https://archer.callumarnold.com>.

## A first pipeline

Keep functions (and types) in a project module or package, and keep the pipeline
description in `_targets.jl` at the project root. Its last expression returns the
pipeline:

```julia
# _targets.jl
using Archer
using MyAnalysis            # defines clean, fit_model, summarize, ...

@pipeline begin
    @target raw_file   = "data/raw.csv"            format = :file
    @target clean_data = clean(CSV.read(raw_file, DataFrame))
    @target grid       = [(alpha = a, depth = d) for a in (0.1, 0.5), d in 2:4] |> vec
    @target fits       = fit_model(clean_data, grid)    pattern = grid
    @target summary    = summarize(fits)
end
```

Run it from the project root:

```julia
using Archer
make_targets()                    # builds everything
make_targets()                    # builds nothing: everything is up to date
read_target(:summary)            # the stored value
@load_targets clean_data fits     # clean_data = read_target(:clean_data), ...
outdated_targets()                # what would rebuild, and why
target_list()                    # target names by section, in build order
target_status()                  # the same, with each target's status, in colour
dot_graph()                     # Graphviz text of the pipeline, coloured by status
```

Each `@target`'s dependencies are the targets its expression refers to. Names the
expression binds itself (comprehension variables, lambda arguments, `let` and `do`
bindings) are not dependencies, and a name that is neither a target nor defined where the
pipeline is written is an error that names its line. A target's own name means what it
means outside the pipeline, so `@target summary = summary(fits)` calls `summary`.

Each target name can be declared only once in a pipeline. Declaring a name twice, in the
same block, in two fragments, or through names that `@map_targets`, `map_targets` or `@replicate_targets` generate,
is an error that gives the line of each declaration.

### Fragments, static branching and replication

`@targets` declares part of a pipeline, so each analysis can live in its own file: names
are resolved when `assemble_pipeline` (or `@pipeline`) puts the fragments together. Inside a
block, `@map_targets` declares targets once per value, as `map_targets` does, and `@replicate_targets` replicates an
expression, as `replicate_targets` does:

```julia
# One MCMC fit of `data`, as a fragment a function returns
mcmc_fit(; chains) = @targets begin
    @target tuning = tune(data, priors)
    @map_targets(1:chains) do k
        @target chain = run_chain(data, priors, tuning, k)   # chain_1, chain_2, ...
    end
    @target fit = combine(collect(chain))                     # this fit's chains, in order
end

models = @targets begin
    @target priors = default_priors()
    @map_targets((seir = SEIR(), staged = Staged())) do model
        @map_targets((real = :real, synthetic = :synthetic); prefix = true) do source
            @target data = load_data(model, source)          # real_data_seir, ...
            mcmc_fit(; chains = 4)                           # real_fit_seir, ...
        end
    end
    @target comparison = compare(fit)          # fit.seir.real, fit.staged.synthetic, ...
    @replicate_targets null = simulate_null(priors)  batches = 10  reps = 100
end

assemble_pipeline(models; seed = 2026)
```

Within a branch a name means that branch's target: `data` in the fragment is
`real_data_seir` in the `real`, `seir` branch. Outside a `@map_targets`, a template's name means
all of its targets, as a `NamedTuple` keyed by suffix (nested for nested maps), and the
name a branch gives it refers to that branch's: inside the `seir` branch `real_fit` is
`real_fit_seir`, and outside the maps it is both models' real-data fits. A block may
also assign variables its targets share (`directory = "output"`) and splice in fragments
or `target()`s. Names, suffixes, groups and order follow `map_targets` (below), so
`make_targets(names = [:real_fit])` builds both models' real-data fits.

Without macros, the same pipeline is built from plain functions. A target's
dependencies are the argument names of its function:

```julia
assemble_pipeline(
    target(:raw_file, () -> "data/raw.csv"; format = :file),
    target(:clean_data, raw_file -> clean(CSV.read(raw_file, DataFrame))),
    target(:fits, (clean_data, grid) -> fit_model(clean_data, grid); pattern = :grid),
)
```

For static branching (R's `map_targets`), `map_targets` calls a template once per value and
suffixes the names of the targets it returns. Dependencies between targets of the same
template get the same suffix, so they can still be written as argument names:

```julia
m = map_targets((ols = OLS(), lasso = Lasso(0.1))) do model
    (
        target(:fit, clean_data -> fit(model, clean_data)),   # fit_ols, fit_lasso
        target(:summary, fit -> summarize(fit)),              # summary_ols, summary_lasso
    )
end
assemble_pipeline(clean_data_target, m, combine_targets(:all_fits, (xs...) -> reduce(vcat, xs), m.summary))
```

Suffixes are the keys of a `NamedTuple` or `Dict`; otherwise the values themselves when
they are symbols, strings, integers or tuples of those (`Iterators.product` crossings give
`fit_ols_1`); otherwise positions. Override with `names = [...]` or `names = v -> ...`.
The result maps template names to their targets (`m.fit`), and `assemble_pipeline` flattens it.
A template name also works in every `names` keyword: `make_targets(names = [:fit])`,
`invalidate_targets(names = :fit)` and `delete_targets(names = :fit)` act on all of its targets,
while a generated name such as `:fit_ols` acts on that one alone (the next `make_targets`
rebuilds only it and its descendants).

`map_targets` is a convenience: a comprehension works too, with explicit `deps` for
generated names:

```julia
fits = [target(Symbol(:fit_, m), data -> fit(m, data)) for m in (:ols, :lasso)]
assemble_pipeline(fits, combine_targets(:all_fits, (xs...) -> reduce(vcat, xs), fits))
```

## What triggers a rebuild

A target is rebuilt when, in order:

1. you force it (`make_targets(force = true)`, `cue = :always`),
2. it has never been built, or its object or files are missing,
3. its last build failed,
4. the **source of its function** changed (comments, whitespace and moving code do not count),
5. the source of any **user function, type or global it reaches** changed (recursively, all methods),
6. its dependencies changed, or
7. an upstream value changed, or (for file and URL targets) a file's contents or a URL
   changed.

A target's `cue` changes which of these rules apply: `:always`, `:never`,
`Cue(code = false)` (ignore changes to the code it calls), `cue_age(Day(7))` or
`cue_force(condition)`.

A rebuilt target whose output is identical stops the change there: its consumers
see an unchanged value hash and are not rebuilt (*early cutoff*).

Hashes come from parsed source, not lowered code, so upgrading Julia does not by
itself rebuild anything. Methods that a macro or `struct` generates (`@kwdef`
constructors, default constructors, `@eval`) are hashed from the macro call or
`struct` that generates them, and user-defined macros are followed like
functions. Only code whose source cannot be found (defined with `eval`, or at
the REPL without Revise) falls back to lowered code and is flagged.

Hashes do not depend on the numbers Julia gives the functions it generates
(keyword bodies such as `#f#12`, anonymous functions and closures), which
change whenever code earlier in the module does: generated functions, including
lambdas stored in globals or captured by a target, are identified by what they
do.

"User code" is anything under the project directory, plus locations listed in
`assemble_pipeline(...; track = [MyLabUtils, "../shared"])`. Installed packages are
covered by a Manifest check: when `Manifest.toml` changes, `make_targets` names the
packages that moved, and `track_manifest = true` rebuilds everything.

### Restoring earlier results

With the historical cache on (`make_targets(cache = true)`, or `cache = true` in the project's
preferences), every built value is also kept under a hash of what it was built from. When
an edit is undone, the targets it touched are restored from the cache instead of rebuilt:
`outdated_targets()` reports them as `:cached`, `make_targets()` lists them as `restored`, and
`restore_targets()` restores them without building anything else. `prune_target_cache(keep_last =
5)` (or the `cache_keep_last` preference) keeps it small. File and URL targets, imports and
forced targets are never cached. See
[Restoring earlier results](docs/src/guide/cache.md).

## Target kinds

- **Values** (default): the result is stored with JLD2. Even constants are targets,
  so changing a setting rebuilds exactly its consumers. `format` picks another
  storage format: `:jls` (Julia's `Serialization`), or for tables `:arrow`
  (`using Arrow`), `:parquet` (`using Parquet2`) or `:csv` (`using CSV`).
- **File targets** (`format = :file`): the function returns a path, a vector of
  paths, or a directory. Contents decide: editing an input file rebuilds its
  consumers, touching it does not, and deleting an output rebuilds the target
  that wrote it. Consumers receive the path. Paths are relative to the project root,
  which is the working directory during a build.
- **URL targets** (`format = :url`): the function returns one or more URLs, which are
  checked with an HTTP `HEAD` request on every run (nothing is downloaded); consumers
  rebuild when one changes. Offline, the last check is kept with a warning.
- **Dynamic branching** (`pattern = :other`): the function runs once per element of
  the pattern target's vector. Branches are named by the hash of their element, so
  adding, removing or reordering elements rebuilds only the new ones, and a change to
  one element rebuilds one branch (and, through `pattern = :branching_target`, one
  chain of branches). Downstream targets receive the vector of branch values.
- **Quarto reports** (`quarto_target`, or `@quarto_target` in `@pipeline` and `@targets`): see below.
- **Imports** (`target(:clean; from = :prep)`, or `@target clean from = :prep`):
  another pipeline's target, read from its store; see [Several pipelines](#several-pipelines).

## Quarto reports

A report renders one Quarto document with the `quarto` CLI:

```julia
@pipeline begin
    @target model   = fit_model(clean_data)
    @quarto_target report  = "reports/report.qmd"
    @quarto_target "reports/appendix.qmd"  params = (draft = true,)   # named :appendix
end
# or: quarto_target(:report, "reports/report.qmd"; quarto_args = ["--to", "pdf"])
```

Its dependencies are the targets its Julia cells (and inline `` `{julia} ...` ``
code, documents it includes with `{{< include >}}`, and Julia files its code
loads with `include("analysis.jl")`, recursively) read with `read_target(:name)` or
`@load_targets name`; they are found without running anything, so add any whose
names are computed with `deps = [...]` (and computed include paths with
`extra_files`). The report is rebuilt when one of those targets changes, when
the text of the document or an included file changes (by content: touching it
does nothing), or when an output file is deleted or edited. Code loaded from
packages (`using MyAnalysis`) is not tracked. `read_target(:report)` gives the
output paths followed by the source paths. Paths are relative to `_targets.jl`. A read
of another pipeline's target, `read_target(:clean; pipeline = :prep)`, is tracked too: the
report rebuilds when it changes there.

Inside the document, `read_target` and `@load_targets` read the store of the build that
is rendering it, wherever the document's Julia environment is (this needs
Quarto's `engine: julia`). When rendering by hand, they read the current
pipeline's store; name another pipeline, or a store relative to the document, in
the front matter:

```yaml
engine: julia
targets-pipeline: prep              # or: targets-store: ../_targets/prep
```

Each render restarts Quarto's Julia worker for the document, so edited code is
never stale (`restart = false` keeps it), and refreshes Quarto's cache. Quarto's
output is shown only when a render fails; `quiet = false` prints it in the REPL
as the render runs, but only when the build runs one job at a time (with `jobs > 1`
it stays quiet, since concurrent output would interleave). Quarto
projects (`_quarto.yml`) and rendering one document several times with different
parameters are not supported.

## Several pipelines

A project can hold several pipelines, each with its own store. A single pipeline is
`_targets.jl` at the project root; several each get a directory under `pipelines/`, named
for the pipeline, with a `_targets.jl` that includes the code setting up its targets:

```
_targets.jl                 # pipeline `default` (or pipelines/default/_targets.jl)
pipelines/
  prep/_targets.jl          # pipeline `prep`
  prep/cleaning.jl          #   included by prep/_targets.jl, e.g. with include_pipeline()
_targets/
  default/  prep/           # one store per pipeline
```

```julia
make_targets()                    # the default pipeline, into _targets/default/
make_targets(pipeline = :prep)    # pipelines/prep/_targets.jl, into _targets/prep/
read_target(:clean; pipeline = :prep)   # every reading and inspecting function takes it
pipeline_list()               # [:default, :prep]

use_pipeline_globally!(:prep)      # make prep the current pipeline for the session
use_pipeline_locally!(:prep)       # ... or only for the script being run (`include`d)
```

Only the code that sets up a pipeline's targets belongs in `pipelines/`: keep documents,
data and analysis scripts elsewhere (`reports/`, `data/`, `scripts/`). Building a
pipeline warns about anything in its directory that is not Julia code, and about Julia
files its `_targets.jl` never includes. In a pipeline's `_targets.jl`,
`include_pipeline()` includes every `.jl` file of the pipeline's directory, and
`include_pipeline("utils")` those under `utils/`. A store belongs to the pipeline that
first built it, so building it as another pipeline is an error. To use another
pipeline's target, import it: `target(:clean; from = :prep)` reads prep's stored `clean`,
and its consumers rebuild when it changes there (a build checks it is recorded, and never
builds prep). See [Several pipelines](docs/src/guide/multiple_pipelines.md).

## Running builds

`make_targets(; names, force, keep_going, fresh, jobs, executor, ...)`:

- `names = [:model]` builds those targets and everything they depend on; a `map_targets`
  template name stands for all of its targets.
- `force = true` rebuilds the selection (or everything) whatever its status.
- `keep_going = true` carries on with independent targets after a failure and returns
  every error in the summary (`errors` maps each failed target or branch to its
  message); the default is the project's `on_error` preference (see below), else
  `false`.
- `fresh = true` builds in a new Julia process with the same project, so nothing from
  your session (code loaded before you edited it, globals or methods changed at the REPL,
  packages the script does not load) can affect the results. It costs a Julia start-up
  and package load per call, so use it for final and CI runs.
- `jobs = 4` (or `:auto`) runs independent targets and branches in parallel; see below.

It returns a `BuildSummary` listing what was built, restored from the cache, skipped,
errored or blocked, and
logs one line per finished target to the terminal and to `_targets/default/log/progress.log`:
`✔ target 1.2s (reason)` in green, `✖ target: error` in red. In a terminal, the targets
still running stay pinned below the log, each with a spinner and its time so far, above
a count of the targets done, running and queued (`progress = :lines` prints a
`▶ target (reason)` line at each start instead). Targets that need no build never wait
for a job slot: every up-to-date target in the selection is reported (`· target up to
date`) before the first job starts, and a target whose upstream was rebuilt to the same
value is settled as soon as that upstream finishes. `outdated_targets(names = [...])` shows
what a build would do without building. Values are held in memory only while a later
target in the run still needs them.

If you edit a source file without Revise and without restarting, the session still
runs the old code while the files on disk have changed, so `make_targets` stops with an
explanation rather than record the wrong hashes. Load Revise, restart, or use
`fresh = true`.

### Parallel builds

With `jobs = n`, up to `n` independent targets and branches run at once, each as a
Julia task; targets on the longest remaining path (by their last build times) start
first. `jobs = :auto` is one job per thread of the default threadpool. `jobs` counts
tasks, not threads: more jobs than threads still overlap targets that wait on I/O, but
CPU-bound targets only run in parallel when Julia has threads (`julia -t 8`). The
default is `1`, or the project's `jobs` preference (see below).

```julia
make_targets(jobs = 4)
```

Per-target options control how a target shares the jobs:

- `slots = 2` (or `:all`) makes a target occupy several jobs while it runs, for targets
  that are parallel themselves; `target_slots()` returns how many it was given, e.g.
  `OhMyThreads.tmap(f, xs; ntasks = target_slots())`. Slots only decide what runs alongside
  a target: they cannot stop it from using more threads.
- `deployment = :main` runs a target in the task that called `make_targets`, never at the
  same time as another `:main` target, for code that is not safe to run concurrently.

Concurrent targets share the process: they must not `cd`, change `ENV`, or mutate their
arguments (consumers of one upstream receive the same object).
`make_targets(check_mutation = true)` checks the last of these, at a cost, so turn it on in
tests and CI.

To run targets on other processes or machines, pass a `DistributedExecutor`:

```julia
using Distributed
addprocs(4)
make_targets(executor = DistributedExecutor(workers()))
```

Each worker loads `_targets.jl` itself, and the store must be on a filesystem the workers
share with the main process. [Parallel and distributed builds](docs/src/guide/parallel.md)
explains how jobs, tasks, threads, slots and workers relate, and
[Running on a Slurm cluster](docs/src/guide/slurm.md) how to use workers from a Slurm
allocation with SlurmClusterManager.jl.

### Errors, retries and seeds

By default an error stops the build, after running jobs have finished, and is rethrown. A
target's `error` option changes that: `:continue` blocks only its descendants, `:null` gives
consumers `nothing`, and `:trim` (branching targets) leaves failed branches out of its
value. `retries = n` (with `retry_delay`) reruns a failing target within one build. To
investigate a failure, `errored_targets()` lists what failed, `target_traceback(:model)` gives the
stack frames of its last failure, `target_workspace(:model)` (or `@target_workspace model`) the
arguments it failed with, and `rerun_target(:model)` calls its current function on them.

Every target runs with its own seed, derived from the pipeline seed and its name, so
results are the same whatever the order or parallelism of the build. Set the pipeline
seed with `@pipeline seed = 2026 begin ... end` or `assemble_pipeline(...; seed = 2026)`;
`target_seed()` returns the running target's seed (e.g. `StableRNG(target_seed())`).

To follow a build from another session, `target_progress()` gives the latest status of every
target and branch, and `poll_targets()` prints a summary every few seconds until it finishes.
To get a desktop notification when a build finishes or fails (including over SSH), pass
`notify = :auto` (or `:osc777` / `:osc9` / `:osc99` / `:bell`) or set `notify` in
`LocalPreferences.toml` (see [Build notifications](docs/src/guide/builds.md#build-notifications)).

## Helpers

| Function | Does |
| --- | --- |
| `read_target(:name)` / `@load_targets a b` | Read stored values; warns if one is not up to date (`on_outdated = :error` or `:ignore` to change that) |
| `outdated_targets()` | Targets that would rebuild, with reasons (conservative) |
| `target_manifest()` / `target_metadata()` | Target table / stored metadata table |
| `target_list(; names, descendants)` | Target names by section (constants, input files, computations, output files), per connected part of the graph, in build order |
| `target_status(; names, descendants)` | `target_list` with each target's status, coloured in the terminal: up to date (green), outdated with its reason (yellow), errored (red), not built (blue) |
| `invalidate_targets(names = [:a])` | Forget a target's metadata so it rebuilds; keep its object. `invalidate_targets()` does this for every target, after asking (`ask = false` skips the question) |
| `delete_targets(names = [:a])` | Delete a target's object and metadata |
| `prune_targets()` | Delete stored targets no longer in the pipeline |
| `destroy_target_store()` | Delete the whole store (asks first) |
| `restore_targets()` | Restore outdated targets from the historical cache, without running anything |
| `target_cache_info()` / `prune_target_cache(; keep_last)` / `clear_target_cache()` | The historical cache's size; keep its latest versions; empty it |
| `pipeline_list()` | The project's pipelines; every helper takes `pipeline = :name` |
| `dot_graph(; names, descendants)` | Graphviz DOT, optionally for a sub-graph; renders as SVG in notebooks if Graphviz is installed, `write("p.dot", dot_graph())` saves it |
| `plot_graph(; names, descendants, interactive)` | Plot (needs a Makie backend, e.g. `using CairoMakie`); with GLMakie (a window) or WGLMakie (a browser tab) active it is interactive by default: drag targets (shift-click or shift-drag to select several and move them together), pan and zoom, and hide targets by kind or status, hide the selection, show only the selection, or bring back everything upstream or downstream of the targets still shown, from the side panel (`interactive = false` for a static figure) |
| `pick_targets()` | At the REPL: pick targets in a fuzzy finder (type part of a name, tab or ctrl-a to select, enter to finish), then run `make_targets`, `invalidate_targets`, `target_status` or `plot_graph` on them, chosen the same way |

## Practical notes

- `read_target` and `@load_targets` return the last stored value even when a target is
  outdated or invalidated, with a warning. The check uses the script of the pipeline
  that built the store, so code edits count. Make it an error (or skip the check)
  for a project in its `LocalPreferences.toml`:

  ```toml
  [Archer]
  on_outdated = "error"   # or "warn" (default), "ignore"
  stores_dir = "/scratch/me/_targets"   # where the stores go, relative to the project root
  jobs = "auto"   # make_targets's default jobs: a number, or "auto" (Threads.nthreads(:default))
  on_error = "continue"   # or "stop" (default): whether make_targets keeps going after a failure
  pipelines_dir = "code/pipelines"   # where several pipelines live (default "pipelines")
  cache = true            # keep earlier results in the historical cache
  cache_keep_last = 5     # versions of each target the cache keeps after a build
  on_cache = "restore"    # read_target of a cached value: "ask" (default), "restore", "warn", "error"
  notify = "auto"         # terminal notification on build end: false/"off" (default), true/"auto", "osc9", "osc777", "osc99", "bell"
  notify_min_seconds = 10 # skip notifications for builds shorter than this (default 0)
  ```

- Put functions and types in a **named module or package**. Values are stored with
  JLD2, which records types by module path; types defined inside `_targets.jl` (a
  fresh anonymous module each run) cannot be loaded later.
- Target functions must have one method with positional arguments, unless you pass
  `deps = [...]`. Argument names starting with `_` are reserved.
- A user type can customise value hashing with `Archer.value_hash(x)`, returning a
  string; the default hashes the stored object file.
- Known limits: code reached only through dynamic dispatch on runtime values
  (`getfield(mod, sym)`), `@generated` functions, and several lambdas with identical
  arguments on one line (edits rebuild all of them). `cue = :always` and
  `make_targets(force = true)` cover these.
- With hundreds of targets, write `@pipeline`/`@targets` blocks at the top level of
  `_targets.jl` (or files it `include`s), where they are split into one statement per
  line, so loading the script stays fast. See
  [Large pipelines](docs/src/guide/large_pipelines.md).

## Development

Tests are `@testitem`s that live next to the code in `src/`, with Aqua and JET
checks in `test/runtests.jl`. Unit tests also run JET on the calls they make
with `@test_call` from the `JETChecks` test module (`src/testing.jl`), which
catches what `JET.test_package` misses with only declared argument types. Run
them with `juliati` (`juliati --filter ...` for one item or file); `just properties` runs
the property tests of the scheduler and store, and `just concurrency 1` (or `4`) the
scheduler's tests on that many threads, as CI does. The design is described in
[`plan.md`](plan.md) and, for several pipelines, [`multiple-pipelines.md`](multiple-pipelines.md);
the user guide lives in `docs/` (`just docs` serves it with live reload; see
[Writing the docs](docs/src/developers/docs.md)), and runnable demos in
[`examples/`](examples/README.md), which the docs' Examples section walks through.
