# Several pipelines

A project usually has one pipeline: `_targets.jl` at its root. When analyses are mostly
separate, each can be its own pipeline, with its own script and its own store, so they are
built, inspected and cleaned up independently. The [examples project](../examples/index.md)
is laid out this way, with a pipeline per example.

## Layout

```
_targets.jl                  # pipeline `default`, or pipelines/default/_targets.jl
pipelines/
  prep/_targets.jl           # pipeline `prep`
  prep/cleaning.jl           #   code that sets up prep's targets
  prep/utils/io.jl
  analysis/_targets.jl       # pipeline `analysis`
_targets/
  default/  prep/  analysis/ # one store per pipeline
data/  scripts/  reports/    # everything else
```

- **A pipeline is named after its directory** in `pipelines/`, and its script is always
  `_targets.jl` there. Only that directory counts: where its other files sit inside it, and
  what they are called, makes no difference to its name.
- **`default`** is the pipeline of the project's `_targets.jl`, or of
  `pipelines/default/_targets.jl`. Having both is an error.
- **Each pipeline has its own store**, `_targets/<name>/`.
- **`pipelines/` holds only the code that sets up pipelines.** Keep documents, data and
  analysis scripts elsewhere, such as `reports/`, `data/` and `scripts/`.

```julia
make_targets()                    # the default pipeline
make_targets(pipeline = :prep)    # pipelines/prep/_targets.jl, into _targets/prep/
pipeline_list()               # [:default, :analysis, :prep]
```

`make_targets(script = "pipelines/prep/_targets.jl")` builds the same pipeline. A script
anywhere else has no pipeline, so it needs `store` too.

## Reading and inspecting a pipeline

Every function that reads or inspects a store takes `pipeline` the same way, and without
it uses the default pipeline:

```julia
read_target(:clean; pipeline = :prep)
@load_targets pipeline = :prep clean model
outdated_targets(pipeline = :prep)
target_status(pipeline = :prep)
target_metadata(pipeline = :prep)
target_progress(pipeline = :prep)
delete_targets(names = :model, pipeline = :prep)
```

The functions that load a pipeline's script (`outdated_targets`, `target_status`, `target_list`,
`target_manifest`, `dot_graph`, `plot_graph`, `pick_targets`, `prune_targets`, `rerun_target`)
load that pipeline's. A read checks whether a value is up to date against the script of
the pipeline that built the store, so editing `prep`'s code makes
`read_target(:clean; pipeline = :prep)` warn.

## The current pipeline

Without `pipeline`, `script` or `store`, every function uses the *current* pipeline, which
is `default` unless you choose another.

[`use_pipeline_globally!`](@ref) chooses it for the session: the REPL, a notebook, or a script
run with `julia script.jl`. It lasts until the next call:

```julia
use_pipeline_globally!(:prep)
make_targets()                    # builds prep
read_target(:clean)              # from _targets/prep/
use_pipeline_globally!(:default)
```

[`use_pipeline_locally!`](@ref) chooses it for the file being run only. In a script run with
`include("scripts/figures.jl")`, the choice lasts until that `include` returns, and then
the session's choice is back, whatever it was:

```julia
# scripts/figures.jl
using Archer
use_pipeline_locally!(:analysis)
@load_targets fits summary        # from _targets/analysis/
```

- A file the script includes starts from the session's choice again, unless it calls
  `use_pipeline_locally!` too. A function the script defines, called later, uses the session's
  choice too.
- Each run of a file starts afresh: once you delete its `use_pipeline_locally!` line, the next
  run uses the session's choice.
- In a Quarto document, the choice lasts for the document.
- At the REPL, or in an editor cell, no file is being run, so it is an error: use
  `use_pipeline_globally!` there.
- `use_pipeline_locally!(:prep) do … end` chooses it for a block, anywhere.

The first that applies wins:

1. an explicit `pipeline`, `script` or `store` keyword;
2. a `use_pipeline_locally!(name) do … end` block;
3. in a document a build is rendering, that build's pipeline;
4. `use_pipeline_locally!(name)` in the file being run;
5. `use_pipeline_globally!(name)`;
6. a `targets-pipeline:` (or `targets-store:`) key in a Quarto document's front matter;
7. the `TARGETS_PIPELINE` environment variable, for example in a batch job;
8. `default`.

A pipeline's own `_targets.jl` cannot choose a pipeline: calling either function while it
loads is an error. In a document a build is rendering, naming the pipeline being built
changes nothing, and naming another is an error; read another pipeline's targets with
`read_target(name; pipeline = …)` instead.

## A pipeline's files

A pipeline's `_targets.jl` includes the files that set it up. [`include_pipeline`](@ref)
includes them by their place in the pipeline's directory:

```julia
# pipelines/prep/_targets.jl
using Archer
using MyAnalysis

include_pipeline("utils")      # every .jl file under utils/, recursively
include_pipeline()             # then every other .jl file of the pipeline

assemble_pipeline(cleaning_targets, models)
```

Files are included in a fixed order (a directory's files by name, then its subdirectories
by name), each at most once, so a later `include_pipeline()` skips what is already
included. A plain `include("cleaning.jl")` works too.

Building a pipeline warns about what does not belong:

- a file directly in `pipelines/`, or a directory there without a `_targets.jl`;
- a file in a pipeline's directory that is not Julia code;
- a Julia file in a pipeline's directory that its `_targets.jl` never includes.

Included files need not declare targets: helper functions next to the targets that use them
are fine, and changes to them rebuild the targets that call them.

## Importing a target from another pipeline

When pipelines are mostly separate but share a few targets, the pipeline that needs one
imports it, and says where from:

```julia
# _targets.jl (pipeline default)
assemble_pipeline(
    target(:clean; from = :prep),                 # prep's `clean`
    target(:model, clean -> fit(clean)),
)
```

or, with the macros, `@target name from = ...` (taking the same `from` and `check`):

```julia
@pipeline begin
    @target clean from = :prep                    # prep's `clean`
    @target model = fit(clean)
end
```

- **The value is read from the other store**, never copied: consumers receive prep's
  stored `clean`, and `read_target(:clean)` here reads it too.
- **Consumers follow it exactly**: the import takes the value hash prep recorded, so
  `model` rebuilds when prep's `clean` changes, and only then.
- **A build checks the source first**, before any target runs. `clean` must be recorded in
  prep's store, and its last build must not have failed; otherwise the build stops: "build
  it there first". With `check = :current`, it must also be up to date in prep, which loads
  prep's script.
- **A build never builds the other pipeline.** Build prep first (`make_targets(pipeline =
  :prep)`), then this one. Until prep is built, edits to its code change nothing here.
- `from` can also be the path of a store, for one outside this project:
  `target(:clean; from = "/data/shared/_targets/prep")`.
- `outdated_targets()` reports an import whose source changed as `:import_changed`, and one
  whose source is missing or failed as `:import_missing`. Graphs show it as
  `clean ← prep`.

The [several pipelines example](../examples/imports.md) imports a target, and reads two
pipelines from a script with `use_pipeline_locally!`.

## Documents

A Quarto document or project that a pipeline renders ([`quarto_target`](@ref),
[`quarto_project`](@ref)) reads that pipeline's store. It can also read another
pipeline's target, by naming the pipeline:

```julia
clean = read_target(:clean; pipeline = :prep)
@load_targets pipeline = :prep clean summary
```

Such a read is tracked like an import: the report rebuilds when `prep`'s `clean` changes
(and `prep` has been built). The pipeline must be written as a literal, `pipeline = :prep`,
for the read to be found. A document rendered by a build cannot switch its current
pipeline: `use_pipeline_locally!` naming another pipeline is an error there.

A Typst document ([`typst_target`](@ref)) reads its pipeline's store through
`@preview/archer` and can read another pipeline's target the same way, with a literal
`pipeline:` argument (either per call or bound on `archer.connect` / `.with`):

```typst
#let clean = read-target("clean", csv, pipeline: "prep")
```

As with Quarto, Archer discovers literal `pipeline: "prep"` reads statically and rebuilds
the Typst target whenever `prep`'s `clean` changes.

## Stores belong to their pipeline

A pipeline's first build records it in its store. Building that store as another pipeline,
for example by passing `store` by hand, is an error that names the pipeline it belongs to.

## Moving the directories

Two preferences, relative to the project root, move the directories (for example in
`LocalPreferences.toml`):

```toml
[Archer]
pipelines_dir = "code/pipelines"     # default: "pipelines"
stores_dir = "/scratch/me/_targets"  # default: "_targets"
```
