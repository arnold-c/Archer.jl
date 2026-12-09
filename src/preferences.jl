## Project preferences (loaded via Preferences.jl from LocalPreferences.toml)
##
## Centralizes validation and consistent `ArgumentError` reporting for every
## `[Archer]` preference.

const ON_ERROR = ("stop", "continue")
const ON_OUTDATED = (:warn, :error, :ignore)
const ON_CACHE = (:ask, :restore, :warn, :error)
const MCMC_REPORTER_FALLBACKS = ("plain", "term", "logging", "none")
const NOTIFY_MODES = (:off, :auto, :osc9, :osc777, :osc99, :bell)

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
