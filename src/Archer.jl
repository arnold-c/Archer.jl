module Archer

using CodeTracking: CodeTracking
using Dates: Dates
using Downloads: Downloads
using ExpressionExplorer: ExpressionExplorer
using FileWatching: FileWatching
using Graphs:
    SimpleDiGraph,
    add_edge!,
    induced_subgraph,
    inneighbors,
    nv,
    outneighbors,
    weakly_connected_components
using JLD2: JLD2
using Logging: Logging
using JuliaSyntax:
    JuliaSyntax,
    SyntaxNode,
    @K_str,
    children,
    kind,
    last_byte,
    source_location
using Preferences: Preferences
using Random: Random
# before Julia 1.11, scoped values ride on the logger: swap loggers with
# `ScopedValues.with_logger`, never `Logging.with_logger`, or they are lost
using ScopedValues: ScopedValues, ScopedValue, with
using SHA: SHA
using Serialization: Serialization
using StyledStrings: @styled_str
using TOML: TOML
using TestItems: @testitem, @testmodule
using YAML: YAML

include("testing.jl")
include("preferences.jl")

include("formats.jl")
export StorageFormat,
    ArrowFormat,
    ParquetFormat,
    CSVFormat,
    JSONFormat,
    TOMLFormat,
    YAMLFormat,
    ExternalFormat,
    FileFormat,
    URLFormat,
    DocumentFormat
export DocumentOutputs

include("cues.jl")
export CueRule, Cue, cue_age, cue_force

include("patterns.jl")
export Pattern, Map, Cross, Head, Slice, Sample

include("target.jl")
export Target, target

include("pipeline.jl")
export assemble_pipeline
# `Pipeline` is public (not exported) to avoid clashing with MLJ.Pipeline.
# `Expr(:public, ...)` avoids a parse error on Julia 1.10.
VERSION >= v"1.11.0-DEV.469" && eval(Expr(:public, :Pipeline))

include("declarations.jl")

include("static.jl")
export map_targets, combine_targets

include("canonical.jl")

include("source.jl")

include("hashing.jl")

include("seeds.jl")
export target_seed

include("storage.jl")
export AbstractBlobStore, LocalBlobStore, AbstractMetaStore, TomlMetaStore

include("store.jl")
export target_metadata

include("lock.jl")

include("pipelines.jl")
export pipeline_list, include_pipeline, use_pipeline_globally!, use_pipeline_locally!

include("codedeps.jl")

include("manifest.jl")

include("files.jl")

include("urls.jl")

include("cache.jl")
export TargetCache,
    LocalTargetCache,
    RestoreSummary,
    restore_targets,
    prune_target_cache,
    target_cache_info,
    clear_target_cache

include("outdated.jl")

include("scheduler.jl")

include("jobs.jl")

include("slots.jl")

include("executors.jl")
export Executor,
    TaskExecutor,
    DistributedExecutor,
    BuildInfo,
    SlotPool,
    SharedSlots,
    WorkerSlots,
    Job,
    JobResult,
    WorkerLost,
    Unloaded

include("display.jl")
export BuildDisplay, PlainDisplay, LiveDisplay, ProgressReporter, BuildEvent

include("reporter.jl")
export progress_reporter

include("mcmc.jl")
export mcmc_progress_reporter

include("make.jl")
export make_targets, outdated_targets, BuildSummary

include("branching.jl")

include("imports.jl")

include("errors.jl")
export TargetError,
    target_workspace, @target_workspace, rerun_target, errored_targets, target_traceback

include("debug.jl")
export debug_target

include("notify.jl")

include("replicate.jl")
export replicate_targets, map_replicate_targets

include("quarto.jl")
export quarto_target, quarto_project

include("typst.jl")
export typst_target, install_typst_package

include("dispatch.jl")
export target_slots

include("progress.jl")
export target_progress, poll_targets

include("graph.jl")
export dot_graph, plot_graph

include("list.jl")
export target_list, TargetList

include("status.jl")
export target_status, TargetStatus

include("api.jl")

include("fuzzy.jl")

include("picker.jl")
export pick_targets

include("error_picker.jl")
export pick_errors

include("macros.jl")
export @pipeline,
    @targets,
    @target,
    @quarto_target,
    @quarto_project,
    @typst_target,
    @map_targets,
    @replicate_targets,
    Fragment
export read_target, @load_targets, target_manifest, invalidate_targets, delete_targets, prune_targets, destroy_target_store

include("deprecated.jl")

function __init__()
    # (`forget_file_pipeline`: each run of a file starts without its use_pipeline_locally!)
    for callback in (record_include, forget_file_pipeline)
        filter!(!=(callback), Base.include_callbacks)
        push!(Base.include_callbacks, callback)
    end
end

end
