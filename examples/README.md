# Examples

A small project with one pipeline per feature of Archer, each written twice:
once with functions (`target`, `map_targets`, ...) and once with macros
(`@target`, `@map_targets`, ...). The two forms of a pipeline declare the same targets
and store the same values, so you can read them side by side and pick the
style you prefer. The Examples section of the documentation
([`docs/src/examples/`](../docs/src/examples/index.md)) walks through each one.

```
examples/
  Project.toml          # the project's environment (the ArcherExamples package)
  src/                  # the functions the pipelines call, one file per feature
  data/numbers.txt      # an input file
  pipelines/
    basics_functions/_targets.jl
    basics_macros/_targets.jl
    ...                 # <feature>_functions and <feature>_macros for each feature
  quarto/               # Quarto report (`_quarto.yml` + Lua filter) and website project
  typst/                # Typst flowchart (SVG) and report (PDF) using @local/archer
  scripts/              # a script that reads results
  check.jl              # builds every pipeline and checks the two forms agree
  version_check.jl      # checks that hashes survive a Julia upgrade
```

The helpers live in a package (`src/ArcherExamples.jl`) rather than in the
pipeline scripts, which is how an Archer project is meant to be laid out: a
`_targets.jl` only says which targets there are.

## Set up

From this directory (`examples/`):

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
20-element Vector{Symbol}:
 :basics_functions
 :basics_macros
 ⋮
```

Each pipeline has its own store, `_targets/<pipeline>/`, and pipelines that
write files put them in `output/`. Both are git-ignored: delete them to start
over. Name the pipeline in each call, or make one current for the session:

```julia
make_targets(pipeline = :basics_macros)
read_target(:summary; pipeline = :basics_macros)

use_pipeline_globally!(:basics_macros)   # from now on, calls without `pipeline` mean basics_macros
make_targets()
read_target(:summary)
```

## Functions or macros

With functions, a target's dependencies are the argument names of its
function; with macros, they are the targets its expression refers to:

```julia
# pipelines/basics_functions/_targets.jl
assemble_pipeline(
    target(:numbers_file, () -> "data/numbers.txt"; format = :file),
    target(:numbers, numbers_file -> read_numbers(numbers_file)),
    target(:clean, numbers -> drop_missing(numbers)),
    ...
)

# pipelines/basics_macros/_targets.jl
@pipeline begin
    @target numbers_file = "data/numbers.txt" format = :file
    @target numbers = read_numbers(numbers_file)
    @target clean = drop_missing(numbers)
    ...
end
```

The options of `target(...; option = value)` are written after the
expression with macros: `@target name = expression option = value`.

## The examples

| Feature | Pipelines | Shows |
| --- | --- | --- |
| [Basics](#basics) | `basics_*` | targets and dependencies, input and output files, what rebuilds after an edit, early cutoff |
| [Dynamic branching](#dynamic-branching) | `branching_*` | `pattern`, branching over branches, `Cross`/`cross`, `Map`/`map`, `Head`/`head`, `Sample`/`sample` |
| [Static branching](#static-branching-and-fragments) | `mapping_*` | `map_targets` and `combine_targets` / `@map_targets`; targets declared apart from the pipeline (`@targets`) |
| [Replication and seeds](#replication-and-seeds) | `replication_*` | `replicate_targets` / `@replicate_targets`, `map_replicate_targets` / `@replicate_targets` in `@map_targets`, the pipeline seed |
| [Errors](#errors) | `errors_*` | error modes (`:trim`, `:null`, `:continue`), `retries`, and debugging a failure |
| [Parallel builds](#parallel-builds) | `parallel_*` | `jobs`, `slots`, `deployment`, seeds across jobs, `Distributed` workers |
| [Progress](#progress) | `progress_*` | the live footer, `progress_reporter`, targets finishing one after another |
| [Storage and cues](#storage-and-cues) | `storage_*` | `format = :jls` and `:file`, `Cue`, `cue_age`, `cue = :always` |
| [Several pipelines](#several-pipelines) | `imports_*` | importing a target from another pipeline, reading pipelines from a script |
| [Quarto reports and projects](#quarto-reports-and-projects) | `quarto_*` | `@quarto_target` with `_quarto.yml`, `_metadata.yml`, `output-dir`, themes and Lua filters; `@quarto_project` rendering a whole website |
| [Typst documents](#typst-documents) | `typst_*` | `@typst_target` reading `:json`, `:toml`, `:yaml`, `:file`, branching targets, and upstream Typst SVGs via `@preview/archer`; `DocumentFormat` early cutoff |

The sections below use the macro pipelines; the function ones behave the same
(swap `_macros` for `_functions`). Calls without `pipeline` assume you have
made the section's pipeline current, e.g. `use_pipeline_globally!(:errors_macros)`.

### Any pipeline

These work on every pipeline:

| Call | Gives |
| --- | --- |
| `make_targets()` | builds what is outdated; a second call builds nothing |
| `outdated_targets()` | what would rebuild, and why |
| `read_target(:name)`, `@load_targets name` | a stored value; `@load_targets` assigns it to a variable of the same name |
| `target_status()`, `target_list()` | the targets in build order, with their status |
| `target_manifest()`, `target_metadata()` | the declared targets, and what the store records about them |
| `print(dot_graph())` | the pipeline as Graphviz DOT, coloured by status |
| `plot_graph()` | the pipeline as a figure; needs a Makie backend (`Pkg.add("GLMakie")`, then `using GLMakie`), and is interactive with GLMakie or WGLMakie |
| `invalidate_targets(names = [:name])`, `delete_targets(names = [:name])` | make a target rebuild (keeping or deleting its value) |
| `pick_targets()` | pick targets in a fuzzy finder, then build, invalidate or show them |
| `make_targets(fresh = true)` | builds in a new Julia process, so nothing from your session leaks in |

### Basics

[`basics_functions`](pipelines/basics_functions/_targets.jl),
[`basics_macros`](pipelines/basics_macros/_targets.jl),
[`src/basics.jl`](src/basics.jl).
An input file is read, cleaned, rescaled and summarised, and the summary is
written to an output file:

```
numbers_file → numbers → clean → scaled → summary → summary_file
```

```julia
use_pipeline_globally!(:basics_macros)
make_targets()            # 6 built
read_target(:summary)    # (n = 4, mean = 5.5, max = 8.0)
```

Then make one change at a time, look at `outdated_targets()`, and `make_targets()`.
Edits to `src/` reach both basics pipelines, since they share the helpers.
They need Revise loaded before the first build: without it, the session keeps
running the code it loaded, while `make_targets` hashes the edited files. Restart
Julia, or build with `fresh = true`, if you started without it.

| Change | Rebuilds |
| --- | --- |
| nothing | nothing |
| add a comment or blank lines to `src/basics.jl` | nothing: comments and layout are not code |
| in `rescale`, change the factor `2` to `3` | `scaled` (`:code_changed`), then `summary` and `summary_file` |
| rewrite `drop_missing` as `filter(x -> !isnan(x), xs)` | `clean` only: its value is unchanged, so its consumers are not rebuilt (*early cutoff*) |
| add a number to `data/numbers.txt` | `numbers_file` and everything after it |
| `touch("data/numbers.txt")` | nothing: contents decide, not modification times |
| delete `output/basics_macros.txt` | `summary_file` |

### Dynamic branching

[`branching_functions`](pipelines/branching_functions/_targets.jl),
[`branching_macros`](pipelines/branching_macros/_targets.jl).
`draws` runs once per element of `sizes` (a *branch* each), `means` once per
branch of `draws`, and pattern combinators combine several targets' elements.
Consumers of a branching target receive the vector of its branch values.

| Call or change | Gives |
| --- | --- |
| `read_target(:means)` | 3 means, one per size |
| `read_target(:grid_means)` | 6 means: `Cross(:sizes, :rates)` / `cross(sizes, rates)` |
| `read_target(:paired)` | `[(10, 0.5), (100, 2.0)]`: `Map(Head(:sizes, 2), :rates)` / `map(head(sizes, 2), rates)` |
| `read_target(:picked)` | two sizes, `Sample(:sizes, 2)` / `sample(sizes, 2)`, the same two on every build |
| add `10000` to `sizes` | one new branch of `draws` and of `means`, two of `grid_means`, and `overall_mean`; the existing branches are kept |

Branches are named after a hash of their element (`draws/3931e98c`), so
reordering or extending `sizes` rebuilds only what is new.

### Static branching and fragments

[`mapping_functions`](pipelines/mapping_functions/_targets.jl),
[`mapping_macros`](pipelines/mapping_macros/_targets.jl).
A noisy sine wave is smoothed with three window sizes, by `map_targets` or `@map_targets`:
each declares `smoothed` and `error` once per window, as `smoothed_short`,
`error_short`, `smoothed_medium`, ... `best` combines the errors. With
`combine_targets` the values arrive positionally; with macros, `error` outside the
`@map_targets` is a `NamedTuple` keyed by suffix. `report` is declared apart from the
pipeline: as a tuple of targets, or as an `@targets` fragment.

| Call or change | Gives |
| --- | --- |
| `read_target(:best)`, `read_target(:report)` | the window with the smallest error |
| `make_targets(names = [:error])` | a template name selects all of its targets |
| change `medium = 9` to `medium = 11` | `smoothed_medium`, `error_medium`, `best`; `report` only if the best window changed |
| add `huge = 61` to `WINDOWS` | `smoothed_huge`, `error_huge`, `best` |

### Replication and seeds

[`replication_functions`](pipelines/replication_functions/_targets.jl),
[`replication_macros`](pipelines/replication_macros/_targets.jl).
`boot_means` runs a bootstrap 100 times, as 4 branches of 25; `detections`
estimates a test's power, replicated for each of two sample sizes. Every
target, branch and replication runs with its own seed, derived from the
pipeline's `seed` and its name, so the two forms store the same random numbers.

| Call or change | Gives |
| --- | --- |
| `read_target(:boot_means)` | 100 values (consumers use this target; `boot_means_batches` holds the batches) |
| `read_target(:power)` | `(small = ..., large = ...)` |
| `batches = 5` for `boot_means` | one new batch; the first 100 values are kept |
| a new `seed` | every random target rebuilds (`:seed_changed`) |

Inside a target, `target_seed()` gives its seed, e.g. for `StableRNG(target_seed())`
when results must not change across Julia versions.

### Errors

[`errors_functions`](pipelines/errors_functions/_targets.jl),
[`errors_macros`](pipelines/errors_macros/_targets.jl).
Some targets fail on purpose, each with an error mode that lets the build go on:

```
✖ roots/9ce1146a: DomainError with -1.0: ...
✖ value: KeyError: key "c" not found
✖ strict: DomainError with -4.0: ...
⊘ after_strict skipped: upstream strict failed
✖ analysis: DomainError with -7.5: ...
✖ model_fit: ArgumentError: singular Gram matrix: ...
↻ connection attempt 1 failed, retrying: connection reset by peer ...
summary: 7 built, 0 up to date, 4 errored, 1 blocked
```

| Call | Gives |
| --- | --- |
| `read_target(:roots)` | `[2.0, 3.0]`: `:trim` left out the failed branch |
| `read_target(:value_text)` | `"no value"`: with `:null`, consumers receive `nothing` |
| `read_target(:connection)` | `"connected"`, on the second attempt (`retries = 2`) |
| `errored_targets()` | the failures: `analysis`, `model_fit`, `roots` and its failed branch, `value`, `strict` |
| `target_traceback(:analysis)` | the failure's stack frames, from your code inward |
| `pick_errors()` | full-screen terminal picker to browse failures, debug (`d`), step (`s`), rerun (`r`), or print/log (`p`/`l`/`b`) |
| `target_workspace("roots/<id>")` | the arguments of the failed call: `(inputs = -1.0,)` |
| `rerun_target(:analysis)` | calls the target again in your session, with the same arguments and seed, to reproduce or test a fix |
| `debug_target(:analysis)` | with `using Debugger`, replays `analysis` in `debug>` (trace-guided `break_on(:error)`, or `stop = :failing_frame` to step) |

Every failed target is tried again by the next `make_targets()`. Fix the inputs
(say, `-1.0` to `1.0` and `"c"` to `"a"`) to see them recover, or remove
`error = :continue` from `strict` to see the default, which stops the build.

### Parallel builds

[`parallel_functions`](pipelines/parallel_functions/_targets.jl),
[`parallel_macros`](pipelines/parallel_macros/_targets.jl).
Start Julia with threads (`julia --project=. -t 4`).

| Call | Gives |
| --- | --- |
| `make_targets(jobs = 1, force = true)` | 8 branches of `squares` one at a time: about 4 s |
| `make_targets(jobs = 4, force = true)` | 4 at a time: about 1 s |
| `read_target(:exclusive)` | `4` after `jobs = 4`: `slots = :all` took every job, so nothing ran alongside it |
| `read_target(:noise)` | the same numbers whatever `jobs`: seeds do not depend on the order |
| `make_targets(jobs = 4, force = true, check_mutation = true)` | also checks that no target modifies its arguments |

On worker processes (each loads the current pipeline's script, so choose it first):

```julia
using Distributed
addprocs(2; exeflags = "--project=$(Base.active_project())")
use_pipeline_globally!(:parallel_macros)
make_targets(executor = DistributedExecutor(workers()), force = true)
```

### Progress

[`progress_functions`](pipelines/progress_functions/_targets.jl),
[`progress_macros`](pipelines/progress_macros/_targets.jl),
[`src/progress.jl`](src/progress.jl).
Four MCMC chains of a toy sampler, each a target of a map, report their
progress with `progress_reporter`. Run it in a terminal, with threads:

```julia
make_targets(pipeline = :progress_macros, jobs = 3)
```

Below the log, `make_targets` keeps a footer of what is running: the map's chains
under one heading with a bar for the whole map, each chain's own bar, and a
count of the targets done, running and queued:

```
⠼ draws · 3 running  ━━━━━━━━━━━━━━━─────  1/4 done   73%  ~6.9s left  4.8s
    draws_2 4.8s  ━━━━━━━━━━━━━━━━━━━━  496/500   99%  ~0.0s left  acceptance=0.536
    draws_3 4.8s  ━━━━━━━━━━━━━━──────  351/500   70%  ~2.0s left  acceptance=0.516
    draws_4 2.0s  ━━━━────────────────  112/500   22%  ~6.9s left  acceptance=0.545
5/10 targets done · 3 running · 4 queued · 4.8s
```

Chain k waits 4k ms per iteration, so the chains take about 3, 5, 7 and 9 s
and finish one after another. Each leaves the heading as it finishes, with a
`✔ draws_1 2.82s` line in the log, and its job starts the next target: the
fourth chain, then the `paused` branches, which also take different times, so
they finish one by one too. `posterior_mean` runs once the slowest chain is
done, and logs a message above the footer. `make_targets(pipeline =
:progress_macros, jobs = 3, force = true)` runs it all again.

| Call or change | Gives |
| --- | --- |
| `make_targets(jobs = 3, force = true, progress = :lines)` | plain lines instead of the footer (as outside a terminal), with a line every tenth of each chain |
| remove `progress = progress_reporter(iterations)` | nothing rebuilds: reporting is not part of a target's hash |
| `target_progress(pipeline = :progress_macros)` | the latest run's status of every target and branch |
| `poll_targets(pipeline = :progress_macros)` | in another session while a build runs: a summary every few seconds |

Samplers that report through [MCMCProgress.jl](https://github.com/JuliaBayes/MCMCProgress.jl)
can draw under their target with `backend = mcmc_progress_reporter()`.

### Storage and cues

[`storage_functions`](pipelines/storage_functions/_targets.jl),
[`storage_macros`](pipelines/storage_macros/_targets.jl).

| Call or change | Gives |
| --- | --- |
| `make_targets()`, twice | the second rebuilds only `build_time` (`cue = :always`) |
| `outdated_targets()` a minute later | `checked_at` is `:expired` (`cue = cue_age(Minute(1))`) |
| edit `expensive_total` in `src/storage.jl` | `total` is not rebuilt: `Cue(code = false)` ignores edits to the code it calls |
| change `table`'s format to `:jld2` | `table` rebuilds (`:format_changed`) |
| delete `output/storage_macros.csv` | `table_file` rebuilds |

Tables can also be stored as `:arrow`, `:parquet` or `:csv`, once Arrow.jl,
Parquet2.jl or CSV.jl is added to the environment and loaded in `_targets.jl`.

### Several pipelines

[`imports_functions`](pipelines/imports_functions/_targets.jl),
[`imports_macros`](pipelines/imports_macros/_targets.jl),
[`scripts/compare_forms.jl`](scripts/compare_forms.jl).
This project is itself several pipelines, each with its own store. `imports_*`
imports `clean` from the basics pipeline of the same form: the value is read
from that pipeline's store, never built there.

| Call or change | Gives |
| --- | --- |
| `make_targets(pipeline = :imports_macros)` before building `basics_macros` | an error: build `clean` in `basics_macros` first |
| `make_targets(pipeline = :basics_macros)`, then `make_targets(pipeline = :imports_macros)` | `clean` (imported) and `largest_two` |
| add a number to `data/numbers.txt` and build `basics_macros` | `outdated_targets(pipeline = :imports_macros)` gives `clean` as `:import_changed` |
| `include("scripts/compare_forms.jl")` | reads `summary` from both basics pipelines; the script chooses its pipeline with `use_pipeline_locally!`, which lasts only while it runs |

### Quarto reports and projects

[`quarto_functions`](pipelines/quarto_functions/_targets.jl),
[`quarto_macros`](pipelines/quarto_macros/_targets.jl),
[`quarto/reports/`](quarto/reports/),
[`quarto/site/`](quarto/site/).
Needs the `quarto` CLI on `PATH` to render (`target_manifest`, `outdated_targets`, and graph
inspection work without it). Demonstrates both Quarto target kinds side by side:

- `summary_report` (`@quarto_target`) renders `quarto/reports/chapters/summary.qmd`, which
  omits `format:`, `theme:`, and `filters:` from its own YAML front matter and inherits them
  from `quarto/reports/_quarto.yml` and `quarto/reports/chapters/_metadata.yml`, writing to
  `quarto/reports/_output/chapters/summary.html`.
- `site` (`@quarto_project`) renders the entire website in `quarto/site/` (`index.qmd`,
  `details.qmd`, and project-relative `{{< include /_partials/_caveat.qmd >}}`) into
  `quarto/site/_site/` as one target.

```julia
use_pipeline_globally!(:quarto_macros)
target_manifest()         # summary_report depends on :summary; site depends on :clean, :scaled, :summary
make_targets()            # renders both summary_report and site
read_target(:summary_report)
read_target(:site)
```

| Call or change | Gives |
| --- | --- |
| `make_targets()` a second time | nothing built |
| edit `quarto/reports/_quarto.yml`, `custom.scss`, `chapters/_metadata.yml`, or `filters/banner.lua` | `outdated_targets()` marks `summary_report` as `:file_changed` (leaving `site` up to date) |
| edit `quarto/site/filters/banner.lua` or `quarto/site/_partials/_caveat.qmd` | `outdated_targets()` marks `site` as `:file_changed` |
| drop a new `.qmd` file into `quarto/site/` (without editing `_quarto.yml`) | `outdated_targets()` marks `site` as `:command_changed` and renders it on the next build |
| edit `data/numbers.txt` | upstream targets rebuild, then both `summary_report` and `site` re-render |

### Typst documents

[`typst_functions`](pipelines/typst_functions/_targets.jl),
[`typst_macros`](pipelines/typst_macros/_targets.jl),
[`typst/`](typst/),
[`src/typst.jl`](src/typst.jl).
Needs the `typst` CLI (`>= 0.13`) on `PATH` to compile (`target_manifest`, `outdated_targets`,
and graph inspection work without it). The example stages the in-repo `typst/archer/` package
under `output/_typst_packages/` automatically; in your own project (before `@preview/archer`
is published to Typst Universe, or on an offline machine), run `install_typst_package()` once
from Julia so `#import "@local/archer:0.1.0"` works everywhere with no extra flags:

- `flowchart` (`@typst_target`) reads `exclusions_csv` (`:file`) and `summary_json` (`:json`)
  and compiles `typst/flowchart.typ` to `output/flowchart_macros.svg`.
- `report` (`@typst_target`) reads `summary_json` (`:json`), `meta_toml` (`:toml`),
  `threshold_counts` (branching `:json` target returned as an array), the `flowchart` SVG
  (chaining two Typst targets), and `notes_yaml` (`:yaml`, discovered through
  `#include "sections/caveats.typ"`), compiling to a deterministic PDF (`creation_timestamp = 0`).
- `report_size` receives only `"output/report_macros.pdf"` from `DocumentFormat`.

```julia
use_pipeline_globally!(:typst_macros)
target_manifest()         # flowchart and report dependencies discovered without running Typst
make_targets()            # compiles output/flowchart_macros.svg and output/report_macros.pdf
read_target(:flowchart)   # "output/flowchart_macros.svg"
read_target(:report)      # "output/report_macros.pdf"
read_target(:report_size)
```

| Call or change | Gives |
| --- | --- |
| `make_targets()` a second time | nothing built |
| edit a `//` comment in `typst/report.typ` | `report` rebuilds, but identical PDF bytes (`creation_timestamp = 0`) trigger early cutoff so `report_size` is skipped |
| edit `accent` in `typst/theme.typ` | both `flowchart` and `report` rebuild (`:file_changed` via `--deps`) |
| edit `typst/sections/caveats.typ` | only `report` (and `report_size`) rebuilds |
| edit `data/numbers.txt` | upstream targets, `flowchart`, `report`, and `report_size` rebuild |

## Checking every example

From the repository root:

```sh
julia --project=examples -t 4 examples/check.jl
```

builds every pipeline in a copy of this directory, checks what each example
above promises, and checks that both forms of each pipeline store the same
values. It ends with `All ... checks passed.`, or exits with status 1.

## Version check

`version_check.jl` builds both basics pipelines, then rebuilds them under other
Julia versions against the same stores (`examples/.version_check/`, or
`ARCHER_VERSION_CHECK_DIR`). Functions are hashed from their source and macro
targets from their expressions, so both are checked. With juliaup, from the
repository root:

```sh
julia +1.10 examples/version_check.jl --reset    # reference build
julia +1.11 examples/version_check.jl            # must build nothing
julia +release examples/version_check.jl         # must build nothing
```

Each run prints how each target's code was hashed: `source` hashes are stable
across Julia versions, `lowered` ones are not, so those targets may rebuild
once (reported as expected, not as a failure). A later run exits with status 1
if a source-hashed target was rebuilt.
