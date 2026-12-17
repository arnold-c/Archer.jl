# Changelog

All notable changes to Archer.jl are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Archer is in beta: until 1.0, a release that breaks existing code or
stores bumps the minor version.

## [0.3.1] - 2026-12-16

### Added

- **Typst document targets (`typst_target` / `@typst_target`),
  `install_typst_package`, and `@preview/archer` Typst package (`typst/archer/`)**
  ([#15](https://github.com/arnold-c/Archer.jl/issues/15)):
  compile `.typ` documents with the `typst` CLI (accepting an executable path or
  `Cmd` such as `Typst_jll.typst()`), install the bundled `@local/archer` Typst
  package into Typst's local package directory with `install_typst_package()`,
  statically discover upstream targets and
  cross-pipeline `pipeline: "..."` imports from `read-target` / `target-path`
  calls across recursive local `#include`/`#import` files without running Typst,
  track compile-time assets automatically via `typst compile --deps`, support
  multi-page `{p}`/`{0p}` templates with stale-page cleanup and optional
  `--creation-timestamp` for deterministic PDFs, and return arrays for branching
  and multi-file targets with informative errors for incompatible formats or
  mismatched readers.
- **Separate document input/output tracking (`DocumentFormat`, `DocumentOutputs`)**:
  new `format = :document` external format (used by `typst_target` and ready for
  future document targets) storing tracked source/asset files in `input_files`
  separately from produced output `files`, so `read_target` returns only outputs
  and early cutoff triggers when source edits produce identical output bytes.
- **Structured text storage formats (`JSONFormat` / `ArcherJSONExt`, `TOMLFormat`,
  `YAMLFormat`)**: deterministic key-sorted `:json` (via `using JSON`), `:toml`,
  and `:yaml` storage formats suitable for Julia–Typst interchange and caching.
- **Quarto project targets (`quarto_project` / `@quarto_project`)**: render an
  entire Quarto project directory (`_quarto.yml` websites, books, manuscripts,
  and coupled `default` projects) as a single target, discovering renderable
  `.qmd` files via `book.chapters`/`book.appendices` or `project.render` globs
  and exclusions, unioning upstream target dependencies and cross-pipeline
  imports across all documents, tracking `output-dir` (or per-document outputs)
  and configs/filters/assets, and automatically rebuilding when new `.qmd` or
  config files are added.
- **Runnable Quarto example (`examples/quarto/`, `quarto_macros` /
  `quarto_functions`)**: demonstrates both a `_quarto.yml`-backed single
  `quarto_target` (with `_metadata.yml`, custom `.scss` theme, `output-dir`,
  and standalone Lua filter) and a `quarto_project` website.

### Fixed

- **`quarto_target` now respects `_quarto.yml`, `_quarto-<profile>.yml`, and
  `_metadata.yml`** ([#15](https://github.com/arnold-c/Archer.jl/issues/15)):
  single-document targets inside a Quarto project inherit `format:`,
  `output-dir`, and `output-ext`, resolve project-relative `{{< include /... >}}`
  paths, track config YAML files, standalone Lua `filters:`, and local YAML
  assets (`.scss`, `css`, `bibliography`, `csl`, templates, `include-*`,
  `pre-render`/`post-render`) by content hash, and override `execute.freeze`
  during builds so upstream target updates are never masked by frozen output.
- **Reliable `targets-store` / `targets-rendering` propagation to Quarto's
  `julia` engine**: pass store metadata via a temporary `--metadata-file` (both
  top-level and under `julia:`) so `QuartoNotebookWorker.notebook_options()`
  always receives the active build's store across all Quarto and
  `QuartoNotebookRunner.jl` versions.

## [0.3.0] - 2026-12-11

Drops the R-style `tar_` prefix in favour of descriptive names that avoid
clashes with `Base` and common Julia packages, and adds interactive error
inspection, `Debugger.jl`-backed target debugging, and optional build
notifications. See [Upgrading from v0.2.0](#upgrading-from-v020).

### Breaking

- **`Pipeline` is no longer exported.** It remains the type `Archer.Pipeline`
  (marked `public` on Julia 1.11+) so `using Archer, MLJ` does not clash with
  `MLJ.Pipeline`. Because the type's name did not change, it cannot carry a
  deprecation alias; code that names the type must write `Archer.Pipeline`
  from 0.3.
- **Qualified block keywords inside `@pipeline`/`@targets` now error
  explicitly.** Writing `Archer.@target`, `Archer.@map_targets`,
  `Archer.@replicate_targets` or `Archer.@quarto_target` (or their deprecated
  short forms) inside a block tells you to use the unqualified keyword instead
  of falling through to the outside-of-block stub error.

### Added

- **Interactive error picker (`pick_errors`)**: full-screen alternate-buffer
  TUI (plus optional `:horizontal` / `:vertical` split layouts) for browsing
  failed targets and color-coded stacktraces with vim-style scrolling, status
  bar key badges, inline actions to debug (`d`), step-debug (`s`), or rerun
  (`r`), and exit actions to print (`p`), write plain output to `error_log`
  (`l`, defaulting to `.targets.log`), or both (`b`). Integrates with
  `make_targets` via `error_viewer` and `LocalPreferences.toml`
  (`error_viewer`, `error_viewer_layout`, `error_viewer_split`,
  `error_viewer_on_exit`, `error_log`).
- **Interactive target debugging (`debug_target` and `ArcherDebuggerExt`)**:
  replays a failed target's saved workspace under `Debugger.jl` with
  trace-guided compilation planning (`debugger_compile` preference:
  `:trace_guided` default, `:user_only`, `:all_interpreted`, `:all_compiled`)
  and configurable stop modes (`stop = :error | :failing_frame | :entry`).
  Standalone debug macros (`@infiltrate`, `@exfiltrate`, `@bp`) are also
  stripped from code hashing and dependency walking by default
  (`hash_debug_macros = false`), so adding or removing breakpoints does not
  trigger rebuilds.
- **`TargetError` with target stacktraces**: exported exception wrapping
  build-stopping target and branch failures with the target key, underlying
  exception, and color-coded user stacktrace
  ([arnold-c/Archer.jl#14](https://github.com/arnold-c/Archer.jl/issues/14)).
- **Optional terminal notifications on build completion**: added `notify`
  (`false`/`"off"`, `true`/`"auto"`, `"osc9"`, `"osc777"`, `"osc99"`, `"bell"`)
  and `notify_min_seconds` preferences, plus a `notify` keyword on
  `make_targets`, with terminal protocol auto-detection and tmux/screen
  passthrough support.
- **Storage, display, format, and executor extensibility**: unified stores and
  caches on content-addressed blob storage (`AbstractBlobStore` /
  `LocalBlobStore`, `AbstractMetaStore` / `TomlMetaStore`), added polymorphic
  `ExternalFormat` and unified `Cue` types, decoupled `BuildDisplay` /
  `ProgressReporter` / `BuildEvent`, formalized the `Executor` protocol with
  lazy branch argument loading, and added `canonical_key`, streaming SHA-256,
  and codedeps ignore hooks.
- **CI coverage reporting**: added `julia-actions/julia-processcoverage` and
  `codecov/codecov-action` steps to CI, and added a Codecov badge to
  `README.md`.

### Changed

- **Renamed API functions, macros and cache types.** The old names remain
  available as deprecated aliases through 0.3.x (and are still recognised by
  the Quarto dependency scanner, the progress-call hash filter, and
  `@pipeline`/`@targets` blocks) and will be removed in 0.4.0. Function, macro
  and block-keyword aliases emit a deprecation warning by default (deduplicated
  per call site, even without `--depwarn=yes`); the `Cache`/`LocalCache` type
  binding aliases warn under `--depwarn=yes`.

| 0.2 | 0.3 |
| --- | --- |
| `tar_pipeline` | `assemble_pipeline` |
| `Pipeline` (exported) | `Archer.Pipeline` (`public`, not exported) |
| `tar_map` | `map_targets` |
| `@map` | `@map_targets` |
| `tar_combine` | `combine_targets` |
| `tar_read` | `read_target` |
| `@tar_load` | `@load_targets` |
| `tar_dot` | `dot_graph` |
| `tar_visnetwork` | `plot_graph` |
| `tar_meta` | `target_metadata` |
| `tar_status` | `target_status` |
| `tar_list` | `target_list` |
| `tar_rep` | `replicate_targets` |
| `@rep` | `@replicate_targets` |
| `tar_map_rep` | `map_replicate_targets` |
| `tar_quarto` | `quarto_target` |
| `@quarto` | `@quarto_target` |
| `tar_seed` | `target_seed` |
| `tar_destroy` | `destroy_target_store` |
| `tar_make` | `make_targets` |
| `tar_outdated` | `outdated_targets` |
| `tar_invalidate` | `invalidate_targets` |
| `tar_delete` | `delete_targets` |
| `tar_prune` | `prune_targets` |
| `tar_restore` | `restore_targets` |
| `tar_rerun` | `rerun_target` |
| `tar_errored` | `errored_targets` |
| `tar_traceback` | `target_traceback` |
| `tar_workspace` | `target_workspace` |
| `@tar_workspace` | `@target_workspace` |
| `tar_progress` | `target_progress` |
| `tar_poll` | `poll_targets` |
| `tar_slots` | `target_slots` |
| `tar_picker` | `pick_targets` |
| `tar_manifest` | `target_manifest` |
| `tar_pipelines` | `pipeline_list` |
| `tar_use_globally!` | `use_pipeline_globally!` |
| `tar_use_locally!` | `use_pipeline_locally!` |
| `tar_cache_info` | `target_cache_info` |
| `tar_cache_prune` | `prune_target_cache` |
| `tar_cache_clear` | `clear_target_cache` |
| `tar_reporter` | `progress_reporter` |
| `tar_mcmc_reporter` | `mcmc_progress_reporter` |
| `Cache` | `TargetCache` |
| `LocalCache` | `LocalTargetCache` |

- **Migration rebuilds.** Updating declaration calls (`tar_pipeline` →
  `assemble_pipeline`, `tar_map` → `map_targets`, `tar_combine` →
  `combine_targets`, `tar_rep` → `replicate_targets`, `@map` → `@map_targets`,
  `@rep` → `@replicate_targets`, `@quarto` → `@quarto_target`) and progress
  reporters (`tar_reporter` → `progress_reporter`, `tar_mcmc_reporter` →
  `mcmc_progress_reporter`) does not rebuild any targets. Updating calls
  inside target code (`tar_seed()` → `target_seed()`, `tar_slots()` →
  `target_slots()`, or `tar_read`/`@tar_load` inside a Quarto document)
  changes those targets' hashes and rebuilds them once; early cutoff still
  skips downstream targets whose inputs are unchanged.
- **Store-only staleness checks by default in `read_target`**: reads check
  staleness against the store metadata by default without re-evaluating the
  pipeline script.
- **Concise README & updated error/debugging docs**: trimmed `README.md` down
  to the package overview, a short example, and links to the full
  documentation (removing a dead link to `multiple-pipelines.md`), expanded the
  `errors` example pipeline and guides for `TargetError`, `pick_errors`, and
  `debug_target`, and added an `errors-picker` terminal recording.

### Fixed

- Build-stopping target and branch failures now throw `TargetError` carrying
  the offending target's trimmed user stacktrace instead of showing only
  Archer's internal scheduler frames
  ([arnold-c/Archer.jl#14](https://github.com/arnold-c/Archer.jl/issues/14)).
- Stabilized live-footer MCMC progress tests in `src/mcmc.jl` by polling with
  `timedwait` instead of using a fixed sleep, resolving macOS CI races.
- Resolved Julia LTS (`@test_logs` with `ScopedValues`) and nightly
  (`JuliaLowering` `@kwdef` and keyword-body source lookup) CI test failures,
  narrowed `Symbol(val)::Symbol` in `notify_preference()` for JET
  compatibility, and isolated preference test directories on Windows.
- Fixed hashing, codedeps, concurrency, pattern associativity, JET static
  check, and store/distributed edge cases.

### Upgrading from v0.2.0

1. If any code references the `Pipeline` type by name, change `Pipeline` to
   `Archer.Pipeline`.
2. If any `@pipeline`/`@targets` block writes `Archer.@target` (or
   `Archer.@map`, `Archer.@rep`, `Archer.@quarto`), drop the `Archer.` prefix.
3. Rename `tar_*` functions, macros, block keywords and `Cache`/`LocalCache`
   types using the table above (existing code continues to run with warnings
   until v0.4.0).
4. Expect only targets whose own code or Quarto document was edited (such as
   `tar_seed()` → `target_seed()`, `tar_slots()` → `target_slots()`, or
   `tar_read`/`@tar_load` in `.qmd` files) to rebuild once.

## [0.2.0] - 2026-12-08

The first release as Archer.jl, and the first since v0.1.4. It contains
breaking changes; see [Upgrading from v0.1.4](#upgrading-from-v014).

### Breaking

- **Renamed from Targets.jl to Archer.jl**, since `Targets` is already
  taken in the General registry. The module, the Project.toml name, the
  extension modules (`ArcherArrowExt`, ...), the `LocalPreferences.toml`
  section (`[Archer]`), error messages and docs now say Archer. Kept as
  they were: the `tar_*` functions and macros, `_targets.jl`, the
  `_targets/` directory, the `TARGETS_*` environment variables, and the
  package UUID.
- **One store per pipeline.** The default store moves from `_targets/`
  to `_targets/default/`; `_targets/` is no longer itself a store.
  Existing stores must be moved by hand.
- **The `store` preference is replaced by `stores_dir`**, the directory
  that holds every pipeline's store.
- **One build per store.** `tar_make` holds a lock on its store for the
  whole build, and `tar_delete`, `tar_invalidate`, `tar_prune` and
  `tar_destroy` hold it while they run. A second one fails at once with
  `StoreLocked`. Reads (`tar_read`, `tar_progress`, `tar_poll`) need no
  lock.
- **A store belongs to the pipeline that first built it**; building it
  as another pipeline throws `StoreOwned`.
- **Executor interface:** custom executors now receive the place a job
  runs, `submit!(exec, job, slots, place)`, and can provide
  `slot_pool(exec)` and `lost_workers(exec)`.
- **One-off rebuilds.** Stores record type names with the `Archer.`
  prefix instead of `Targets.`, and code that only shows progress is no
  longer hashed, so some targets rebuild once after upgrading.
- **`tar_read` and `@tar_load` check outdatedness against the script
  recorded in the store**, not against the project's `_targets.jl`.

### Added

- **Several pipelines in one project**: each directory of `pipelines/`
  with a `_targets.jl` is a pipeline with its own store. Every read and
  inspection function takes `pipeline = :name`; `tar_make` builds one
  pipeline. New: `tar_pipelines`, `include_pipeline`,
  `tar_use_globally!`, `tar_use_locally!`, the `TARGETS_PIPELINE`
  environment variable, the `targets-pipeline:` front matter for
  documents, and the `pipelines_dir` preference.
- **Imports between pipelines**: `target(:clean; from = :prep)` (or
  `@target clean from = :prep`) uses another pipeline's target, and
  rebuilds consumers exactly when it changes there. Quarto documents
  that read other pipelines' targets are tracked too.
- **Historical cache** (opt-in): `cache = true` keeps earlier results so
  reverting an edit restores them instead of rebuilding. Adds
  `tar_restore`, `tar_cache_info`, `tar_cache_prune`,
  `tar_cache_clear`, `on_cache` for `tar_read`, `:cached` in
  `tar_outdated`, and the `cache`, `cache_dir`, `cache_keep_last` and
  `on_cache` preferences.
- **Progress in the live footer**: `progress = tar_reporter(n)` shows a
  target's own progress (bar, count, time left, diagnostics); without a
  footer it logs through the build's display and log file.
- **MCMCProgress.jl integration** (`ArcherMCMCProgressExt`):
  `tar_mcmc_reporter()` draws MCMCProgress runs under their target in
  the footer, configured with the `mcmc_reporter` and
  `mcmc_reporter_footer` preferences.
- **Grouped maps in the footer**: running targets of one `@map` or
  `tar_map` expansion are shown under a heading with a progress bar,
  counts and time elapsed and left.
- **Progress code is not hashed**: `tar_reporter`, MCMCProgress
  backends, and the ProgressMeter and ProgressLogging macros can be
  added or changed without rebuilding. The `display_only` preference
  names more such functions and macros.
- Examples: one pipeline per feature under `examples/pipelines/`, in
  function and macro form, with an Examples section in the docs.
- Docs: guides for several pipelines and the historical cache, a
  live-reload docs server (`just docs`), and terminal recordings of the
  MCMC examples.

### Fixed

- The live footer clears only its own lines, so progress bars drawn by
  targets no longer flicker
  ([arnold-c/Archer.jl#8](https://github.com/arnold-c/Archer.jl/issues/8)).
- A target in a Julia-version-bound format (such as `:jls`) whose record
  was invalidated is rebuilt instead of failing `tar_make` and
  `tar_outdated`
  ([arnold-c/Archer.jl#7](https://github.com/arnold-c/Archer.jl/issues/7)).
- A job needing several slots is no longer placed on a worker that lacks
  them, and a lost worker's slots leave the build.
- Only jobs on a dead worker fail; a job sent to a worker that died
  before starting it runs elsewhere. With no worker left, the build
  stops with `NoWorkersLeft`.
- An object changed outside Archer is detected (`:object_changed`), and
  a copied or restored store is not rehashed on every build.
- An interrupt while writing an object in a new format no longer leaves
  a store that `tar_read` cannot read.
- Ctrl-C during a job run in the main task stops the build instead of
  being recorded as the target's error.

### Upgrading from v0.1.4

1. Replace `using Targets` with `using Archer`, and `[Targets]` with
   `[Archer]` in `LocalPreferences.toml`.
2. Move the contents of `_targets/` into `_targets/default/`.
3. Replace a `store` preference with `stores_dir`, pointing at the
   directory that should hold `default/`.
4. Expect some targets to rebuild once.

## [0.1.4] and earlier

Released as Targets.jl.
