# API reference

```@meta
CurrentModule = Archer
```

## Declaring targets

Note that `Archer.Pipeline` is `public` (on Julia 1.11+) rather than exported,
so it does not clash with packages such as MLJ.

```@docs
target
Target
assemble_pipeline
Pipeline
@pipeline
@targets
@target
Fragment
quarto_target
@quarto_target
quarto_project
@quarto_project
typst_target
@typst_target
install_typst_package
```

## Static branching and replication

```@docs
map_targets
@map_targets
combine_targets
replicate_targets
map_replicate_targets
@replicate_targets
```

## Dynamic branching patterns

```@docs
Pattern
Map
Cross
Head
Slice
Sample
```

## Cues

```@docs
CueRule
Cue
cue_age
cue_force
```

## Storage formats

```@docs
StorageFormat
ExternalFormat
FileFormat
URLFormat
DocumentFormat
DocumentOutputs
ArrowFormat
ParquetFormat
CSVFormat
JSONFormat
TOMLFormat
YAMLFormat
```

## Storage backends

```@docs
AbstractBlobStore
LocalBlobStore
AbstractMetaStore
TomlMetaStore
```

## Several pipelines

```@docs
pipeline_list
include_pipeline
use_pipeline_globally!
use_pipeline_locally!
```

## Building

```@docs
make_targets
BuildSummary
outdated_targets
Executor
TaskExecutor
DistributedExecutor
BuildInfo
SlotPool
SharedSlots
WorkerSlots
Job
JobResult
WorkerLost
Unloaded
target_slots
target_seed
```

## Reading and managing the store

```@docs
read_target
@load_targets
target_metadata
target_manifest
invalidate_targets
delete_targets
prune_targets
destroy_target_store
```

## Historical cache

```@docs
TargetCache
LocalTargetCache
restore_targets
RestoreSummary
prune_target_cache
target_cache_info
clear_target_cache
```

## Failures

```@docs
TargetError
errored_targets
target_traceback
pick_errors
target_workspace
@target_workspace
rerun_target
debug_target
```

## Progress and display

```@docs
target_progress
poll_targets
progress_reporter
mcmc_progress_reporter
BuildDisplay
PlainDisplay
LiveDisplay
ProgressReporter
BuildEvent
```

## Viewing the pipeline

```@docs
target_list
TargetList
target_status
TargetStatus
dot_graph
DotGraph
plot_graph
pick_targets
```

## Deprecated 0.2 names

In v0.3.0, the R-style `tar_` prefix was replaced with descriptive names.
The 0.2 names remain available as deprecated aliases through v0.3.x — emitting
a deprecation warning on first call (even without `--depwarn=yes`) — and will
be removed in v0.4.0. The Quarto dependency scanner, progress-call hash filter,
and `@pipeline`/`@targets` blocks also accept both the old and new names during
v0.3.x.

`Pipeline` cannot carry a deprecated export alias because its name did not
change; write `Archer.Pipeline` wherever you name the type.

| 0.2 (deprecated) | 0.3 |
| --- | --- |
| `tar_pipeline` | [`assemble_pipeline`](@ref) |
| `Pipeline` (exported) | `Archer.Pipeline` (`public`, not exported) |
| `tar_map` | [`map_targets`](@ref) |
| `@map` | [`@map_targets`](@ref) |
| `tar_combine` | [`combine_targets`](@ref) |
| `tar_read` | [`read_target`](@ref) |
| `@tar_load` | [`@load_targets`](@ref) |
| `tar_dot` | [`dot_graph`](@ref) |
| `tar_visnetwork` | [`plot_graph`](@ref) |
| `tar_meta` | [`target_metadata`](@ref) |
| `tar_status` | [`target_status`](@ref) |
| `tar_list` | [`target_list`](@ref) |
| `tar_rep` | [`replicate_targets`](@ref) |
| `@rep` | [`@replicate_targets`](@ref) |
| `tar_map_rep` | [`map_replicate_targets`](@ref) |
| `tar_quarto` | [`quarto_target`](@ref) |
| `@quarto` | [`@quarto_target`](@ref) |
| `tar_seed` | [`target_seed`](@ref) |
| `tar_destroy` | [`destroy_target_store`](@ref) |
| `tar_make` | [`make_targets`](@ref) |
| `tar_outdated` | [`outdated_targets`](@ref) |
| `tar_invalidate` | [`invalidate_targets`](@ref) |
| `tar_delete` | [`delete_targets`](@ref) |
| `tar_prune` | [`prune_targets`](@ref) |
| `tar_restore` | [`restore_targets`](@ref) |
| `tar_rerun` | [`rerun_target`](@ref) |
| `tar_errored` | [`errored_targets`](@ref) |
| `tar_traceback` | [`target_traceback`](@ref) |
| `tar_workspace` | [`target_workspace`](@ref) |
| `@tar_workspace` | [`@target_workspace`](@ref) |
| `tar_progress` | [`target_progress`](@ref) |
| `tar_poll` | [`poll_targets`](@ref) |
| `tar_slots` | [`target_slots`](@ref) |
| `tar_picker` | [`pick_targets`](@ref) |
| `tar_manifest` | [`target_manifest`](@ref) |
| `tar_pipelines` | [`pipeline_list`](@ref) |
| `tar_use_globally!` | [`use_pipeline_globally!`](@ref) |
| `tar_use_locally!` | [`use_pipeline_locally!`](@ref) |
| `tar_cache_info` | [`target_cache_info`](@ref) |
| `tar_cache_prune` | [`prune_target_cache`](@ref) |
| `tar_cache_clear` | [`clear_target_cache`](@ref) |
| `tar_reporter` | [`progress_reporter`](@ref) |
| `tar_mcmc_reporter` | [`mcmc_progress_reporter`](@ref) |
| `Cache` | [`TargetCache`](@ref) |
| `LocalCache` | [`LocalTargetCache`](@ref) |
