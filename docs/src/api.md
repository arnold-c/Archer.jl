# API reference

```@meta
CurrentModule = Archer
```

## Declaring targets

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
ArrowFormat
ParquetFormat
CSVFormat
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
JobResult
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
errored_targets
target_traceback
target_workspace
@target_workspace
rerun_target
```

## Progress

```@docs
target_progress
poll_targets
progress_reporter
mcmc_progress_reporter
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
