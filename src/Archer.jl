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

include("testing.jl")
include("preferences.jl")

include("formats.jl")
export StorageFormat, ArrowFormat, ParquetFormat, CSVFormat, ExternalFormat, FileFormat, URLFormat

include("cues.jl")
export CueRule, Cue, cue_age, cue_force

include("patterns.jl")
export Pattern, Map, Cross, Head, Slice, Sample

include("target.jl")
export Target, target

include("pipeline.jl")
export Pipeline, tar_pipeline

include("declarations.jl")

include("static.jl")
export tar_map, tar_combine

include("canonical.jl")

include("source.jl")

include("hashing.jl")

include("seeds.jl")
export tar_seed

include("storage.jl")
export AbstractBlobStore, LocalBlobStore, AbstractMetaStore, TomlMetaStore

include("store.jl")
export tar_meta

include("lock.jl")

include("pipelines.jl")
export tar_pipelines, include_pipeline, tar_use_globally!, tar_use_locally!

include("codedeps.jl")

include("manifest.jl")

include("files.jl")

include("urls.jl")

include("cache.jl")
export Cache,
    LocalCache,
    RestoreSummary,
    tar_restore,
    tar_cache_prune,
    tar_cache_info,
    tar_cache_clear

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
export tar_reporter

include("mcmc.jl")
export tar_mcmc_reporter

include("make.jl")
export tar_make, tar_outdated, BuildSummary

include("branching.jl")

include("imports.jl")

include("errors.jl")
export tar_workspace, @tar_workspace, tar_rerun, tar_errored, tar_traceback

include("replicate.jl")
export tar_rep, tar_map_rep

include("quarto.jl")
export tar_quarto

include("dispatch.jl")
export tar_slots

include("progress.jl")
export tar_progress, tar_poll

include("graph.jl")
export tar_dot, tar_visnetwork

include("list.jl")
export tar_list, TargetList

include("status.jl")
export tar_status, TargetStatus

include("api.jl")

include("fuzzy.jl")

include("picker.jl")
export tar_picker

include("macros.jl")
export @pipeline, @targets, @target, @quarto, @map, @rep, Fragment
export tar_read, @tar_load, tar_manifest, tar_invalidate, tar_delete, tar_prune, tar_destroy

function __init__()
    # (`forget_file_pipeline`: each run of a file starts without its tar_use_locally!)
    for callback in (record_include, forget_file_pipeline)
        filter!(!=(callback), Base.include_callbacks)
        push!(Base.include_callbacks, callback)
    end
end

end
