# Changelog

All notable changes to Archer.jl are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Archer is in beta: until 1.0, a release that breaks existing code or
stores bumps the minor version.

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
