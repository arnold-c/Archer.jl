## Local content-addressed action cache
##
## Opt-in historical cache for target outputs, keyed by a machine-independent
## `action_hash` of each target's deterministic inputs. Blobs are stored once
## under `blobs/<prefix>/<value_hash>.<ext>` and action records under
## `actions/<key>/<action_hash>.toml` with a `last_used` timestamp for LRU
## retention. The `Cache` interface keeps storage behind a small set of methods
## so remote or tiered caches can plug in later without changing the build loop.

"""
    Cache

Supertype of target caches. A backend `C` implements:

- `Archer.cache_lookup(::C, key, action_hash)::Union{Nothing, Record}`
- `Archer.cache_has_blob(::C, value_hash, ext)::Bool`
- `Archer.cache_fetch_blob(::C, value_hash, ext, dest)::Bool`
- `Archer.cache_put_blob(::C, value_hash, ext, src)`
- `Archer.cache_put_action(::C, key, action_hash, record; now)`
- `Archer.cache_touch(::C, key, action_hash; now)`
- `Archer.cache_prune(::C; keep_last, protected_blobs, dry_run)`
- `Archer.cache_info(::C)`
- `Archer.cache_clear(::C)`
"""
abstract type Cache end

"""
    LocalCache(root)

A local content-addressed cache rooted at directory `root`, storing immutable
blobs under `blobs/<prefix>/<value_hash>.<ext>` and action records under
`actions/<key>/<action_hash>.toml`.
"""
struct LocalCache <: Cache
    root::String
end
LocalCache(root::AbstractString) = LocalCache(abspath(String(root)))

## Preferences

"""
    cache_preference() -> Bool

Whether the historical cache is enabled by default: the `cache` preference of
Archer (e.g. in `LocalPreferences.toml`), or `false`.
"""
function cache_preference()
    val = Preferences.load_preference(@__MODULE__, "cache", false)
    val isa Bool && return val
    throw(ArgumentError(
        "the `cache` preference of Archer must be a boolean, got `$(repr(val))`",
    ))
end

"""
    cache_dir_preference(store) -> String

Directory of the local cache for `store`: the `cache_dir` preference of Archer
(relative to the project root if not absolute), or `<store>/cache` when unset.
"""
function cache_dir_preference(store::Store)
    path = Preferences.load_preference(@__MODULE__, "cache_dir", "")
    (path === nothing || path == "") && return joinpath(store.root, "cache")
    path isa AbstractString ||
        throw(ArgumentError(
            "the `cache_dir` preference of Archer must be a path, got `$(repr(path))`",
        ))
    expanded = expanduser(String(path))::String
    isabspath(expanded) && return normpath(expanded)
    return normpath(joinpath(project_root(), expanded))
end

"""
    cache_keep_last_preference() -> Union{Nothing, Int}

How many cached versions per target to keep automatically after `tar_make`:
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

function resolve_cache_dir(store::Store, cache_dir::Union{Nothing, AbstractString})
    cache_dir === nothing && return cache_dir_preference(store)
    expanded = expanduser(String(cache_dir))::String
    isabspath(expanded) && return normpath(expanded)
    return normpath(joinpath(project_root(), expanded))
end

"""
    open_cache(store; cache = nothing, cache_dir = nothing) -> Union{Nothing, Cache}

Resolve the cache to use for `store`: a [`Cache`](@ref) passed directly,
`nothing` when `cache === false`, a [`LocalCache`](@ref) when `cache === true`,
or the `cache` preference when `cache === nothing`.
"""
function open_cache(
    store::Store;
    cache::Union{Nothing, Bool, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    cache isa Cache && return cache
    cache === false && return nothing
    enabled = cache === true ? true : cache_preference()
    enabled || return nothing
    return LocalCache(resolve_cache_dir(store, cache_dir))
end

## Cacheability and action hashes

"""
    cacheable(t, cmd) -> Bool

Whether target `t` can participate in the historical action cache. Output `:file`
and `:url` targets, imports, targets with no source hash, `:always` targets,
and triggered `cue_force` targets are excluded.
"""
function cacheable(t::Target, cmd::CommandHash)
    is_import(t) && return false
    is_external(t) && return false
    cmd.hash === nothing && return false
    t.cue === :always && return false
    (t.cue isa ForceCue && t.cue.condition) && return false
    return true
end

"Whether an outdated target with `reason` may be satisfied by a cache read."
can_read_cache(t::Target, cmd::CommandHash, reason::Symbol) = cacheable(t, cmd) &&
    !(reason in (:forced, :always, :condition, :no_source))

"""
    action_hash(t, cmd, code, dep_hashes; seed, key = t.name) -> String

Machine-independent SHA-256 fingerprint of target `t`'s inputs (command, seed,
code dependencies, upstream value hashes, storage format/options, pattern, and
Julia version only when the hash or format is version-bound).
"""
function action_hash(
    t::Target,
    cmd::CommandHash,
    code::AbstractString,
    dep_hashes::AbstractDict{Symbol, String};
    seed::AbstractString,
    key = t.name,
)
    ff = format_fields(t)
    fmt_opts = sort!(
        Pair{String, Any}[String(k) => v for (k, v) in ff.format_options];
        by = first,
    )
    deps = checks(t.cue, :depend) ?
        sort!(
            Pair{String, String}[string(d) => String(dep_hashes[d]) for d in t.deps];
            by = first,
        ) :
        Pair{String, String}[]
    version_dependent = cmd.kind === :lowered ||
        (!is_external(t) && version_bound(resolve_format(t.format)))
    pattern_hash = t.pattern === nothing ? "" : canonical_hash(t.pattern)
    payload = (
        version = 1,
        key = string(key),
        command = checks(t.cue, :command) ? something(cmd.hash, "") : "",
        seed = checks(t.cue, :command) ? String(seed) : "",
        code = checks(t.cue, :code) ? String(code) : "",
        deps = deps,
        format = ff.format,
        format_hash = ff.format_hash,
        format_options = fmt_opts,
        pattern = pattern_hash,
        julia_version = version_dependent ? string(VERSION) : "",
    )
    return canonical_hash(payload)
end

## LocalCache implementation

function blob_path(c::LocalCache, value_hash::AbstractString, ext::AbstractString)
    prefix = isempty(value_hash) ? "00" : first(value_hash, min(2, length(value_hash)))
    return joinpath(c.root, "blobs", prefix, "$(value_hash).$(ext)")
end

action_path(c::LocalCache, key, ahash::AbstractString) = joinpath(
    c.root,
    "actions",
    split(string(key), '/')...,
    "$(ahash).toml",
)

"""
    link_or_copy_atomic(src, dest) -> String

Atomically materialize `src` at `dest` using a hardlink when possible (zero
extra disk space, safe because objects are never mutated in place), falling
back to a copy across filesystems.
"""
function link_or_copy_atomic(src::AbstractString, dest::AbstractString)
    mkpath(dirname(dest))
    tmp = dest * ".tmp-" * string(rand(UInt32); base = 16)
    try
        try
            Base.Filesystem.hardlink(src, tmp)
        catch e
            e isa Base.IOError || rethrow()
            cp(src, tmp; force = true)
        end
        mv(tmp, dest; force = true)
    finally
        rm(tmp; force = true)
    end
    return dest
end

cache_has_blob(c::LocalCache, value_hash::AbstractString, ext::AbstractString) = !isempty(
    value_hash,
) &&
    isfile(blob_path(c, value_hash, ext))

function cache_put_blob(
    c::LocalCache,
    value_hash::AbstractString,
    ext::AbstractString,
    src::AbstractString,
)
    dest = blob_path(c, value_hash, ext)
    isfile(dest) && return dest
    return link_or_copy_atomic(src, dest)
end

function cache_fetch_blob(
    c::LocalCache,
    value_hash::AbstractString,
    ext::AbstractString,
    dest::AbstractString,
)
    src = blob_path(c, value_hash, ext)
    isfile(src) || return false
    link_or_copy_atomic(src, dest)
    return true
end

function cache_put_action(
    c::LocalCache,
    key,
    ahash::AbstractString,
    record::Record;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    portable = update(record; object_signature = "")
    d = record_dict(portable)
    d["last_used"] = string(now)
    atomic_open(io -> TOML.print(io, d), action_path(c, key, ahash))
    return nothing
end

function read_action_dict(path::AbstractString)
    isfile(path) || return nothing
    try
        return TOML.parsefile(path)
    catch
        return nothing
    end
end

function cache_lookup(c::LocalCache, key, ahash::AbstractString)
    d = read_action_dict(action_path(c, key, ahash))
    d === nothing && return nothing
    record = Record(d)
    isempty(record.error) || return nothing
    ext = format_extension(record)
    ext === nothing && return nothing
    if !isempty(record.branches)
        length(record.branches) == length(record.branch_hashes) || return nothing
        all(bh -> cache_has_blob(c, bh, ext), record.branch_hashes) || return nothing
    else
        cache_has_blob(c, record.value_hash, ext) || return nothing
    end
    return record
end

function cache_touch(
    c::LocalCache,
    key,
    ahash::AbstractString;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    path = action_path(c, key, ahash)
    d = read_action_dict(path)
    d === nothing && return nothing
    d["last_used"] = string(now)
    atomic_open(io -> TOML.print(io, d), path)
    return nothing
end

## Higher-level store <-> cache helpers

"Look up target `t` (at `key`) in `cache`, checking `cue_age` expiration."
function lookup_cached(
    cache::Cache,
    t::Target,
    ahash::AbstractString;
    key = t.name,
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    record = cache_lookup(cache, key, ahash)
    record === nothing && return nothing
    expired(t.cue, record.built_at, now) && return nothing
    same_format(record, t) || return nothing
    return record
end

"Save an object already written to `store` under `key`, along with its action record, into `cache`."
function cache_store_object!(
    store::Store,
    cache::Cache,
    key,
    ahash::AbstractString,
    record::Record;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    isempty(record.error) || return nothing
    ext = format_extension(record)
    ext === nothing && return nothing
    path = find_object(store, key)
    path === nothing && return nothing
    cache_put_blob(cache, record.value_hash, ext, path)
    cache_put_action(cache, key, ahash, record; now)
    return nothing
end

"Save a branching target's parent record into `cache` (its branch blobs are already cached)."
function cache_store_parent!(
    cache::Cache,
    key,
    ahash::AbstractString,
    record::Record;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    isempty(record.error) || return nothing
    ext = format_extension(record)
    ext === nothing && return nothing
    all(bh -> cache_has_blob(cache, bh, ext), record.branch_hashes) || return nothing
    cache_put_action(cache, key, ahash, record; now)
    return nothing
end

"""
    restore_object_from_cache!(store, cache, key, ahash, record) -> Bool

Materialize `record`'s blob from `cache` into `store` under `key`, remove any
stale objects of `key` in other formats, write `meta/<key>.toml` with the new
`object_signature`, and touch `last_used`. Returns `false` if the blob is missing.
"""
function restore_object_from_cache!(
    store::Store,
    cache::Cache,
    key,
    ahash::AbstractString,
    record::Record;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    ext = format_extension(record)
    ext === nothing && return false
    fmt = recorded_format(record)
    dest = object_path(store, key, fmt)
    cache_fetch_blob(cache, record.value_hash, ext, dest) || return false
    others = filter(!=(dest), object_files(store, key))
    foreach(f -> rm(f; force = true), others)
    sig = object_signature(dest)
    write_meta(store, key, update(record; object_signature = sig))
    cache_touch(cache, key, ahash; now)
    return true
end

"All `(value_hash, ext)` pairs referenced by active metadata in `store`."
function active_store_blobs(store::Store)
    blobs = Set{Tuple{String, String}}()
    for key in meta_keys(store)
        record = read_meta(store, key)
        record === nothing && continue
        ext = format_extension(record)
        ext === nothing && continue
        if !isempty(record.branches)
            for bh in record.branch_hashes
                isempty(bh) || push!(blobs, (bh, ext))
            end
        elseif !isempty(record.value_hash)
            push!(blobs, (record.value_hash, ext))
        end
    end
    return blobs
end

function record_blobs(record::Record)
    blobs = Tuple{String, String}[]
    ext = format_extension(record)
    ext === nothing && return blobs
    if !isempty(record.branches)
        for bh in record.branch_hashes
            isempty(bh) || push!(blobs, (bh, ext))
        end
    elseif !isempty(record.value_hash)
        push!(blobs, (record.value_hash, ext))
    end
    return blobs
end

function parse_blob_filename(filename::AbstractString)
    occursin(".tmp-", filename) && return nothing
    dot = findlast('.', filename)
    (dot === nothing || dot == 1 || dot == lastindex(filename)) && return nothing
    return filename[1:prevind(filename, dot)], filename[nextind(filename, dot):end]
end

function remove_empty_dirs!(root::AbstractString)
    isdir(root) || return nothing
    dirs = String[]
    for (d, _, _) in walkdir(root; topdown = false)
        d == root && continue
        push!(dirs, d)
    end
    for d in dirs
        isempty(readdir(d)) && rm(d; force = true)
    end
    return nothing
end

## Pruning, inspection, and clearing

function cache_prune(
    c::LocalCache;
    keep_last::Int,
    protected_blobs::AbstractSet{Tuple{String, String}} = Set{Tuple{String, String}}(),
    dry_run::Bool = false,
)
    keep_last >= 0 ||
        throw(ArgumentError("keep_last must be a non-negative integer, got $keep_last"))
    actions_dir = joinpath(c.root, "actions")
    blobs_dir = joinpath(c.root, "blobs")

    # Group action files by target key (e.g. "model", "fits/1a2b3c4d").
    by_key = Dict{
        String,
        Vector{
            @NamedTuple{
                path::String,
                ahash::String,
                last_used::String,
                built_at::String,
                blobs::Vector{Tuple{String, String}},
            },
        },
    }()
    if isdir(actions_dir)
        for (dir, _, files) in walkdir(actions_dir), f in files
            (endswith(f, ".toml") && !occursin(".tmp-", f)) || continue
            path = joinpath(dir, f)
            rel = relpath(path, actions_dir)
            key = replace(dirname(rel), '\\' => '/')
            ahash = chopsuffix(f, ".toml")
            d = read_action_dict(path)
            if d === nothing
                entry = (
                    path = path,
                    ahash = ahash,
                    last_used = "",
                    built_at = "",
                    blobs = Tuple{String, String}[],
                )
            else
                rec = Record(d)
                entry = (
                    path = path,
                    ahash = ahash,
                    last_used = string(get(d, "last_used", rec.built_at)),
                    built_at = rec.built_at,
                    blobs = record_blobs(rec),
                )
            end
            push!(get!(by_key, key, typeof(entry)[]), entry)
        end
    end

    remove_actions = String[]
    live_blobs = Set{Tuple{String, String}}(protected_blobs)
    for entries in values(by_key)
        sort!(entries; by = e -> (e.last_used, e.built_at, e.ahash), rev = true)
        kept = keep_last == 0 ? 0 : min(keep_last, length(entries))
        for i in 1:kept
            union!(live_blobs, entries[i].blobs)
        end
        for i in (kept + 1):length(entries)
            push!(remove_actions, entries[i].path)
        end
    end

    remove_blobs = String[]
    if isdir(blobs_dir)
        for (dir, _, files) in walkdir(blobs_dir), f in files
            parsed = parse_blob_filename(f)
            parsed === nothing && continue
            parsed in live_blobs || push!(remove_blobs, joinpath(dir, f))
        end
    end

    bytes_freed = sum(filesize, remove_actions; init = 0) +
        sum(filesize, remove_blobs; init = 0)
    if !dry_run
        foreach(p -> rm(p; force = true), remove_actions)
        foreach(p -> rm(p; force = true), remove_blobs)
        remove_empty_dirs!(actions_dir)
        remove_empty_dirs!(blobs_dir)
    end
    return (
        actions_removed = length(remove_actions),
        blobs_removed = length(remove_blobs),
        bytes_freed = Int(bytes_freed),
        dry_run = dry_run,
    )
end

function cache_info(c::LocalCache)
    actions_dir = joinpath(c.root, "actions")
    blobs_dir = joinpath(c.root, "blobs")
    targets = Set{String}()
    actions = 0
    blobs = 0
    bytes = 0
    if isdir(actions_dir)
        for (dir, _, files) in walkdir(actions_dir), f in files
            (endswith(f, ".toml") && !occursin(".tmp-", f)) || continue
            path = joinpath(dir, f)
            rel = relpath(path, actions_dir)
            push!(targets, replace(dirname(rel), '\\' => '/'))
            actions += 1
            bytes += filesize(path)
        end
    end
    if isdir(blobs_dir)
        for (dir, _, files) in walkdir(blobs_dir), f in files
            parse_blob_filename(f) === nothing && continue
            blobs += 1
            bytes += filesize(joinpath(dir, f))
        end
    end
    return (
        path = c.root,
        targets = length(targets),
        actions = actions,
        blobs = blobs,
        bytes = Int(bytes),
    )
end

function cache_clear(c::LocalCache)
    rm(joinpath(c.root, "actions"); recursive = true, force = true)
    rm(joinpath(c.root, "blobs"); recursive = true, force = true)
    return nothing
end

"Resolve a cache for maintenance commands (defaults to the store's local cache even if `cache` preference is false)."
function maintenance_cache(
    store::Store;
    cache::Union{Nothing, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    cache isa Cache && return cache
    return LocalCache(resolve_cache_dir(store, cache_dir))
end

"Human-readable location/name of cache `c` (for prompts and messages)."
cache_description(c::LocalCache) = c.root
cache_description(c::Cache) = string(typeof(c))

"Hold a lock on `c` while running `f()` when `c` is a local cache."
with_cache_lock(f, c::LocalCache, command::AbstractString) = with_dir_lock(f, c.root, command)
with_cache_lock(f, ::Cache, ::AbstractString) = f()

"""
    tar_cache_prune(; keep_last = cache_keep_last_preference(), pipeline = nothing,
                    store = nothing, cache = nothing, cache_dir = nothing,
                    dry_run = false)

Prune the historical action cache, keeping the `keep_last` most recently used
cached versions per target key and removing any blobs no longer referenced by
surviving cache entries or by the active store. Returns
`(; actions_removed, blobs_removed, bytes_freed, dry_run)`.

With `dry_run = true`, reports what would be removed without deleting anything.
"""
function tar_cache_prune(;
    keep_last::Union{Nothing, Integer} = cache_keep_last_preference(),
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    cache::Union{Nothing, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    dry_run::Bool = false,
)
    keep_last === nothing &&
        throw(ArgumentError(
            "pass `keep_last = N` or set the `cache_keep_last` preference in LocalPreferences.toml",
        ))
    keep_last isa Bool &&
        throw(ArgumentError(
            "keep_last must be a non-negative integer, got `$(repr(keep_last))`",
        ))
    s = as_store(store === nothing ? store_of(pipeline) : store)
    c = maintenance_cache(s; cache, cache_dir)
    return with_store_lock(s, "tar_cache_prune") do
        with_cache_lock(c, "tar_cache_prune") do
            cache_prune(
                c;
                keep_last = Int(keep_last),
                protected_blobs = isdir(s.root) ? active_store_blobs(s) : Set{Tuple{String, String}}(),
                dry_run,
            )
        end
    end
end

"""
    tar_cache_info(; pipeline = nothing, store = nothing, cache = nothing,
                   cache_dir = nothing)

Return summary statistics for the local cache:
`(; path, targets, actions, blobs, bytes)`.
"""
function tar_cache_info(;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    cache::Union{Nothing, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    s = as_store(store === nothing ? store_of(pipeline) : store)
    return cache_info(maintenance_cache(s; cache, cache_dir))
end

"""
    tar_cache_clear(; pipeline = nothing, store = nothing, cache = nothing,
                    cache_dir = nothing, ask = true, input = stdin, io = stdout)

Delete all entries and blobs in the historical cache without touching the active
store (`meta/` and `objects/`). Asks for confirmation unless `ask = false`.
Returns whether the cache was cleared.
"""
function tar_cache_clear(;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    cache::Union{Nothing, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    ask::Bool = true,
    input::IO = stdin,
    io::IO = stdout,
)
    s = as_store(store === nothing ? store_of(pipeline) : store)
    c = maintenance_cache(s; cache, cache_dir)
    return with_store_lock(s, "tar_cache_clear") do
        with_cache_lock(c, "tar_cache_clear") do
            (!ask || confirm("Clear the cache at $(cache_description(c))?"; input, io)) || return false
            cache_clear(c)
            return true
        end
    end
end

"""
    RestoreSummary

Outcome of [`tar_restore`](@ref): targets `restored` from the cache, targets
already up to date (`skipped`), and outdated targets with no cache entry
(`uncached`, as `(; name, reason)` pairs), each in build order.
"""
struct RestoreSummary
    restored::Vector{Symbol}
    skipped::Vector{Symbol}
    uncached::Vector{NamedTuple{(:name, :reason), Tuple{Symbol, Symbol}}}
end
RestoreSummary() = RestoreSummary(
    Symbol[],
    Symbol[],
    NamedTuple{(:name, :reason), Tuple{Symbol, Symbol}}[],
)

function Base.show(io::IO, s::RestoreSummary)
    print(
        io,
        "RestoreSummary(restored = ",
        s.restored,
        ", skipped = ",
        s.skipped,
        isempty(s.uncached) ? "" : ", uncached = " * string(s.uncached),
        ")",
    )
end

function restore_pattern_elements(store::Store, up::Target, t::Target)
    record = read_meta(store, up.name)
    record === nothing && return nothing
    if up.pattern !== nothing
        return [
            PatternElement(id, h)
            for (id, h) in zip(record.branches, record.branch_hashes)
        ]
    end
    hashes = if is_external(up)
        record.file_scalar && return nothing
        file_element_hashes(record)
    elseif record.elements_recorded
        record.element_hashes
    else
        has_object(store, up.name) || return nothing
        hs = element_hashes(read_object(store, up.name))::Vector{String}
        write_meta(
            store,
            up.name,
            update(record; element_hashes = hs, elements_recorded = true),
        )
        hs
    end
    return [PatternElement(id, h) for (id, h) in zip(branch_ids(hashes), hashes)]
end

function restore_pattern_branches(p::Pipeline, store::Store, t::Target)
    cache_els = Dict{Symbol, Vector{PatternElement}}()
    for name in pattern_names(t.pattern)
        els = restore_pattern_elements(store, get_target(p, name), t)
        els === nothing && return nothing
        cache_els[name] = els
    end
    combos = select_combinations(t.pattern, name -> cache_els[name], resolve_seed(p, t))
    if all(c -> length(c) == 1, combos)
        return [Branch(only(c).element.id, only(c).element.hash, c) for c in combos]
    end
    hashes = disambiguate([
        canonical_hash(Tuple(pick.element.hash for pick in c))
        for c in combos
    ])
    return [Branch(id, h, c) for (id, h, c) in zip(branch_ids(hashes), hashes, combos)]
end

function restore_branch_dep_hashes(
    t::Target,
    b::Branch,
    dep_hashes::AbstractDict{Symbol, String},
)
    function dep_hash(d)
        hashes = [pick.element.hash for pick in b.picks if pick.name == d]
        isempty(hashes) && return dep_hashes[d]
        return length(hashes) == 1 ? only(hashes) : canonical_hash(Tuple(hashes))
    end
    return Dict{Symbol, String}(d => dep_hash(d) for d in t.deps)
end

function restore_branching_from_cache!(
    p::Pipeline,
    store::Store,
    cache::Cache,
    t::Target,
    cmd::CommandHash,
    code::AbstractString,
    dep_hashes::AbstractDict{Symbol, String},
    parent_ah::AbstractString,
    parent_rec::Record;
    now::Dates.DateTime = Dates.now(Dates.UTC),
)
    elements = restore_pattern_branches(p, store, t)
    elements === nothing && return false
    [el.id for el in elements] == parent_rec.branches || return false
    branch_plans = Tuple{String, String, Record}[]
    for (el, expected_hash) in zip(elements, parent_rec.branch_hashes)
        key = "$(t.name)/$(el.id)"
        b_deps = restore_branch_dep_hashes(t, el, dep_hashes)
        b_seed = seed_string(resolve_seed(p, t, key))
        b_ah = action_hash(t, cmd, code, b_deps; seed = b_seed, key)
        b_rec = lookup_cached(cache, t, b_ah; key, now)
        (b_rec !== nothing && b_rec.value_hash == expected_hash) || return false
        push!(branch_plans, (key, b_ah, b_rec))
    end
    for (key, b_ah, b_rec) in branch_plans
        restore_object_from_cache!(store, cache, key, b_ah, b_rec; now) || return false
    end
    write_meta(store, t.name, update(parent_rec; object_signature = ""))
    prune_branches!(store, t.name, parent_rec.branches)
    cache_touch(cache, t.name, parent_ah; now)
    return true
end

"""
    tar_restore(p::Pipeline; names = nothing, store = default_store_path(),
                root = nothing, cache = nothing, cache_dir = nothing,
                io = stdout) -> RestoreSummary

Restore every outdated target of `p` (or of `names` and their ancestors) that
has a matching entry in the cache, without running any target functions. Returns
a [`RestoreSummary`](@ref) listing targets `restored`, already up to date
(`skipped`), and still `uncached`.

If caching is disabled or a cached entry has been pruned, affected targets are
reported in `uncached` and left untouched.
"""
function tar_restore(
    p::Pipeline;
    names = nothing,
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    cache::Union{Nothing, Bool, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    io::IO = stdout,
)
    return Base.invokelatest(restore_pipeline, p; names, store, root, cache, cache_dir, io)
end

function restore_pipeline(
    p::Pipeline;
    names = nothing,
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    cache::Union{Nothing, Bool, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    io::IO = stdout,
)
    rootdir = something(root, project_root())
    s = store isa Store ? store : open_store(store)
    c = open_cache(s; cache, cache_dir)
    return with_store_lock(s, "tar_restore") do
        selected = selected_order(p, names)
        invalidated = invalidated_targets(s)
        discovery = Discovery(user_roots(rootdir, p.track))
        summary = RestoreSummary()
        known_hashes = Dict{Symbol, String}()
        uncached_set = Set{Symbol}()
        for name in selected
            t = get_target(p, name)
            if any(d -> d in uncached_set, t.deps)
                push!(uncached_set, name)
                push!(summary.uncached, (; name, reason = :upstream_outdated))
                continue
            end
            dep_hashes = Dict{Symbol, String}(
                d => get(known_hashes, d, stored_value_hash(s, d))
                for d in t.deps
            )
            cmd = command_hash(t)
            code = code_hash(discovery, t)
            seed_str = seed_string(resolve_seed(p, t))
            reason = outdated_reason(
                s,
                t,
                cmd,
                code,
                dep_hashes;
                seed = seed_str,
                root = rootdir,
                refresh_signatures = true,
            )
            if reason === nothing
                known_hashes[name] = stored_value_hash(s, name)
                push!(summary.skipped, name)
                continue
            end
            restored_ok = false
            if c !== nothing && !(name in invalidated) && can_read_cache(t, cmd, reason)
                ah = action_hash(t, cmd, code, dep_hashes; seed = seed_str)
                cached = lookup_cached(c, t, ah)
                if cached !== nothing
                    restored_ok = if t.pattern !== nothing
                        restore_branching_from_cache!(
                            p,
                            s,
                            c,
                            t,
                            cmd,
                            code,
                            dep_hashes,
                            ah,
                            cached,
                        )
                    else
                        restore_object_from_cache!(s, c, name, ah, cached)
                    end
                    if restored_ok
                        known_hashes[name] = cached.value_hash
                        push!(summary.restored, name)
                        println(io, styled"{info:↺ $name (cached)}")
                    end
                end
            end
            if !restored_ok
                push!(uncached_set, name)
                push!(summary.uncached, (; name, reason))
            end
        end
        return summary
    end
end

"""
    tar_restore(; pipeline = nothing, script = nothing, store = nothing,
                root = nothing, kwargs...) -> RestoreSummary

Restore cached targets for a pipeline loaded from its script: `pipeline` names
it, `script` gives its script, and without either it is the current pipeline.
"""
function tar_restore(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    kwargs...,
)
    chosen = load_chosen(; pipeline, script, store, root)
    return tar_restore(chosen.pipeline; store = chosen.store, root, kwargs...)
end

## Tests

@testitem "cache preferences default to opt-in and validate values" begin
    using Archer:
        cache_preference,
        cache_dir_preference,
        cache_keep_last_preference,
        open_cache,
        open_store,
        LocalCache
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        @test cache_preference() === false
        @test cache_keep_last_preference() === nothing
        @test cache_dir_preference(s) == joinpath(s.root, "cache")
        @test open_cache(s) === nothing
        @test open_cache(s; cache = true) == LocalCache(joinpath(s.root, "cache"))
        @test open_cache(s; cache = false) === nothing

        pref_dir = mktempdir()
        write(
            joinpath(pref_dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        custom_cache = joinpath(dir, "shared_cache")
        write(
            joinpath(pref_dir, "LocalPreferences.toml"),
            "[Archer]\ncache = true\ncache_dir = $(repr(custom_cache))\ncache_keep_last = 4\n",
        )
        pushfirst!(LOAD_PATH, pref_dir)
        try
            @test cache_preference() === true
            @test cache_dir_preference(s) == custom_cache
            @test cache_keep_last_preference() == 4
            @test open_cache(s) == LocalCache(custom_cache)
            @test open_cache(s; cache = false) === nothing

            write(
                joinpath(pref_dir, "LocalPreferences.toml"),
                "[Archer]\ncache = \"yes\"\n",
            )
            @test_throws "the `cache` preference of Archer" cache_preference()

            write(
                joinpath(pref_dir, "LocalPreferences.toml"),
                "[Archer]\ncache_keep_last = -1\n",
            )
            @test_throws "the `cache_keep_last` preference of Archer" cache_keep_last_preference()

            write(
                joinpath(pref_dir, "LocalPreferences.toml"),
                "[Archer]\ncache_keep_last = true\n",
            )
            @test_throws "the `cache_keep_last` preference of Archer" cache_keep_last_preference()
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "LocalCache stores, looks up, restores, touches, and prunes by LRU" setup = [
    JETChecks,
] begin
    using Dates
    using Archer:
        LocalCache,
        open_store,
        write_object,
        write_meta,
        read_object,
        read_meta,
        object_signature,
        hash_file,
        Record,
        CommandHash,
        action_hash,
        cacheable,
        cache_store_object!,
        cache_lookup,
        cache_touch,
        restore_object_from_cache!,
        blob_path,
        format_fields
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        c = LocalCache(joinpath(s.root, "cache"))
        t = target(:model, clean -> clean)
        @test cacheable(t, CommandHash("c1", :source))
        @test !cacheable(
            target(:f, () -> "a.txt"; format = :file),
            CommandHash("c1", :source),
        )
        @test !cacheable(
            target(:u, () -> "https://x"; format = :url),
            CommandHash("c1", :source),
        )
        @test !cacheable(target(:a, () -> 1; cue = :always), CommandHash("c1", :source))
        @test !cacheable(
            target(:fc, () -> 1; cue = cue_force(true)),
            CommandHash("c1", :source),
        )

        # Write and cache three versions at distinct timestamps
        hashes = String[]
        vhashes = String[]
        for i in 1:3
            path = write_object(s, :model, i * 100)
            vh = hash_file(path)
            rec = Record(;
                command_hash = "c$i",
                code_hash = "k1",
                dep_hashes = Dict("clean" => "d1"),
                value_hash = vh,
                object_signature = object_signature(path),
                built_at = string(DateTime(2025, 1, i)),
                format_fields(t)...,
            )
            write_meta(s, :model, rec)
            ah = action_hash(
                t,
                CommandHash("c$i", :source),
                "k1",
                Dict(:clean => "d1");
                seed = "",
            )
            push!(hashes, ah)
            push!(vhashes, vh)
            cache_store_object!(s, c, :model, ah, rec; now = DateTime(2025, 1, i))
        end

        @test_call cache_lookup(c, :model, hashes[1])
        info = tar_cache_info(; store = s)
        @test info.targets == 1 && info.actions == 3 && info.blobs == 3 && info.bytes > 0

        # Active store currently holds version 3; restore version 1 from cache
        rec1 = cache_lookup(c, :model, hashes[1])
        @test rec1 !== nothing && rec1.value_hash == vhashes[1]
        @test restore_object_from_cache!(
            s,
            c,
            :model,
            hashes[1],
            rec1;
            now = DateTime(2025, 1, 10),
        )
        @test read_object(s, :model) == 100
        @test read_meta(s, :model).value_hash == vhashes[1]

        # Touching version 1 on restore made it the most recently used (Jan 10),
        # followed by version 3 (Jan 3), then version 2 (Jan 2).
        dry = tar_cache_prune(; store = s, keep_last = 2, dry_run = true)
        @test dry.actions_removed == 1 && dry.blobs_removed == 1 && dry.dry_run
        @test cache_lookup(c, :model, hashes[2]) !== nothing # dry run left it

        res = tar_cache_prune(; store = s, keep_last = 2)
        @test res.actions_removed == 1 && res.blobs_removed == 1 && !res.dry_run
        @test cache_lookup(c, :model, hashes[1]) !== nothing # kept (most recently used)
        @test cache_lookup(c, :model, hashes[3]) !== nothing # kept
        @test cache_lookup(c, :model, hashes[2]) === nothing # evicted

        # Deleting a blob turns lookup into a clean cache miss
        rm(blob_path(c, vhashes[3], "jld2"))
        @test cache_lookup(c, :model, hashes[3]) === nothing

        # Clearing cache leaves active store intact
        @test tar_cache_clear(; store = s, ask = false)
        @test tar_cache_info(; store = s).actions == 0
        @test tar_cache_info(; store = s).blobs == 0
        @test read_object(s, :model) == 100
    end
end

@testitem "tar_make and tar_outdated restore reverted and branched pipelines from cache" setup = [
    SourceFixtures,
] begin
    code(clean, plot) = """
    p = tar_pipeline(
        target(:raw, () -> 10),
        target(:clean, raw -> $clean),
        target(:model, clean -> clean * 2),
        target(:plot, model -> $plot),
    )
    """
    mktempdir() do dir
        # Commit C1 on main
        c1 = code("raw + 1", "model + 100")
        s1 = build_source(c1, dir; cache = true)
        @test s1.built == [:raw, :clean, :model, :plot]
        @test isempty(s1.restored)
        @test read_values(dir, :clean, :model, :plot) == (11, 22, 122)

        # Commit C2 on main: edit clean
        c2 = code("raw + 5", "model + 100")
        s2 = build_source(c2, dir; cache = true)
        @test s2.built == [:clean, :model, :plot]
        @test s2.skipped == [:raw]
        @test read_values(dir, :clean, :model, :plot) == (15, 30, 130)

        # Revert to C1: tar_outdated sees entire chain as :cached
        out_c1 = outdated_source(c1, dir; cache = true)
        @test out_c1 ==
            [
                (name = :clean, reason = :cached),
                (name = :model, reason = :cached),
                (name = :plot, reason = :cached),
            ]

        # Branch off C1 with a brand-new edit to plot (C3):
        # clean and model are :cached; plot is :code_changed/:command_changed
        c3 = code("raw + 1", "model + 999")
        out_c3 = outdated_source(c3, dir; cache = true)
        @test out_c3[1] == (name = :clean, reason = :cached)
        @test out_c3[2] == (name = :model, reason = :cached)
        @test out_c3[3].name == :plot && out_c3[3].reason != :cached

        s3 = build_source(c3, dir; cache = true)
        @test s3.skipped == [:raw]
        @test s3.restored == [:clean, :model]
        @test s3.built == [:plot]
        @test read_values(dir, :clean, :model, :plot) == (11, 22, 1021)

        # Switching back to C2 restores all three without rebuilding anything
        s_back = build_source(c2, dir; cache = true)
        @test isempty(s_back.built)
        @test s_back.restored == [:clean, :model, :plot]
        @test s_back.skipped == [:raw]
        @test read_values(dir, :clean, :model, :plot) == (15, 30, 130)
    end
end

@testitem "force and tar_invalidate bypass cache reads; pruned cache falls back to rebuild" setup = [
    SourceFixtures,
] begin
    code(x) = """
    p = tar_pipeline(
        target(:a, () -> $x),
        target(:b, a -> a * 10),
    )
    """
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        build_source(code(1), dir; cache = true)
        build_source(code(2), dir; cache = true)

        # force = true rebuilds even when cached
        sf = build_source(code(1), dir; cache = true, force = true)
        @test sf.built == [:a, :b] && isempty(sf.restored)

        # tar_invalidate bypasses cache on next build, then clears invalidated flag
        tar_invalidate(; names = :a, store)
        @test outdated_source(code(1), dir; cache = true)[1] ==
            (name = :a, reason = :missing)
        si = build_source(code(1), dir; cache = true)
        @test si.built == [:a] && si.skipped == [:b] # early cutoff skips b

        # After pruning cache completely (keep_last = 0), reverting cleanly rebuilds
        tar_cache_prune(; store, keep_last = 0)
        @test outdated_source(code(2), dir; cache = true) ==
            [
                (name = :a, reason = :command_changed),
                (name = :b, reason = :upstream_outdated),
            ]
        sr = build_source(code(2), dir; cache = true)
        @test sr.built == [:a, :b] && isempty(sr.restored)
        @test read_values(dir, :a, :b) == (2, 20)
    end
end

@testitem "file targets are not cached, but reverting input files restores downstream targets" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        data_file = joinpath(dir, "input.txt")
        code = """
        p = tar_pipeline(
            target(:input, () -> "input.txt"; format = :file),
            target(:parsed, input -> parse(Int, read(input, String)) * 2),
            target(:out, parsed -> (write("out.txt", string(parsed)); "out.txt"); format = :file),
        )
        """
        write(data_file, "10")
        build_source(code, dir; cache = true)
        @test read_values(dir, :parsed) == (20,)
        # Only `:parsed` is stored in cache (not :input or :out)
        @test tar_cache_info(; store = joinpath(dir, "_targets")).targets == 1

        write(data_file, "25")
        build_source(code, dir; cache = true)
        @test read_values(dir, :parsed) == (50,)

        # Revert input file back to "10": :input re-hashes, :parsed restores from cache, :out rewrites
        write(data_file, "10")
        s = build_source(code, dir; cache = true)
        @test s.restored == [:parsed]
        @test s.built == [:input, :out]
        @test read_values(dir, :parsed) == (20,)
        @test read(joinpath(dir, "out.txt"), String) == "20"
    end
end

@testitem "dynamic branching targets restore from cache and survive partial branch pruning" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        c1 = grid_code(; elements = "[1, 2, 3]", fit = "g * 10 + offset")
        c2 = grid_code(; elements = "[1, 2, 3]", fit = "g * 20 + offset")

        build_source(c1, dir; cache = true)
        @test read_values(dir, :summary) == (75,)

        build_source(c2, dir; cache = true)
        @test read_values(dir, :summary) == (135,)

        # Revert to c1: tar_outdated sees fits and summary as :cached
        out = outdated_source(c1, dir; cache = true)
        @test out == [(name = :fits, reason = :cached), (name = :summary, reason = :cached)]

        # tar_make restores all branches and summary without rebuilding
        s = build_source(c1, dir; cache = true)
        @test isempty(s.built)
        @test s.restored == [:fits, :summary]
        @test read_values(dir, :fits, :summary) == ([15, 25, 35], 75)

        # Delete one branch blob of c2 from cache: reverting to c2 restores 2 branches, builds 1
        build_source(c2, dir; cache = true)
        fits_rec_c2 = Archer.read_meta(Archer.open_store(store), :fits)
        c2_blob = Archer.blob_path(
            LocalCache(joinpath(store, "cache")),
            fits_rec_c2.branch_hashes[1],
            "jld2",
        )
        build_source(c1, dir; cache = true) # active store is back on c1
        rm(c2_blob)                         # remove one c2 branch blob
        s_partial = build_source(c2, dir; cache = true)
        @test s_partial.built == [:fits]
        @test length(s_partial.branches[:fits]) == 1 # only the missing branch rebuilt
        @test s_partial.restored ==
            [:summary] # summary still hit cache via deterministic value_hash!
        @test read_values(dir, :summary) == (135,)
    end
end

@testitem "tar_make auto-prunes cache when cache_keep_last preference is set" setup = [
    SourceFixtures,
] begin
    code(x) = """
    p = tar_pipeline(
        target(:a, () -> $x),
    )
    """
    mktempdir() do dir
        pref_dir = mktempdir()
        write(
            joinpath(pref_dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        write(
            joinpath(pref_dir, "LocalPreferences.toml"),
            "[Archer]\ncache = true\ncache_keep_last = 2\n",
        )
        pushfirst!(LOAD_PATH, pref_dir)
        try
            for x in 1:4
                build_source(code(x), dir)
            end
            info = tar_cache_info(; store = joinpath(dir, "_targets"))
            @test info.actions == 2
            @test info.blobs == 2
            # Versions 3 and 4 survive; version 1 was pruned
            @test outdated_source(code(3), dir) == [(name = :a, reason = :cached)]
            @test outdated_source(code(1), dir) == [(name = :a, reason = :command_changed)]
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "tar_restore restores cached targets without executing uncached ones" setup = [
    SourceFixtures,
    BranchFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        ran = joinpath(dir, "ran.txt")
        code(clean, plot) = """
        p = tar_pipeline(
            target(:raw, () -> 10),
            target(:clean, raw -> $clean),
            target(:model, clean -> clean * 2),
            target(:plot, model -> (write($(repr(ran)), "ran"); $plot)),
        )
        """
        c1 = code("raw + 1", "model + 100")
        c2 = code("raw + 5", "model + 100")
        c3 = code("raw + 1", "model + 999")

        build_source(c1, dir; cache = true)
        build_source(c2, dir; cache = true)
        rm(ran; force = true)

        # Branch off C1 with edited plot (C3): tar_restore restores clean + model,
        # never executes plot, and reports plot as uncached
        m3, _ = load_source(c3; dir)
        p3 = Base.invokelatest(getproperty, m3, :p)
        res = tar_restore(p3; store, root = dir, cache = true, io = devnull)
        @test_call tar_restore(p3; store, root = dir, cache = true, io = devnull)
        @test res isa RestoreSummary
        @test res.skipped == [:raw]
        @test res.restored == [:clean, :model]
        @test length(res.uncached) == 1 && res.uncached[1].name == :plot
        @test !isfile(ran) # plot was NOT executed
        @test tar_read(:clean; store) == 11
        @test tar_read(:model; store) == 22

        # Now tar_make only builds plot
        s3 = tar_make(p3; store, root = dir, cache = true, io = devnull)
        @test s3.built == [:plot]
        @test s3.skipped == [:raw, :clean, :model]
        @test isempty(s3.restored)
        @test isfile(ran)

        # Script-based tar_restore restores C2 completely
        script = joinpath(dir, "_targets.jl")
        write(script, c2 * "\np\n")
        res2 = tar_restore(; script, store, root = dir, cache = true, io = devnull)
        @test res2.restored == [:clean, :model, :plot]
        @test res2.skipped == [:raw]
        @test isempty(res2.uncached)
        @test tar_read(:plot; store, script) == 130

        # Pruned cache degrades cleanly
        tar_cache_prune(; store, keep_last = 0)
        m1, _ = load_source(c1; dir)
        p1 = Base.invokelatest(getproperty, m1, :p)
        res_empty = tar_restore(p1; store, root = dir, cache = true, io = devnull)
        @test isempty(res_empty.restored)
        @test map(r -> r.name, res_empty.uncached) == [:clean, :model, :plot]
    end
end

@testitem "tar_restore restores dynamic branching targets so tar_make skips them" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        c1 = grid_code(; elements = "[1, 2, 3]", fit = "g * 10 + offset")
        c2 = grid_code(; elements = "[1, 2, 3]", fit = "g * 20 + offset")

        build_source(c1, dir; cache = true)
        build_source(c2, dir; cache = true)

        m1, _ = load_source(c1; dir)
        p1 = Base.invokelatest(getproperty, m1, :p)
        res = tar_restore(p1; store, root = dir, cache = true, io = devnull)
        @test res.restored == [:fits, :summary]
        @test res.skipped == [:offset, :grid]
        @test isempty(res.uncached)
        @test tar_read(:fits; store) == [15, 25, 35]
        @test tar_read(:summary; store) == 75

        # Subsequent tar_make skips every branch and target
        sm = tar_make(p1; store, root = dir, cache = true, io = devnull)
        @test isempty(sm.built) && isempty(sm.restored)
        @test sm.skipped == [:offset, :grid, :fits, :summary]
    end
end
