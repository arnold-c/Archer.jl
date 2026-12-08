"""
    outdated_reason(store, t, cmd, code, dep_hashes; seed, forced = false,
                    root = nothing, key = t.name, refresh_signatures = false)

Why target `t` must be rebuilt, or `nothing` if it is up to date. The first rule
that applies wins, so the reason is meaningful in logs and in `tar_outdated()`.
`cmd` and `code` are the target's current command and code hashes, and
`dep_hashes` maps each upstream name to its current value hash, and `seed` is
the recorded form of the seed it would run with ([`seed_string`](@ref)).

`now` is the clock for `cue_age` (a parameter so tests can set it). With
`refresh_signatures` (as in a build), a record whose object has a new
signature but the same contents, as in a copied store, is rewritten with the
new signature, so the next check is cheap again.

Reasons, in order: `:forced`, `:always`, `:condition`, `:no_source`, `:errored`
(the last build failed, whether or not an earlier value is stored), `:missing`,
`:object_changed` (the object is not the one the record describes, as after an
interrupt between writing them), `:expired`,
`:julia_version_changed`, `:command_changed`, `:seed_changed`, `:format_changed`,
`:code_changed`, `:deps_changed`,
`:upstream_changed`, `:import_changed` (a document's read of another pipeline's
target changed there), `:file_changed`, `:url_changed`. An import is
`:import_missing` (its source is not recorded, or failed), `:missing` or
`:import_changed`. File targets are re-checked on every call
(`root` locates their files). `key` is where the record lives: `t.name`, or
`"name/id"` for one branch of a branching target (a branching target as a whole
is outdated if any recorded branch object is missing): a missing file makes them `:missing`, and changed
contents `:file_changed`.
"""
function outdated_reason(
    store::Store,
    t::Target,
    cmd::CommandHash,
    code::AbstractString,
    dep_hashes::AbstractDict{Symbol, String};
    seed::AbstractString,
    forced::Bool = false,
    root::Union{Nothing, AbstractString} = nothing,
    key = t.name,
    now::Dates.DateTime = Dates.now(Dates.UTC),
    refresh_signatures::Bool = false,
)
    is_import(t) && return import_reason(store, t, something(root, project_root()))
    forced && return :forced
    t.cue == :always && return :always
    t.cue isa ForceCue && t.cue.condition && return :condition
    cmd.hash === nothing && return :no_source
    record = read_meta(store, key)
    stored = if t.format == :url
        record !== nothing
    elseif t.format == :file
        record !== nothing && files_exist(file_root(root), record)
    elseif t.pattern !== nothing && key == t.name
        # a branching target, not one branch
        record !== nothing && all(id -> has_object(store, "$(t.name)/$id"), record.branches)
    else
        has_object(store, key)
    end
    # objects in a format tied to the Julia version cannot be read after an
    # upgrade; without a record (e.g. after tar_invalidate) the version is unknown
    if stored && !is_external(t) && version_bound(resolve_format(t.format))
        stored = record !== nothing && record.julia_version == string(VERSION)
    end
    t.cue == :never && stored && return nothing
    record === nothing || isempty(record.error) || return :errored
    (record === nothing || !stored) && return :missing
    object_changed(
        store,
        key,
        record;
        refresh = refresh_signatures,
    ) && return :object_changed
    expired(t.cue, record.built_at, now) && return :expired
    record.hash_source == "lowered" &&
        record.julia_version != string(VERSION) && return :julia_version_changed
    if checks(t.cue, :command)
        record.command_hash == cmd.hash || return :command_changed
        record.seed == seed || return :seed_changed
    end
    same_format(record, t) || return :format_changed
    checks(t.cue, :code) && record.code_hash != code && return :code_changed
    if checks(t.cue, :depend)
        Set(keys(record.dep_hashes)) == Set(string.(t.deps)) || return :deps_changed
        for d in t.deps
            record.dep_hashes[string(d)] == dep_hashes[d] || return :upstream_changed
        end
        # a report's reads of other pipelines' targets
        imports_changed(
            t,
            record,
            something(root, project_root()),
        ) && return :import_changed
    end
    checks(t.cue, :file) || return nothing
    if t.format == :url
        url_state(record).value_hash == record.value_hash || return :url_changed
    elseif t.format == :file
        file_state(file_root(root), record).value_hash ==
            record.value_hash || return :file_changed
    end
    return nothing
end

"""
Whether `key`'s object is not the one its record was written for. A changed
signature alone is not enough (copying a store changes it): the object's
contents must differ from the recorded value hash too. If they do not, and
`refresh`, the record keeps the new signature.
"""
function object_changed(store::Store, key, record::Record; refresh::Bool = false)
    isempty(record.object_signature) && return false # recorded before signatures
    path = find_object(store, key)
    path === nothing && return false
    signature = object_signature(path)
    signature == record.object_signature && return false
    hash_file(path) == record.value_hash || return true
    refresh && write_meta(store, key, update(record; object_signature = signature))
    return false
end

"Value hash of an up-to-date target: from its record, or from its object if it has none. (For a file target the record's hash equals the files' current hash, or it would not be up to date.)"
function stored_value_hash(store::Store, key)
    record = read_meta(store, key)
    record === nothing || return record.value_hash
    return hash_file(something(find_object(store, key), object_path(store, key)))
end

"Shared target evaluation used by both `tar_outdated` and `tar_restore`."
function evaluate_target_status(
    p::Pipeline,
    s::Store,
    c::Union{Nothing, Cache},
    discovery::Discovery,
    invalidated::AbstractSet{Symbol},
    rootdir::AbstractString,
    t::Target,
    known_hashes::AbstractDict{Symbol, String};
    refresh_signatures::Bool = false,
)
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
        refresh_signatures,
    )
    if reason === nothing
        return (;
            reason = nothing,
            value_hash = stored_value_hash(s, t.name),
            cached = nothing,
            cmd,
            code,
            dep_hashes,
        )
    end
    cached = nothing
    if c !== nothing && !(t.name in invalidated) && can_read_cache(t, cmd, reason)
        ah = action_hash(t, cmd, code, dep_hashes; seed = seed_str)
        rec = lookup_cached(c, t, ah)
        rec === nothing || (cached = (ah, rec))
    end
    return (; reason, value_hash = "", cached, cmd, code, dep_hashes)
end

"""
    tar_outdated(p::Pipeline; names = nothing, store = default_store_path(), root = nothing,
                 cache = nothing, cache_dir = nothing)

Targets that a build would have to rebuild, with the reason for each, as a vector
of `(; name, reason)` in build order. Conservative: without building, it cannot
know whether a rebuilt upstream will produce the same value, so every descendant
of an outdated target is reported as `:upstream_outdated` (a real build may still
skip some of them through early cutoff). With the historical cache on (`cache`,
as in [`tar_make`](@ref)), a target a build would restore from it is `:cached`.
`tar_outdated()` with no argument loads the current pipeline's script.
"""
function tar_outdated(
    p::Pipeline;
    names = nothing,
    store::Union{Store, AbstractString} = default_store_path(),
    root::Union{Nothing, AbstractString} = nothing,
    cache::Union{Nothing, Bool, Cache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    s = as_store(store)
    c = open_cache(s; cache, cache_dir)
    invalidated = invalidated_targets(s)
    rootdir = something(root, project_root())
    discovery = Discovery(user_roots(rootdir, p.track))
    outdated = Dict{Symbol, Symbol}()
    known_hashes = Dict{Symbol, String}()
    result = NamedTuple{(:name, :reason), Tuple{Symbol, Symbol}}[]
    for name in selected_order(p, names)
        t = get_target(p, name)
        reason = if any(d -> haskey(outdated, d) && !haskey(known_hashes, d), t.deps)
            :upstream_outdated
        else
            status = evaluate_target_status(
                p,
                s,
                c,
                discovery,
                invalidated,
                rootdir,
                t,
                known_hashes,
            )
            if status.reason === nothing
                known_hashes[name] = status.value_hash
                nothing
            elseif status.cached !== nothing
                known_hashes[name] = status.cached[2].value_hash
                :cached
            else
                status.reason
            end
        end
        reason === nothing && continue
        outdated[name] = reason
        push!(result, (; name, reason))
    end
    return result
end

"""
    tar_outdated(; pipeline = nothing, script = nothing, store = nothing, kwargs...)

`tar_outdated` of a pipeline: `pipeline` names it, `script` gives its script,
and without either it is the current pipeline (see [`tar_make`](@ref)); its
store is the pipeline's unless `store` is given.
"""
tar_outdated(; kwargs...) = on_chosen(tar_outdated; kwargs...)

@testitem "a record that no longer describes its object is :object_changed" begin
    using Archer:
        outdated_reason,
        open_store,
        write_object,
        write_meta,
        Record,
        CommandHash,
        object_signature,
        hash_file,
        update,
        read_meta,
        find_object
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        t = target(:u, () -> 1)
        reason(; kwargs...) = outdated_reason(
            s,
            t,
            CommandHash("c", :source),
            "k",
            Dict{Symbol, String}();
            seed = "",
            kwargs...,
        )
        recorded_signature() = read_meta(s, :u).object_signature
        path = write_object(s, :u, 1)
        good = Record(
            command_hash = "c",
            code_hash = "k",
            value_hash = hash_file(path),
            object_signature = object_signature(path),
        )
        write_meta(s, :u, good)
        @test reason() === nothing
        write_object(s, :u, 1) # rewritten with the same contents, as in a copied store
        @test reason() === nothing
        @test recorded_signature() == good.object_signature # only a build refreshes it
        @test reason(; refresh_signatures = true) === nothing
        @test recorded_signature() == object_signature(find_object(s, :u))
        write_meta(s, :u, good)
        write_object(s, :u, 2) # a rebuild wrote its object, then was interrupted
        @test reason() == :object_changed
        @test reason(; refresh_signatures = true) == :object_changed
        write_meta(s, :u, update(good; object_signature = "")) # a record from before
        @test reason() === nothing
    end
end

@testitem "a copied store is up to date and keeps its new object signatures" begin
    using Archer: open_store, read_meta, find_object, object_signature, meta_keys
    p = tar_pipeline(
        target(:a, () -> 1),
        target(:grid, () -> [1, 2]),
        target(:each, grid -> grid * 10; pattern = :grid),
        target(:total, (a, each) -> a + sum(each)),
    )
    mktempdir() do dir
        build(store) = tar_make(p; store, root = dir, io = devnull)
        original = joinpath(dir, "_targets")
        build(original)
        copied = joinpath(dir, "copied")
        cp(original, copied) # new inodes and modification times
        s = open_store(copied)
        current(key) = object_signature(find_object(s, key))
        stale = [k for k in meta_keys(s) if find_object(s, k) !== nothing]
        @test any(k -> read_meta(s, k).object_signature != current(k), stale)
        @test isempty(build(copied).built)
        @test all(k -> read_meta(s, k).object_signature == current(k), stale)
    end
end

@testitem "outdated_reason reports the first applicable reason" begin
    using Archer:
        outdated_reason,
        open_store,
        write_object,
        write_meta,
        Record,
        CommandHash,
        command_hash,
        update,
        delete_object
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        t = target(:m, clean -> clean)
        cmd = CommandHash("c1", :source)
        deps = Dict(:clean => "h1")
        reason(; kw...) = outdated_reason(s, t, cmd, "k1", deps; seed = "", kw...)

        @test reason() == :missing # nothing stored
        write_object(s, :m, 1)
        @test reason() == :missing # object but no record
        good = Record(
            command_hash = "c1",
            code_hash = "k1",
            dep_hashes = Dict("clean" => "h1"),
            value_hash = "v",
        )
        write_meta(s, :m, good)
        @test reason() === nothing
        @test reason(; forced = true) == :forced

        write_meta(s, :m, update(good; error = "boom"))
        @test reason() == :errored
        delete_object(s, :m) # failed without ever storing a value
        @test reason() == :errored
        write_object(s, :m, 1)
        write_meta(s, :m, update(good; command_hash = "other"))
        @test reason() == :command_changed
        write_meta(s, :m, update(good; seed = "1"))
        @test reason() == :seed_changed
        write_meta(s, :m, update(good; code_hash = "other"))
        @test reason() == :code_changed
        write_meta(s, :m, update(good; dep_hashes = Dict("other" => "h1")))
        @test reason() == :deps_changed
        write_meta(s, :m, update(good; dep_hashes = Dict("clean" => "h2")))
        @test reason() == :upstream_changed
        write_meta(s, :m, update(good; hash_source = "lowered", julia_version = "0.0.1"))
        @test reason() == :julia_version_changed

        write_meta(s, :m, good)
        @test outdated_reason(
            s,
            t,
            CommandHash(nothing, :unknown),
            "k1",
            deps;
            seed = "",
        ) ==
            :no_source
        always = target(:m, clean -> 1; cue = :always)
        @test outdated_reason(s, always, cmd, "k1", deps; seed = "") == :always
        write_meta(s, :m, update(good; command_hash = "other"))
        never = target(:m, clean -> 1; cue = :never)
        @test outdated_reason(s, never, cmd, "k1", deps; seed = "") === nothing
    end
end

@testitem "property: a build interrupted between object and record is repaired by the next" tags = [
    :verification,
] setup = [Properties, Schedules] begin
    using Archer:
        FAULT,
        open_store,
        read_meta,
        meta_keys,
        find_object,
        object_files,
        read_object,
        hash_file

    # A different value on every build, like a threaded floating-point reduction.
    # The clock, not a global counter: code discovery may hash globals a target
    # reaches, which would make the target outdated on every run and hide the bug.
    noisy() = Int(time_ns() % 1_000_003)
    spec_target = @composed (
        back = Data.Vectors(Data.Integers(1, 3); max_size = 2),
        noisy = Data.Booleans(),
    ) -> (; back, noisy)
    dep_indices(i, s) = sort!(unique(i - k for k in s.back if k < i))
    name(i) = Symbol(:t, i)

    """
    The drawn targets, plus a noisy branching target and its consumer if
    `branching`, all stored in `format` if one is given.
    """
    function pipeline(spec, branching, format)
        fmt = format === nothing ? (;) : (; format)
        plain = (
            target(
                name(i),
                (xs...) -> (s.noisy ? noisy() : i) + sum(xs; init = 0);
                deps = name.(dep_indices(i, s)),
                fmt...,
            )
            for (i, s) in enumerate(spec)
        )
        branches = (
            target(:grid, () -> [1, 2, 3]; fmt...),
            target(:each, grid -> grid + noisy(); pattern = :grid, fmt...),
            target(:total, each -> sum(each); fmt...),
        )
        return tar_pipeline(plain..., (branching ? branches : ())...)
    end

    """
    Whether every record (of targets and branches) describes its object, each
    has one object file, and no temporary file is left.
    """
    function store_consistent(store)
        s = open_store(store)
        for key in meta_keys(s)
            length(object_files(s, key)) <= 1 || return false
            r = read_meta(s, key)
            path = find_object(s, key)
            (r === nothing || path === nothing) && continue
            r.value_hash == hash_file(path) || return false
        end
        objects = joinpath(store, "objects")
        return !any(
            contains(".tmp-"),
            (f for (_, _, files) in walkdir(objects) for f in files)
        )
    end

    """
    Whether every stored object reads back, and each key with two object files
    (a format change cut short) reads the one its record describes.
    """
    function reads_back(store)
        s = open_store(store)
        readable(key) = try
            read_object(s, key)
            true
        catch e
            e isa InterruptException && rethrow()
            false
        end
        return all(meta_keys(s)) do key
            find_object(s, key) === nothing && return true
            readable(key) || return false
            length(object_files(s, key)) < 2 ||
                hash_file(find_object(s, key)) == read_meta(s, key).value_hash
        end
    end

    points = [:object_written, :before_record, :formats_pending, :before_parent_record]
    fired = Dict(p => 0 for p in points)

    report = @check config = check_config(;
        max_examples = 120,
    ) rng = property_rng() function interrupted_build_is_repaired(
        spec = sized(spec_target, 4),
        branching = Data.Booleans(),
        force = Data.Booleans(),
        formats = Data.SampledFrom([(nothing, nothing), (nothing, :jls), (:jls, nothing)]),
        point = Data.SampledFrom(points),
        occurrence = Data.Integers(1, 4),
        jobs = Data.Integers(1, 3),
        choices = Data.Vectors(Data.Integers(1, 8); max_size = 10),
    )
        dir = mktempdir()
        store = joinpath(dir, "_targets")
        scripted() = ScriptedExecutor(chooser(choices); per_worker = jobs)
        build(p, e; kwargs...) = tar_make(
            p;
            store,
            root = dir,
            io = devnull,
            executor = e,
            kwargs...,
        )
        # the second build may store every target in another format
        later = pipeline(spec, branching, formats[2])
        build(pipeline(spec, branching, formats[1]), scripted())
        e = scripted()
        seen = Ref(0)
        # a job cannot raise an interrupt (its errors become its result), so
        # it ends early and has the executor raise one on its next take
        function crash(at, key)
            (at === point && (seen[] += 1) == occurrence) || return nothing
            fired[at] += 1
            at in (:before_record, :before_parent_record) && throw(InterruptException())
            e.crashed = true
            error("crashed at $at for $key")
        end
        try
            Archer.with(() -> build(later, e; force), FAULT => crash)
        catch err
            err isa InterruptException || rethrow()
        end
        reads_back(store) || return false
        build(later, scripted())
        store_consistent(store) || return false
        value(n) = tar_read(n; store, on_outdated = :ignore)
        branching && value(:total) != sum(value(:each)) && return false
        return all(eachindex(spec)) do i
            s = spec[i]
            s.noisy ||
                value(name(i)) == i + sum(d -> value(name(d)), dep_indices(i, s); init = 0)
        end
    end
    @test check_result(report).holds
    @test all(p -> fired[p] > 0, points) # every fault point was reached
end
