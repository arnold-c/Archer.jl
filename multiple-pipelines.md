# Design: several pipelines in one project

Dec 1, 2026 · @CA · agreed design, implemented in the revisions listed at the end

## Summary

A project can hold several pipelines. Each has a name, its own script and its own store,
and one of them is the *current* pipeline that every function uses unless told otherwise.
A pipeline can read targets of another, explicitly, through an import. Nothing is shared
by accident: a store belongs to one pipeline, and a second pipeline building it is an
error.

A project with one `_targets.jl` keeps working as before, except that its store moves from
`_targets/` to `_targets/default/`.

## Layout

```
_targets.jl                  # a project with one pipeline needs nothing else
pipelines/                   # or several, one directory each (`pipelines_dir` preference)
  default/_targets.jl        # pipeline `default`
  prep/_targets.jl           # pipeline `prep`
  prep/cleaning.jl           #   code that sets up prep's targets, included by prep/_targets.jl
  prep/utils/io.jl
_targets/                    # stores, one per pipeline (`stores_dir` preference)
  default/                   #   store.toml, objects/, meta/, log/, lock/
  prep/
scripts/  data/  reports/    # everything else: documents, data, analysis scripts
```

- **A pipeline's name is the name of its directory** in `pipelines/`, and its script is
  always `_targets.jl` there. Directories nest one level only: `pipelines/<name>/`.
  Anything deeper belongs to that pipeline. Where a pipeline's files sit inside its
  directory is not part of its name.
- **`default`** is the pipeline of `<root>/_targets.jl`, or of `pipelines/default/_targets.jl`.
  Having both is an error.
- **`pipelines/` holds only code that sets up pipelines.** Documents, data and analysis
  scripts belong elsewhere (`reports/`, `data/`, `scripts/`). Building a pipeline warns about:
  - a file directly in `pipelines/`, or a directory there without a `_targets.jl`;
  - a file in a pipeline's directory that is not Julia code;
  - a `.jl` file in a pipeline's directory that its `_targets.jl` never includes, directly
    or through other files (Targets supplies the `include` of pipeline scripts, so it knows
    exactly which files a load included).
  An included file need not define targets: helpers next to the targets that use them are
  fine, and code tracking covers them.
- **Stores** live in `_targets/<name>/`, one per pipeline. `_targets/` itself is not a
  store. The `pipelines_dir` and `stores_dir` preferences (relative to the project root,
  e.g. in `LocalPreferences.toml`) move the two directories; `stores_dir` replaces the old
  `store` preference.
- **Existing stores** at `_targets/` move to `_targets/default/` by hand
  (`mkdir _targets/default && mv _targets/{objects,meta,log,store.toml} _targets/default/`).
  Nothing in the code handles the old layout.

## Resolving a pipeline

| Given | Script | Store |
| --- | --- | --- |
| `pipeline = :prep` | `pipelines/prep/_targets.jl` (an error if missing, listing the pipelines) | `_targets/prep/` |
| `pipeline = :default` | `pipelines/default/_targets.jl`, else `<root>/_targets.jl` | `_targets/default/` |
| `script = path` | that file | its pipeline's store, if the file is one of the above; otherwise `store` must be given |
| `store = path` | — | that store |
| nothing | the current pipeline's (below) | the current pipeline's |

An explicit `store` always wins, and a `Pipeline` value passed to `tar_make(p)` has no name,
so it uses the current pipeline's store unless given one.

**Ownership.** On a pipeline's first build its store records the pipeline's name and script
in `store.toml`. A build by another pipeline then fails: "the store at … belongs to
pipeline `prep`". This catches a store passed by hand to the wrong pipeline. Reads use the
recorded script for their outdated check, so `tar_read(:x; pipeline = :prep)` checks
against prep's code.

## `include_pipeline`

Available in pipeline scripts (and the files they include), for the files of the pipeline
being loaded, relative to its directory:

```julia
include_pipeline()                    # every .jl file in the pipeline's directory, recursively
include_pipeline("utils")             # every .jl file under utils/
include_pipeline("utils", "io.jl")    # one file
```

Files are included in a fixed order (a directory's files by name, then its subdirectories
by name), each at most once per load, so `include_pipeline("utils")` followed by
`include_pipeline()` includes the rest. The script itself is never included again. Called
outside the loading of a pipeline script, it is an error.

## The current pipeline

Every function that takes `pipeline`, `script` or `store` uses the current pipeline when
given none. The first that applies, strongest first:

1. an explicit `pipeline`, `script` or `store` keyword;
2. a block: `tar_use_locally!(:prep) do … end`;
3. the document's own pipeline, in a Quarto document a build is rendering;
4. `tar_use_locally!(:prep)` in the file being run (below);
5. `tar_use_globally!(:prep)`;
6. a `targets-pipeline:` (or `targets-store:`) key in a Quarto document's front matter;
7. the `TARGETS_PIPELINE` environment variable (useful in batch jobs);
8. `default`.

**`tar_use_globally!(name)`** switches the session: the REPL, a notebook, a script run with
`julia analysis.jl`. It lasts until the next call.

**`tar_use_locally!(name)`** switches only the file being run:

| Called in | Lasts |
| --- | --- |
| a file run with `include("analysis.jl")` (or `julia analysis.jl`) | until that `include` returns; then the earlier choice is back, whatever it was. A file it includes starts from the session's choice again, and a function defined in the file but called later uses the session's choice. |
| a Quarto document | the document (each notebook runs in its own process) |
| a Quarto document a build is rendering | no change if `name` is the document's pipeline; otherwise an error (see "Documents") |
| the REPL, or an editor cell | an error: "use tar_use_globally! at the REPL" |

The block form, `tar_use_locally!(name) do … end`, works anywhere and always ends with its
block. Both functions are errors while a pipeline script is loading: a pipeline does not
choose its store.

Why two functions: one that guessed its scope from where it is called would behave
differently in the same code moved between a script and the REPL. Two names make the scope
visible where it is set, and calling the wrong one an error.

How the file scope works: `include` records the file it is running and restores the previous
one when it returns. `tar_use_locally!` records the choice against that file, and the
lookup uses it only while that file is the one running.

## Imports

A pipeline reads another pipeline's target through a target of its own:

```julia
target(:clean; from = :prep)                     # another pipeline in this project
target(:clean; from = "/data/shared/_targets/prep")  # any store
```

- **Value**: read from the other store, as `tar_read` would; nothing is copied.
- **Hash**: the import's value hash is the one in the other store's record, so its consumers
  rebuild exactly when the target changes there.
- **Status check**, before the build uses it: the target must be recorded there and not
  errored (`check = :recorded`, the default, cheap). With `check = :current` it must also be
  up to date in its own pipeline, which loads that pipeline's script (recorded in its
  store). Either failing stops the build: "`clean` is outdated in pipeline `prep`; build it
  first".
- **Never a build of the other pipeline**, which would need its store's lock.
- **The graph** shows imports as such, with the pipeline they come from.

## Documents

A Quarto document reads the store of the pipeline rendering it. Inside such a document:

- `tar_use_locally!` naming another pipeline is an error; naming its own is a no-op.
- A single read from another pipeline, `tar_read(:x; pipeline = :other)`, is allowed, and is
  tracked as an import: the report rebuilds when `other`'s `x` changes.

A document rendered by hand chooses its pipeline in its front matter:

```yaml
targets-pipeline: prep
```

## Revisions

1. "pipelines: one directory and one store per pipeline": the layout, resolving names,
   scripts and stores, ownership, `include_pipeline`, and the warnings.
2. "pipelines: take pipeline in every read and inspection".
3. "pipelines: choose the current pipeline with tar_use_globally! and _locally!".
4. "imports: read a target from another pipeline's store".
5. "imports: track a document's reads of other pipelines".

Each revision updates the user documentation it affects. User documentation:
[Several pipelines](docs/src/guide/multiple_pipelines.md).
