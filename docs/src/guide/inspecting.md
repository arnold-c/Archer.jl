# Inspecting a pipeline

## Reading results

```julia
read_target(:summary)              # the stored value
@load_targets clean_data fits       # assign each to a variable of the same name
```

[`read_target`](@ref) and [`@load_targets`](@ref) return the last stored value even when a target
is outdated, with a warning. The check uses the script of the pipeline that built the store,
so code edits count. Pass `on_outdated = :error` to make that an error, or `:ignore` to skip the
check, which also makes reads much faster on large pipelines (see
[Large pipelines](large_pipelines.md)). `@load_targets` checks all of its targets together.

For a file target the value is its path (or paths); for a branching target it is the vector
of its branch values.

## Project preferences

Set defaults for a project in its `LocalPreferences.toml`:

```toml
[Archer]
on_outdated = "error"            # or "warn" (default), "ignore"
stores_dir = "/scratch/me/_targets"   # where the stores go, relative to the project root
jobs = "auto"                    # make_targets's default jobs: a number, or "auto"
on_error = "continue"            # or "stop" (default): make_targets's default keep_going
pipelines_dir = "code/pipelines" # where several pipelines live (default "pipelines")
cache = true                     # keep earlier results (see Restoring earlier results)
cache_keep_last = 5              # versions of each target the cache keeps after a build
cache_dir = "/scratch/me/cache"  # where the cache goes (default <store>/cache)
on_cache = "restore"             # read_target of a cached value: "ask" (default), "restore", "warn", "error"
```

## Helpers

| Function | Does |
| --- | --- |
| [`outdated_targets`](@ref)`()` | Targets that would rebuild, with reasons (conservative: everything downstream of an outdated target counts) |
| [`target_manifest`](@ref)`()` | One row per target: name, dependencies, format, pattern and options |
| [`target_metadata`](@ref)`()` | The stored metadata of every target and branch |
| [`target_list`](@ref)`(; names, descendants)` | Target names by section (constants, input files, computations, output files), per connected part of the graph, in build order |
| [`target_status`](@ref)`(; names, descendants)` | `target_list` with each target's status, coloured in the terminal: up to date (green), outdated with its reason (yellow), errored (red), not built (blue) |
| [`dot_graph`](@ref)`(; names, descendants)` | Graphviz DOT text, optionally of a sub-graph, coloured by status; renders as SVG in notebooks if Graphviz is installed, and `write("p.dot", dot_graph())` saves it |
| [`plot_graph`](@ref)`(; names, descendants)` | A plot of the graph (needs a Makie backend) |
| [`pick_targets`](@ref)`()` | At the REPL: pick targets in a fuzzy finder, then run `make_targets`, `invalidate_targets`, `target_status` or `plot_graph` on them |
| [`pipeline_list`](@ref)`()` | The project's pipelines (see [Several pipelines](multiple_pipelines.md)) |
| [`restore_targets`](@ref)`()`, [`target_cache_info`](@ref)`()`, [`prune_target_cache`](@ref)`()`, [`clear_target_cache`](@ref)`()` | The historical cache (see [Restoring earlier results](cache.md)) |

Each of these takes `pipeline = :name` to look at a pipeline other than the current one.

`names` restricts a view to those targets and their ancestors; `descendants = true` adds
everything downstream of them. Each [example](../examples/index.md) is a
pipeline to try them on.

## Plotting the graph

[`plot_graph`](@ref) draws the pipeline with Makie, coloured by status. Load a backend
first:

```julia
using CairoMakie     # a static figure
plot_graph()
```

With GLMakie (a window) or WGLMakie (a browser tab) the figure is interactive by default:
drag targets (shift-click or shift-drag to select several and move them together), pan and
zoom, and use the side panel to hide targets by kind or status, hide the selection, show
only the selection, or bring back everything upstream or downstream of the targets still
shown. `interactive = false` gives a static figure.
