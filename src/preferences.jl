## Project preferences (loaded via Preferences.jl from LocalPreferences.toml)
##
## Centralizes validation and consistent `ArgumentError` reporting for every
## `[Archer]` preference.

const ON_ERROR = ("stop", "continue")
const ON_OUTDATED = (:warn, :error, :ignore)
const ON_CACHE = (:ask, :restore, :warn, :error)
const MCMC_REPORTER_FALLBACKS = ("plain", "term", "logging", "none")
const NOTIFY_MODES = (:off, :auto, :osc9, :osc777, :osc99, :bell)
const ERROR_VIEWER_MODES = (:none, :picker, :print, :log, :both)
const ERROR_VIEWER_LAYOUTS = (:fullscreen, :horizontal, :vertical)
const ERROR_VIEWER_ON_EXIT = (:ask, :none, :print, :log, :both)
const DEFAULT_ERROR_VIEWER_SPLIT = 0.4
const DEFAULT_ERROR_LOG = ".targets.log"
const DEBUGGER_BACKENDS = (:auto, :debugger, :infiltrator)
const DEBUGGER_COMPILE_MODES = (:trace_guided, :user_only, :all_interpreted, :all_compiled)
const DEBUGGER_STOP_MODES = (:error, :failing_frame, :entry)

function pref_bool(key::AbstractString, default::Bool)
    val = Preferences.load_preference(@__MODULE__, key, default)
    val isa Bool && return val
    throw(ArgumentError(
        "the `$key` preference of Archer must be a boolean (`true` or `false`), got `$(repr(val))`",
    ))
end

function pref_path(key::AbstractString, default::AbstractString)
    path = Preferences.load_preference(@__MODULE__, key, default)
    path isa AbstractString && return expanduser(String(path))::String
    throw(ArgumentError("the `$key` preference of Archer must be a path, got `$(repr(path))`"))
end

function pref_string_in(key::AbstractString, default::AbstractString, allowed)
    val = Preferences.load_preference(@__MODULE__, key, default)
    (val isa AbstractString && val in allowed) && return String(val)
    throw(ArgumentError(
        "the `$key` preference of Archer must be one of $(join(repr.(allowed), ", ")), got `$(repr(val))`",
    ))
end

"""
    dir_preference(name, default)

Read a path preference (`pipelines_dir`, `stores_dir`) relative to the project root.
"""
dir_preference(name::AbstractString, default::AbstractString) = pref_path(name, default)

"""
    on_error_preference()

What a failure does in a [`make_targets`](@ref) without `keep_going`: the
`on_error` preference of Archer (e.g. in `LocalPreferences.toml`), `:stop`
(the default) or `:continue`.
"""
on_error_preference() = Symbol(pref_string_in("on_error", "stop", ON_ERROR))

"""
    jobs_preference()

The `jobs` of a [`make_targets`](@ref) without one: the `jobs` preference of
Archer (e.g. in `LocalPreferences.toml`), a positive integer or `"auto"`, else
`1`.
"""
function jobs_preference()
    jobs = Preferences.load_preference(@__MODULE__, "jobs", 1)
    jobs == "auto" && return :auto
    (jobs isa Integer && !(jobs isa Bool) && jobs >= 1) && return Int(jobs)
    throw(ArgumentError(
        "the `jobs` preference of Archer must be a positive integer or \"auto\", got `$(repr(jobs))`",
    ))
end

"""
    cache_preference() -> Bool

Whether the historical cache is enabled by default: the `cache` preference of
Archer (e.g. in `LocalPreferences.toml`), or `false`.
"""
cache_preference() = pref_bool("cache", false)

"""
    cache_dir_preference(store) -> String

Directory of the local cache for `store`: the `cache_dir` preference of Archer
(relative to the project root if not absolute), or `<store>/cache` when unset.
"""
function cache_dir_preference(store)
    path = Preferences.load_preference(@__MODULE__, "cache_dir", "")
    (path === nothing || path == "") && return joinpath(store.root, "cache")
    path isa AbstractString ||
        throw(ArgumentError(
            "the `cache_dir` preference of Archer must be a path, got `$(repr(path))`",
        ))
    return expand_relative_dir(path)
end

function expand_relative_dir(path::AbstractString)
    expanded = expanduser(String(path))::String
    isabspath(expanded) && return normpath(expanded)
    return normpath(joinpath(project_root(), expanded))
end

"""
    cache_keep_last_preference() -> Union{Nothing, Int}

How many cached versions per target to keep automatically after `make_targets`:
the `cache_keep_last` preference of Archer (a non-negative integer), or
`nothing` (no automatic pruning).
"""
function cache_keep_last_preference()
    val = Preferences.load_preference(@__MODULE__, "cache_keep_last", nothing)
    val === nothing && return nothing
    (val isa Integer && !(val isa Bool) && val >= 0) && return Int(val)
    throw(ArgumentError(
        "the `cache_keep_last` preference of Archer must be a non-negative integer, got `$(repr(val))`",
    ))
end

check_on_outdated(mode::Symbol) = mode in ON_OUTDATED ?
    mode :
    throw(ArgumentError("on_outdated must be one of $ON_OUTDATED, got `$mode`"))

"""
    outdated_preference()

The default `on_outdated` of [`read_target`](@ref) and [`@load_targets`](@ref): the
`on_outdated` preference of Archer (e.g. in `LocalPreferences.toml`), or `:warn`.
"""
function outdated_preference()
    val = Preferences.load_preference(@__MODULE__, "on_outdated", "warn")
    val isa AbstractString ||
        throw(ArgumentError(
            "the `on_outdated` preference of Archer must be one of $ON_OUTDATED, got `$(repr(val))`",
        ))
    return check_on_outdated(Symbol(val))
end

check_on_cache(mode::Symbol) = mode in ON_CACHE ?
    mode :
    throw(ArgumentError("on_cache must be one of $ON_CACHE, got `$mode`"))

"""
    cache_read_preference()

The default `on_cache` of [`read_target`](@ref) and [`@load_targets`](@ref): the
`on_cache` preference of Archer (e.g. in `LocalPreferences.toml`), or `:ask`.
"""
function cache_read_preference()
    val = Preferences.load_preference(@__MODULE__, "on_cache", "ask")
    val isa AbstractString ||
        throw(ArgumentError(
            "the `on_cache` preference of Archer must be one of $ON_CACHE, got `$(repr(val))`",
        ))
    return check_on_cache(Symbol(val))
end

"""
The `display_only` preference of Archer: names of more functions, and of macros
(starting with `@`), that only show progress, so that a build leaves them out of
hashes as it does `progress_reporter` and `@showprogress`.
"""
display_only_preference() =
    check_display_only(Preferences.load_preference(@__MODULE__, "display_only", String[]))

function check_display_only(names)
    names isa AbstractVector &&
        all(n -> n isa AbstractString && !isempty(n), names) &&
        return String.(names)
    throw(ArgumentError(
        "the `display_only` preference of Archer must be a list of function or macro " *
            "names, such as [\"lab_progress\", \"@lab_showprogress\"], got `$(repr(names))`",
    ))
end

"The `mcmc_reporter` preference of Archer: how MCMC runs are shown outside the live footer."
mcmc_reporter_preference() = pref_string_in("mcmc_reporter", "plain", MCMC_REPORTER_FALLBACKS)

"The `mcmc_reporter_footer` preference of Archer: whether MCMC runs are drawn in the live footer."
mcmc_reporter_footer_preference() = pref_bool("mcmc_reporter_footer", true)

check_notify(mode::Bool) = mode ? :auto : :off
function check_notify(mode::Symbol)
    mode in NOTIFY_MODES && return mode
    throw(ArgumentError(
        "notify must be a boolean or one of $(join(repr.(NOTIFY_MODES), ", ")), got `$(repr(mode))`",
    ))
end

"""
    notify_preference() -> Symbol

Whether and how [`make_targets`](@ref) emits a terminal notification when a build
ends: the `notify` preference of Archer (e.g. in `LocalPreferences.toml`),
`false` / `"off"` (the default), `true` / `"auto"`, `"osc9"`, `"osc777"`,
`"osc99"`, or `"bell"`.
"""
function notify_preference()
    val = Preferences.load_preference(@__MODULE__, "notify", false)
    val isa Bool && return check_notify(val)
    if val isa AbstractString
        sym = Symbol(val)::Symbol
        sym in NOTIFY_MODES && return sym
    end
    allowed = join(repr.(String.(NOTIFY_MODES)), ", ")
    throw(ArgumentError(
        "the `notify` preference of Archer must be a boolean or one of $allowed, got `$(repr(val))`",
    ))
end

"""
    notify_min_seconds_preference() -> Float64

Minimum build duration in seconds before [`make_targets`](@ref) emits a terminal
notification: the `notify_min_seconds` preference of Archer (a non-negative
number), or `0.0` (notify for every build when `notify` is enabled).
"""
function notify_min_seconds_preference()
    val = Preferences.load_preference(@__MODULE__, "notify_min_seconds", 0.0)
    (val isa Real && !(val isa Bool) && isfinite(val) && val >= 0) && return Float64(val)
    throw(ArgumentError(
        "the `notify_min_seconds` preference of Archer must be a non-negative number, got `$(repr(val))`",
    ))
end

function check_error_viewer(mode::Symbol)
    mode in ERROR_VIEWER_MODES && return mode
    throw(ArgumentError(
        "error_viewer must be one of $(join(repr.(ERROR_VIEWER_MODES), ", ")), got `$(repr(mode))`",
    ))
end

"""
    error_viewer_preference() -> Symbol

What [`make_targets`](@ref) does with failed targets when a build finishes with
errors (for example with `keep_going = true` or `error = :continue`): the
`error_viewer` preference of Archer (e.g. in `LocalPreferences.toml`), `:none`
(the default), `:picker`, `:print`, `:log`, or `:both`.
"""
error_viewer_preference() = Symbol(
    pref_string_in("error_viewer", "none", String.(ERROR_VIEWER_MODES)),
)

function check_error_viewer_layout(layout::Symbol)
    layout in ERROR_VIEWER_LAYOUTS && return layout
    throw(ArgumentError(
        "layout must be one of $(join(repr.(ERROR_VIEWER_LAYOUTS), ", ")), got `$(repr(layout))`",
    ))
end

"""
    error_viewer_layout_preference() -> Symbol

The default layout of [`pick_errors`](@ref): the `error_viewer_layout`
preference of Archer (`:fullscreen`, `:horizontal`, or `:vertical`), else
`:fullscreen`.
"""
error_viewer_layout_preference() = Symbol(
    pref_string_in("error_viewer_layout", "fullscreen", String.(ERROR_VIEWER_LAYOUTS)),
)

function check_error_viewer_split(ratio::Real)
    if !(ratio isa Bool) && isfinite(ratio) && 0.1 <= ratio <= 0.9
        return Float64(ratio)
    end
    throw(ArgumentError(
        "split must be a number between 0.1 and 0.9, got `$(repr(ratio))`",
    ))
end

"""
    error_viewer_split_preference() -> Float64

The fraction of the terminal given to the target list in `:horizontal` or
`:vertical` split layout: the `error_viewer_split` preference of Archer (between
`0.1` and `0.9`), else `0.4`.
"""
function error_viewer_split_preference()
    val = Preferences.load_preference(
        @__MODULE__,
        "error_viewer_split",
        DEFAULT_ERROR_VIEWER_SPLIT,
    )
    (val isa Real && !(val isa Bool) && isfinite(val) && 0.1 <= val <= 0.9) &&
        return Float64(val)
    throw(ArgumentError(
        "the `error_viewer_split` preference of Archer must be a number between 0.1 and 0.9, got `$(repr(val))`",
    ))
end

function check_error_viewer_on_exit(mode::Symbol)
    mode in ERROR_VIEWER_ON_EXIT && return mode
    throw(ArgumentError(
        "on_exit must be one of $(join(repr.(ERROR_VIEWER_ON_EXIT), ", ")), got `$(repr(mode))`",
    ))
end

"""
    error_viewer_on_exit_preference() -> Symbol

What [`pick_errors`](@ref) does when the user exits: the `error_viewer_on_exit`
preference of Archer (`:ask`, `:none`, `:print`, `:log`, or `:both`), else
`:ask`.
"""
error_viewer_on_exit_preference() = Symbol(
    pref_string_in("error_viewer_on_exit", "ask", String.(ERROR_VIEWER_ON_EXIT)),
)

"""
    resolve_error_log_path(path, root) -> String

Resolve an error log file `path` (expanding `~`, and resolving relative paths
against `root`, or `project_root()` when `root === nothing`).
"""
function resolve_error_log_path(path::AbstractString, root::Union{Nothing, AbstractString})
    isempty(strip(path)) && throw(ArgumentError("error_log path must not be empty"))
    expanded = expanduser(String(path))::String
    isabspath(expanded) && return normpath(expanded)
    base = root === nothing ? project_root() : String(root)
    return normpath(joinpath(base, expanded))
end

"""
    error_log_preference(root = nothing) -> String

Path where error stacktraces are logged: the `error_log` preference of Archer
(relative to `root` if not absolute), else `".targets.log"` in `root`.
"""
function error_log_preference(root::Union{Nothing, AbstractString} = nothing)
    path = pref_path("error_log", DEFAULT_ERROR_LOG)
    isempty(strip(path)) && throw(
        ArgumentError("the `error_log` preference of Archer must not be empty"),
    )
    return resolve_error_log_path(path, root)
end

"""
    hash_debug_macros_preference() -> Bool

Whether debug macros (`@infiltrate`, `@exfiltrate`, `@bp`) count as code changes
in target hashes: the `hash_debug_macros` preference of Archer (default
`false`, so adding or removing them does not trigger rebuilds).
"""
hash_debug_macros_preference() = pref_bool("hash_debug_macros", false)

function check_debugger_backend(backend::Symbol)
    backend in DEBUGGER_BACKENDS && return backend
    throw(ArgumentError(
        "backend must be one of $(join(repr.(DEBUGGER_BACKENDS), ", ")), got `$(repr(backend))`",
    ))
end

"""
    debugger_preference() -> Symbol

Which interactive debugger [`debug_target`](@ref) uses when `backend` is not
passed: the `debugger` preference of Archer (`:auto` default, `:debugger`, or
`:infiltrator`).
"""
debugger_preference() = Symbol(
    pref_string_in("debugger", "auto", String.(DEBUGGER_BACKENDS)),
)

function check_debugger_compile(mode::Symbol)
    mode in DEBUGGER_COMPILE_MODES && return mode
    throw(ArgumentError(
        "compile must be one of $(join(repr.(DEBUGGER_COMPILE_MODES), ", ")), got `$(repr(mode))`",
    ))
end

"""
    debugger_compile_preference() -> Symbol

Compilation strategy for `Debugger.jl` in [`debug_target`](@ref): the
`debugger_compile` preference of Archer (`:trace_guided` default, `:user_only`,
`:all_interpreted`, or `:all_compiled`).
"""
debugger_compile_preference() = Symbol(
    pref_string_in("debugger_compile", "trace_guided", String.(DEBUGGER_COMPILE_MODES)),
)

function check_debugger_stop(mode::Symbol)
    mode in DEBUGGER_STOP_MODES && return mode
    throw(ArgumentError(
        "stop must be one of $(join(repr.(DEBUGGER_STOP_MODES), ", ")), got `$(repr(mode))`",
    ))
end

"""
    debugger_stop_preference() -> Symbol

Where `Debugger.jl` pauses in [`debug_target`](@ref): the `debugger_stop`
preference of Archer (`:error` default — `break_on(:error)`, `:failing_frame` —
break at entry of the innermost failing user function so stepping works, or
`:entry` — pause at the start of the target).
"""
debugger_stop_preference() = Symbol(
    pref_string_in("debugger_stop", "error", String.(DEBUGGER_STOP_MODES)),
)
