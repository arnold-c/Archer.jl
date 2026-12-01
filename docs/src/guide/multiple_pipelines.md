# Several pipelines

A project usually has one pipeline: `_targets.jl` at its root. When analyses are mostly
separate, each can be its own pipeline, with its own script and its own store, so they are
built, inspected and cleaned up independently.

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
tar_make()                    # the default pipeline
tar_make(pipeline = :prep)    # pipelines/prep/_targets.jl, into _targets/prep/
tar_pipelines()               # [:default, :analysis, :prep]
```

`tar_make(script = "pipelines/prep/_targets.jl")` builds the same pipeline. A script
anywhere else has no pipeline, so it needs `store` too.

## Reading and inspecting a pipeline

Every function that reads or inspects a store takes `pipeline` the same way, and without
it uses the default pipeline:

```julia
tar_read(:clean; pipeline = :prep)
@tar_load pipeline = :prep clean model
tar_outdated(pipeline = :prep)
tar_status(pipeline = :prep)
tar_meta(pipeline = :prep)
tar_progress(pipeline = :prep)
tar_delete(names = :model, pipeline = :prep)
```

The functions that load a pipeline's script (`tar_outdated`, `tar_status`, `tar_list`,
`tar_manifest`, `tar_dot`, `tar_visnetwork`, `tar_picker`, `tar_prune`, `tar_rerun`)
load that pipeline's. A read checks whether a value is up to date against the script of
the pipeline that built the store, so editing `prep`'s code makes
`tar_read(:clean; pipeline = :prep)` warn.

## A pipeline's files

A pipeline's `_targets.jl` includes the files that set it up. [`include_pipeline`](@ref)
includes them by their place in the pipeline's directory:

```julia
# pipelines/prep/_targets.jl
using Targets
using MyAnalysis

include_pipeline("utils")      # every .jl file under utils/, recursively
include_pipeline()             # then every other .jl file of the pipeline

tar_pipeline(cleaning_targets, models)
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

## Stores belong to their pipeline

A pipeline's first build records it in its store. Building that store as another pipeline,
for example by passing `store` by hand, is an error that names the pipeline it belongs to.

## Moving the directories

Two preferences, relative to the project root, move the directories (for example in
`LocalPreferences.toml`):

```toml
[Targets]
pipelines_dir = "code/pipelines"     # default: "pipelines"
stores_dir = "/scratch/me/_targets"  # default: "_targets"
```
