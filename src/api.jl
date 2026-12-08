"""
    read_target(name; pipeline = nothing, store = nothing, script = nothing,
             check = script === nothing ? :store : :pipeline,
             on_outdated = default_on_outdated(), on_cache = default_on_cache(),
             cache = nothing, cache_dir = nothing)

The stored value of target `name`. For a file target this is its path (or vector
of paths), relative to the project root; for a branching target it is the vector
of its branch values in pattern order.

The value is the last one stored, even if the target is no longer up to date.
`check` controls how staleness is checked:

- `:store` (the default when `script` is not given): fast store-only check
  (missing/invalidated metadata, failed last build, or an object modified
  outside Archer), without loading or evaluating the pipeline script.
- `:pipeline` (the default when `script` is passed): loads the pipeline script
  recorded in the store (or `script`) and runs [`outdated_targets`](@ref), so code
  edits and cached historical entries count.

`on_outdated` says what happens when a target is stale: `:warn` (the default),
`:error`, or `:ignore` (which skips the check and `on_cache`). Set the default
for a project with the `on_outdated` preference, e.g. in `LocalPreferences.toml`:

```toml
[Archer]
on_outdated = "error"
on_cache = "restore"
```

When `check = :pipeline`, caching is enabled, and a requested target has a
matching entry in the cache (reason `:cached`), `on_cache` says what to do
before reading:

- `:ask` (the default): in an interactive terminal, prompt `[y/n/exit]` to run
  [`restore_targets`](@ref) on the whole pipeline first (`y` restores and returns
  the restored value, `n` leaves the store untouched and returns the active
  stored value, `exit` aborts); outside an interactive terminal, falls back to
  `on_outdated` (`:warn` or `:error`).
- `:restore`: run [`restore_targets`](@ref) automatically and return the restored value.
- `:warn`: warn that a cached value is available and return the active stored value.
- `:error`: throw an error asking to run [`restore_targets`](@ref).

`pipeline` names the pipeline whose store to read, `_targets/<name>/`; `store`
gives a store instead. Without either, it is the current pipeline's. In a Quarto
notebook (the `julia` engine) rendered by [`quarto_target`](@ref) during
`make_targets`, it is the store that build uses, and the check is skipped since
the build has just updated what the document reads. A notebook rendered by
hand can name its store in its front matter, relative to the document:

```yaml
targets-store: ../_targets
```
"""
read_target(name::Symbol; kwargs...) = only(read_targets([name]; kwargs...))

"""
    @load_targets names...
    @load_targets pipeline = :prep store = path script = path check = :pipeline on_outdated = :error on_cache = :restore names...

Assign the stored value of each target to a variable of the same name in the
caller's scope, so it works at the REPL, inside functions and inside modules.
Options go before the names and work as in [`read_target`](@ref); the targets are
checked together, so at most one warning or restore prompt is given.
"""
macro load_targets(args...)
    names = collect(Any, args)
    options = Expr[]
    while !isempty(names) &&
            Meta.isexpr(names[1], :(=)) &&
            is_option(
                names[1].args[1],
                (:pipeline, :store, :script, :check, :on_outdated, :on_cache, :cache, :cache_dir),
            )
        opt = popfirst!(names)
        push!(options, Expr(:kw, opt.args[1], esc(opt.args[2])))
    end
    (!isempty(names) && all(n -> n isa Symbol, names)) ||
        error("@load_targets expects one or more target names, e.g. @load_targets model clean_data")
    values = gensym(:values)
    read = Expr(
        :call,
        GlobalRef(@__MODULE__, :read_targets),
        Expr(:parameters, options...),
        QuoteNode(Symbol[names...]),
    )
    loads = [:($(esc(n)) = $values[$i]) for (i, n) in enumerate(names)]
    return Expr(:block, :($values = $read), loads..., nothing)
end

const READ_CHECKS = (:store, :pipeline)

check_read_mode(mode::Symbol) = mode in READ_CHECKS ?
    mode :
    throw(ArgumentError("check must be one of $READ_CHECKS, got `$mode`"))

"The stored values of `names`, after checking them together (see [`read_target`](@ref))."
function read_targets(
    names::Vector{Symbol};
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
    script::Union{Nothing, AbstractString} = nothing,
    check::Symbol = script === nothing ? :store : :pipeline,
    on_outdated::Symbol = default_on_outdated(),
    on_cache::Symbol = default_on_cache(),
    cache::Union{Nothing, Bool, TargetCache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
    input::IO = stdin,
    io::IO = stdout,
    interactive::Bool = isinteractive() && input isa Base.TTY,
)
    check_mode = check_read_mode(check)
    outdated_mode = check_on_outdated(on_outdated)
    cache_mode = check_on_cache(on_cache)
    s = as_store(store)
    outdated_mode === :ignore && return [retrieve_value(s, n) for n in names]

    p, rootdir, cached, stale = inspect_reads(
        s,
        names,
        script;
        check = check_mode,
        cache,
        cache_dir,
    )
    if !isempty(cached) && p !== nothing
        handle_cached_reads!(
            p,
            s,
            rootdir,
            cached;
            cache_mode,
            outdated_mode,
            cache,
            cache_dir,
            interactive,
            input,
            io,
        )
    end
    if !isempty(stale) && outdated_mode === :error
        error(outdated_read_message(stale))
    end
    values = [retrieve_value(s, n) for n in names]
    if !isempty(stale) && outdated_mode === :warn
        @warn outdated_read_message(stale)
    end
    return values
end

"The stored value of `name`, outside a build: its kind comes from the store alone."
retrieve_value(s::Store, name::Symbol) = stored_value(s, name, stored_kind(s, name))

# The kind of value stored under `name`, from the store alone (see `stored_value`).
function stored_kind(s::Store, name::Symbol)
    record = read_meta(s, name)
    record === nothing && return :object
    record.format == "import" && return :import      # from the store it was imported from
    (has_external_format(Symbol(record.format)) || (!isempty(record.files) && !has_object(s, name))) &&
        return :file # external resource, from the record
    has_object(s, name) && return :object
    # A non-branching target that failed on its first build has a failure record
    # and no object; treat it as :object so `read_object` raises an error rather
    # than returning `Any[]` from `load_branches`.
    (!isempty(record.error) && isempty(record.branches)) && return :object
    return :branches
end

"The `on_outdated` of a read without one: `:ignore` in a notebook `make_targets` is rendering, else the preference."
default_on_outdated() = rendered_by_make() ? :ignore : outdated_preference()

"The `on_cache` of a read without one."
default_on_cache() = rendered_by_make() ? :warn : cache_read_preference()

# The pipeline to check reads against, and its project root: `script` (whose
# directory is the root), else the script of the pipeline that built the store
# (recorded in it, relative to the project root).
function read_script(s::Store, script)
    if script !== nothing
        abs = normpath(abspath(String(script)))
        root = if Base.active_project() !== nothing &&
                script_pipeline(abs, project_root()) !== nothing
            project_root()
        else
            dirname(abs)
        end
        return (; path = abs, root)
    end
    Base.active_project() === nothing && return nothing
    info = isfile(joinpath(s.root, "store.toml")) ? read_store_info(s) : Dict()
    recorded = get(info, "script", nothing)
    recorded isa AbstractString || return nothing
    path = joinpath(project_root(), String(recorded))::String
    return isfile(path) ? (; path, root = project_root()) : nothing
end

"Split outdated reads among `names` into cached targets and genuinely stale targets."
function inspect_reads(
    s::Store,
    names::Vector{Symbol},
    script;
    check::Symbol = script === nothing ? :store : :pipeline,
    cache::Union{Nothing, Bool, TargetCache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    if check === :store
        return nothing, "", Tuple{Symbol, Symbol}[], store_outdated(s, names)
    end
    found = read_script(s, script)
    if found === nothing
        return nothing, "", Tuple{Symbol, Symbol}[], store_outdated(s, names)
    end
    p = load_pipeline(found.path)
    checked = filter(n -> haskey(p.index, n), names)
    in_pipeline = pipeline_outdated(p, s, checked, found.root; cache, cache_dir)
    outside = store_outdated(s, setdiff(names, checked))
    cached = filter(r -> r[2] === :cached, in_pipeline)
    stale = vcat(filter(r -> r[2] !== :cached, in_pipeline), outside)
    return p, found.root, cached, stale
end

"`(name, reason)` for each of `names` whose stored value is not up to date."
function outdated_reads(s::Store, names::Vector{Symbol}, script; check::Symbol = script === nothing ? :store : :pipeline)
    _, _, cached, stale = inspect_reads(s, names, script; check)
    return vcat(cached, stale)
end

function pipeline_outdated(
    p::Pipeline,
    s::Store,
    names::Vector{Symbol},
    root::AbstractString;
    cache::Union{Nothing, Bool, TargetCache} = nothing,
    cache_dir::Union{Nothing, AbstractString} = nothing,
)
    isempty(names) && return Tuple{Symbol, Symbol}[]
    return Tuple{Symbol, Symbol}[
        (r.name, r.reason)
        for r in outdated_targets(p; names, store = s, root, cache, cache_dir)
        if r.name in names
    ]
end

# Store-only staleness check: missing/invalidated metadata, failed last build,
# or an object modified outside Archer. Never loads or evaluates `_targets.jl`.
function store_outdated(s::Store, names)
    stale = Tuple{Symbol, Symbol}[]
    for n in names
        rec = read_meta(s, n)
        if rec === nothing
            push!(stale, (n, :missing))
        elseif !isempty(rec.error)
            push!(stale, (n, :errored))
        elseif object_changed(s, n, rec)
            push!(stale, (n, :object_changed))
        end
    end
    return stale
end

function outdated_read_message(outdated::Vector{Tuple{Symbol, Symbol}})
    return "read stored values that are not up to date: " *
        join(("`$n` ($reason)" for (n, reason) in outdated), ", ") *
        "; run make_targets() to update them (reasons as in outdated_targets())"
end

function cached_read_message(cached::Vector{Tuple{Symbol, Symbol}})
    return "read stored values that are not up to date (cached build available): " *
        join(("`$n`" for (n, _) in cached), ", ") *
        "; run restore_targets() to restore them"
end

"Ask `[y/n/exit]` whether to run `restore_targets()` on the whole pipeline."
function prompt_restore(
    requested::Vector{Symbol},
    all_cached::Vector{Symbol};
    input::IO,
    io::IO,
)
    req_list = join(("`$n`" for n in requested), ", ")
    all_list = join(("`$n`" for n in all_cached), ", ")
    n = length(all_cached)
    question = "$req_list can be restored from cache. " *
        "Run restore_targets() on the whole pipeline ($n cached " *
        (n == 1 ? "target" : "targets") *
        ": $all_list)? [y/n/exit] "
    while true
        print(io, question)
        flush(io)
        eof(input) && return :exit
        ans = lowercase(strip(readline(input)))
        ans in ("y", "yes") && return :restore
        ans in ("n", "no") && return :skip
        ans in ("e", "exit", "q", "quit", "a", "abort") && return :exit
        println(io, "Please answer y (yes), n (no), or exit.")
    end
end

function handle_cached_reads!(
    p::Pipeline,
    s::Store,
    root::AbstractString,
    cached::Vector{Tuple{Symbol, Symbol}};
    cache_mode::Symbol,
    outdated_mode::Symbol,
    cache::Union{Nothing, Bool, TargetCache},
    cache_dir::Union{Nothing, AbstractString},
    interactive::Bool,
    input::IO,
    io::IO,
)
    action = if cache_mode === :ask
        if interactive
            all_cached = Symbol[
                r.name
                for r in outdated_targets(p; store = s, root, cache, cache_dir)
                if r.reason === :cached
            ]
            prompt_restore(Symbol[first(r) for r in cached], all_cached; input, io)
        else
            outdated_mode === :error ? :error : :warn
        end
    else
        cache_mode
    end
    if action === :restore
        restore_targets(
            p;
            store = s,
            root,
            cache,
            cache_dir,
            io = cache_mode === :ask ? io : devnull,
        )
    elseif action === :warn
        @warn cached_read_message(cached)
    elseif action === :error
        error(cached_read_message(cached))
    elseif action === :exit
        req_list = join(("`$n`" for (n, _) in cached), ", ")
        error(
            "aborted read of cached targets: $req_list; run restore_targets() to restore them",
        )
    end
    return nothing
end

"""
    target_manifest(p::Pipeline)

One row per target (`name`, `deps`, `format`, `pattern`, `cue`, `slots`,
`deployment`), without touching the store. `target_manifest()` loads the current
pipeline's script, or the one `pipeline` names or `script` gives.
"""
target_manifest(p::Pipeline) = [
    (
        name = t.name,
        deps = t.deps,
        format = t.format,
        pattern = t.pattern,
        cue = t.cue,
        slots = t.slots,
        deployment = t.deployment,
    )
    for t in p.targets
]
target_manifest(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
) = target_manifest(load_chosen(; pipeline, script).pipeline)

# Everything stored under a target's name: its object, its record, and any branches.
function remove_target_files!(s::Store, name)
    delete_object(s, name)
    rm(joinpath(s.root, "refs", string(name)); recursive = true, force = true)
    delete_meta(s, name)
    rm(joinpath(s.root, "meta", string(name)); recursive = true, force = true)
    return nothing
end

"""
    stored_target_names(s, names)

`names` with each [`map_targets`](@ref) group name replaced by its targets, using the
groups recorded by the last `make_targets`; `nothing` means every stored target.
"""
stored_target_names(s::Store, ::Nothing) = stored_names(s)
function stored_target_names(s::Store, names)
    groups = stored_groups(s)
    return unique(reduce(
        vcat,
        (get(groups, n, [n]) for n in as_names(names));
        init = Symbol[],
    ))
end

"""
    invalidate_targets(; names = nothing, pipeline = nothing, store = nothing, ask = true,
                   input = stdin, io = stdout)

Delete the metadata of the targets in `names` (a vector of symbols, or one symbol)
so that they rebuild on the next run. Their stored objects stay, so `read_target`
keeps working in the meantime. A [`map_targets`](@ref) group name (as of the last
`make_targets`) stands for all of its targets; a single generated name affects only
that one, and the next `make_targets` rebuilds only it and what depends on it.

Without `names`, every stored target is invalidated, so the whole pipeline
rebuilds; this asks for confirmation first unless `ask = false`. The store is
`pipeline`'s, or `store`, or the current pipeline's.
"""
function invalidate_targets(;
    names::Union{Nothing, Symbol, AbstractVector{Symbol}} = nothing,
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
    ask::Bool = true,
    input::IO = stdin,
    io::IO = stdout,
)
    s = as_store(store)
    return with_store_lock(s, "invalidate_targets") do
        (names === nothing && ask) &&
            !confirm(
                "Invalidate every target in $(s.root), so the whole pipeline rebuilds?";
                input,
                io,
            ) && return nothing
        targets = stored_target_names(s, names)
        for name in targets
            delete_meta(s, name)
            rm(joinpath(s.root, "meta", string(name)); recursive = true, force = true)
        end
        mark_invalidated!(s, targets)
        return nothing
    end
end

"""
    delete_targets(; names, pipeline = nothing, store = nothing)

Delete the stored object and metadata of the targets in `names`. As with
[`invalidate_targets`](@ref), a [`map_targets`](@ref) group name stands for all of its
targets, and the store is `pipeline`'s, or `store`, or the current pipeline's.
"""
function delete_targets(;
    names::Union{Symbol, AbstractVector{Symbol}},
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
)
    s = as_store(store)
    with_store_lock(s, "delete_targets") do
        targets = stored_target_names(s, names)
        foreach(name -> remove_target_files!(s, name), targets)
        clear_invalidated!(s, targets)
    end
    return nothing
end

"Names of every target that has something in the store (an object or a record)."
function stored_names(s::Store)
    names = Set{String}(first(split(k, '/')) for k in meta_keys(s))
    refs = joinpath(s.root, "refs")
    if isdir(refs)
        for entry in readdir(refs)
            occursin(".tmp-", entry) && continue
            push!(names, first(split(entry, '.')))
        end
    end
    return Symbol[Symbol(n) for n in sort!(collect(names))]
end

"""
    prune_targets(p::Pipeline; store = default_store_path())

Delete the objects and records of targets that are no longer in the pipeline
(including targets that were renamed). Returns the names removed.
`prune_targets(; pipeline, script, store)` prunes a pipeline's store against its
script (the current pipeline's without either).
"""
function prune_targets(p::Pipeline; store::Union{Store, AbstractString} = default_store_path())
    s = as_store(store)
    return with_store_lock(s, "prune_targets") do
        stale = filter(name -> !haskey(p.index, name), stored_names(s))
        foreach(name -> remove_target_files!(s, name), stale)
        clear_invalidated!(s, stale)
        return stale
    end
end
function prune_targets(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store::Union{Nothing, Store, AbstractString} = nothing,
)
    chosen = load_chosen(; pipeline, script, store)
    return prune_targets(chosen.pipeline; store = chosen.store)
end

"""
    destroy_target_store(; pipeline = nothing, store = nothing, ask = true, input = stdin, io = stdout)

Delete the whole store (`pipeline`'s, or `store`, or the current pipeline's),
after asking for confirmation unless `ask = false`. Returns whether it was
deleted. Refuses to delete a directory that is not a store.
"""
function destroy_target_store(;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
    ask::Bool = true,
    input::IO = stdin,
    io::IO = stdout,
)
    s = as_store(store)
    isdir(s.root) || return false
    isfile(joinpath(s.root, "store.toml")) ||
        error(
            "$(s.root) does not look like an Archer store (no store.toml); not deleting it",
        )
    return with_store_lock(s, "destroy_target_store") do
        (!ask || confirm("Delete the store at $(s.root)?"; input, io)) || return false
        rm(s.root; recursive = true)
        return true
    end
end

"Ask a yes/no `question` on `io`; true only for an answer of y or yes on `input`."
function confirm(question::AbstractString; input::IO, io::IO)
    print(io, question, " [y/N] ")
    flush(io)
    return lowercase(strip(readline(input))) in ("y", "yes")
end

@testmodule StoreFixtures begin
    using Archer
    export built_store

    "A store in a temp dir holding targets x, y and z (each built from the previous one)."
    function built_store(dir)
        p = assemble_pipeline(
            target(:x, () -> 1),
            target(:y, x -> x + 1),
            target(:z, y -> y + 1),
        )
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        return p, store
    end
end

@testitem "@load_targets assigns in the caller's scope, including inside functions and modules" setup = [
    StoreFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        p, store = built_store(dir)
        @load_targets store = store x y
        @test (x, y) == (1, 2)
        @test_call Archer.read_targets([:x, :y]; store) # what @load_targets calls
        @test_call Archer.var"@load_targets"(LineNumberNode(1), @__MODULE__, :(store = s), :x)
        function in_function(store)
            @load_targets store = store z
            return z
        end
        @test in_function(store) == 3
        m = Module(:Loader)
        Core.eval(m, :(using Archer))
        Core.eval(m, :(@load_targets store = $store x))
        @test Core.eval(m, :x) == 1
        @test_throws LoadError Core.eval(m, :(@load_targets))
    end
end

@testitem "reading an outdated target warns, errors or is ignored" setup = [
    StoreFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        p, store = built_store(dir)
        @test (@test_logs read_target(:y; store)) == 2 # up to date: silent
        @test_call read_target(:y; store)
        @test_call read_target(:y; store, on_outdated = :error)
        invalidate_targets(; names = :y, store)
        @test (@test_logs (:warn, r"`y` \(missing\)") read_target(:y; store)) == 2
        @test_throws "`y` (missing)" read_target(:y; store, on_outdated = :error)
        @test (@test_logs read_target(:y; store, on_outdated = :ignore)) == 2
        @test_throws "on_outdated must be one of" read_target(:y; store, on_outdated = :loud)

        # one check, one warning, for all the names
        local x, y, z
        @test_logs (:warn, r"`y` \(missing\)") @load_targets store = store x y z
        @test (x, y, z) == (1, 2, 3)
        @test_throws "not up to date" @load_targets store = store on_outdated = :error y
    end
end

@testitem "reads are checked against the pipeline script, so code edits count" setup = [
    SourceFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        code(k) = """
        p = assemble_pipeline(target(:x, () -> $k), target(:y, x -> x + 1))
        """
        build_source(code(1), dir)
        store = joinpath(dir, "_targets")
        script = joinpath(dir, "src.jl")
        @test (@test_logs read_target(:y; store, script)) == 2
        @test_call read_target(:y; store, script)
        write(script, code(5))
        @test (
            @test_logs (:warn, r"`y` \(upstream_outdated\)") read_target(:y; store, script)
        ) ==
            2
        @test (@test_logs read_target(:y; store)) == 2 # no script: store-only check
    end
end

@testitem "the on_outdated default comes from the Archer preference" begin
    using Archer: outdated_preference
    @test outdated_preference() == :warn
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        write(joinpath(dir, "LocalPreferences.toml"), "[Archer]\non_outdated = \"error\"\n")
        pushfirst!(LOAD_PATH, dir)
        try
            @test outdated_preference() == :error
            write(
                joinpath(dir, "LocalPreferences.toml"),
                "[Archer]\non_outdated = \"loud\"\n",
            )
            @test_throws "on_outdated must be one of" outdated_preference()
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "target_manifest lists targets without touching the store" setup = [JETChecks] begin
    p = assemble_pipeline(
        target(:a, () -> 1),
        target(:b, a -> a; cue = :always, slots = :all, deployment = :main),
    )
    @test target_manifest(p) ==
        [
            (
                name = :a,
                deps = Symbol[],
                format = :jld2,
                pattern = nothing,
                cue = :thorough,
                slots = 1,
                deployment = :spawn,
            ),
            (
                name = :b,
                deps = [:a],
                format = :jld2,
                pattern = nothing,
                cue = :always,
                slots = :all,
                deployment = :main,
            ),
        ]
    @test_call target_manifest(p)
end

@testitem "invalidate_targets keeps the object but forces a rebuild; delete_targets removes both" setup = [
    StoreFixtures,
    JETChecks,
] begin
    using Archer: open_store, has_object, read_meta
    mktempdir() do dir
        p, store = built_store(dir)
        s = open_store(store)
        invalidate_targets(; names = [:y], store)
        @test (@test_logs (:warn, r"`y` \(missing\)") read_target(:y; store)) == 2
        @test read_meta(s, :y) === nothing
        built = make_targets(p; store, root = dir, io = devnull).built
        @test built == [:y] # z is unchanged by early cutoff
        delete_targets(; names = [:y, :z], store)
        @test !has_object(s, :y) && !has_object(s, :z)
        @test read_meta(s, :z) === nothing
        @test make_targets(p; store, root = dir, io = devnull).built == [:y, :z]
        @test_call invalidate_targets(; names = [:y], store)
        @test_call delete_targets(; names = [:y, :z], store)
    end
end

@testitem "make, invalidate and delete accept map_targets groups; single arms stay single" setup = [
    SourceFixtures,
] begin
    using Archer: open_store, has_object, read_meta
    mktempdir() do dir
        code = """
        m = map_targets((low = 1, high = 2)) do k
            (target(:shifted, raw -> raw + k), target(:summary, shifted -> 2shifted))
        end
        p = assemble_pipeline(target(:raw, () -> 10), m, combine_targets(:total, (xs...) -> sum(xs), m.summary))
        """
        store = joinpath(dir, "_targets")
        s = open_store(store)
        @test build_source(code, dir; names = [:shifted]).built ==
            [:raw, :shifted_low, :shifted_high]

        @test build_source(code, dir).built == [:summary_low, :summary_high, :total]

        # one arm: only it reruns; early cutoff stops at its unchanged value
        invalidate_targets(; names = :shifted_low, store)
        @test read_meta(s, :shifted_high) !== nothing
        r = build_source(code, dir)
        @test r.built == [:shifted_low]
        @test :shifted_high in r.skipped

        invalidate_targets(; names = [:shifted], store)
        @test read_meta(s, :shifted_low) === nothing &&
            read_meta(s, :shifted_high) === nothing
        @test build_source(code, dir).built == [:shifted_low, :shifted_high]

        delete_targets(; names = :summary, store)
        @test !has_object(s, :summary_low) && !has_object(s, :summary_high)
        @test has_object(s, :shifted_low)
        @test build_source(code, dir).built == [:summary_low, :summary_high]
    end
end

@testitem "invalidate_targets without names invalidates the whole pipeline" setup = [
    StoreFixtures,
    JETChecks,
] begin
    using Archer: open_store, meta_keys
    mktempdir() do dir
        p, store = built_store(dir)
        invalidate_targets(; store, input = IOBuffer("n\n"), io = devnull)
        @test !isempty(meta_keys(open_store(store)))
        invalidate_targets(; names = :x, store, input = IOBuffer(), io = devnull) # never asks
        invalidate_targets(; store, input = IOBuffer("y\n"), io = devnull)
        @test isempty(meta_keys(open_store(store)))
        @test read_target(:z; store, on_outdated = :ignore) == 3
        @test make_targets(p; store, root = dir, io = devnull).built == [:x, :y, :z]
        invalidate_targets(; store, ask = false)
        @test isempty(meta_keys(open_store(store)))
        @test_call invalidate_targets(; store, input = IOBuffer("n\n"), io = devnull)
    end
end

@testitem "prune_targets removes targets that left the pipeline" setup = [
    StoreFixtures,
    JETChecks,
] begin
    using Archer: open_store, has_object, stored_names
    mktempdir() do dir
        p, store = built_store(dir)
        smaller = assemble_pipeline(target(:x, () -> 1), target(:renamed, x -> x + 1))
        @test prune_targets(smaller; store) == [:y, :z]
        @test stored_names(open_store(store)) == [:x]
        @test read_target(:x; store) == 1
        @test isempty(prune_targets(smaller; store))
        @test_call prune_targets(smaller; store)
    end
end

@testitem "destroy_target_store asks before deleting a store, and only deletes stores" setup = [
    StoreFixtures,
    JETChecks,
] begin
    mktempdir() do dir
        p, store = built_store(dir)
        @test !destroy_target_store(; store, input = IOBuffer("n\n"), io = devnull)
        @test isdir(store)
        @test destroy_target_store(; store, input = IOBuffer("y\n"), io = devnull)
        @test !isdir(store)
        @test !destroy_target_store(; store, ask = false) # nothing left to delete
        plain = mkpath(joinpath(dir, "not_a_store"))
        @test_throws "does not look like" destroy_target_store(; store = plain, ask = false)
        @test_call destroy_target_store(; store, input = IOBuffer("n\n"), io = devnull)
    end
end

@testitem "the on_cache default comes from the Archer preference" begin
    using Archer: cache_read_preference
    @test cache_read_preference() == :ask
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        prefer(val) = write(
            joinpath(dir, "LocalPreferences.toml"),
            "[Archer]\non_cache = $val\n",
        )
        pushfirst!(LOAD_PATH, dir)
        try
            for mode in ("ask", "restore", "warn", "error")
                prefer("\"$mode\"")
                @test cache_read_preference() == Symbol(mode)
            end
            prefer("\"loud\"")
            @test_throws "on_cache must be one of" cache_read_preference()
            prefer("true")
            @test_throws "the `on_cache` preference of Archer" cache_read_preference()
        finally
            popfirst!(LOAD_PATH)
        end
    end
end

@testitem "read_target on_cache handles interactive prompt, restore, warn, error, and mixed staleness" setup = [
    SourceFixtures,
    JETChecks,
] begin
    code(clean, plot) = """
    p = assemble_pipeline(
        target(:raw, () -> 10),
        target(:clean, raw -> $clean),
        target(:model, clean -> clean * 2),
        target(:plot, model -> $plot),
    )
    """
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        script = joinpath(dir, "_targets.jl")
        c1 = code("raw + 1", "model + 100")
        c2 = code("raw + 5", "model + 100")
        c3 = code("raw + 1", "model + 999")

        # Build C1 then C2 with cache enabled
        build_source(c1, dir; cache = true)
        build_source(c2, dir; cache = true)

        # Revert script to C1 (store still has C2)
        write(script, c1 * "\np\n")

        # 1. on_cache = :warn / :error / on_outdated = :ignore
        @test (
            @test_logs (:warn, r"restore_targets\(\)") read_target(
                :model;
                store,
                script,
                cache = true,
                on_cache = :warn,
            )
        ) ==
            30
        @test_throws "restore_targets()" read_target(
            :model;
            store,
            script,
            cache = true,
            on_cache = :error,
        )
        @test (
            @test_logs read_target(:model; store, script, cache = true, on_outdated = :ignore)
        ) ==
            30

        # 2. Non-interactive :ask falls back to on_outdated (:warn or :error) without blocking
        @test (
            @test_logs (:warn, r"restore_targets\(\)") read_target(
                :model;
                store,
                script,
                cache = true,
                on_cache = :ask,
                on_outdated = :warn,
                interactive = false,
            )
        ) ==
            30
        @test_throws "restore_targets()" read_target(
            :model;
            store,
            script,
            cache = true,
            on_cache = :ask,
            on_outdated = :error,
            interactive = false,
        )

        # 3. Interactive :ask — answer "n" keeps active (stale) store untouched
        out = IOBuffer()
        val_n = read_target(
            :model;
            store,
            script,
            cache = true,
            on_cache = :ask,
            interactive = true,
            input = IOBuffer("n\n"),
            io = out,
        )
        prompt_text = String(take!(out))
        @test occursin("whole pipeline", prompt_text)
        @test occursin("clean", prompt_text) && occursin("plot", prompt_text)
        @test val_n == 30

        # 4. Interactive :ask — answer "exit" aborts without mutating store
        @test_throws "aborted read" read_target(
            :model;
            store,
            script,
            cache = true,
            on_cache = :ask,
            interactive = true,
            input = IOBuffer("exit\n"),
            io = IOBuffer(),
        )
        @test read_target(:model; store, on_outdated = :ignore) == 30

        # 5. Interactive :ask — invalid input re-prompts, then "y" restores whole pipeline
        out = IOBuffer()
        val_y = read_target(
            :model;
            store,
            script,
            cache = true,
            on_cache = :ask,
            interactive = true,
            input = IOBuffer("maybe\ny\n"),
            io = out,
        )
        @test occursin("Please answer y", String(take!(out)))
        @test val_y == 22
        # Whole pipeline was restored, so reading :plot next is silent and up to date
        @test (@test_logs read_target(:plot; store, script, cache = true)) == 122

        # 6. on_cache = :restore + on_outdated = :error auto-restores silently
        write(script, c2 * "\np\n")
        local model, plot
        @test_logs @load_targets store = store script = script cache = true on_outdated = :error on_cache = :restore model plot
        @test (model, plot) == (30, 130)

        # 7. Mixed staleness (branch off C1 with edited plot = C3):
        #    - read_target(:plot) alone does NOT prompt (plot itself is uncached)
        #    - @load_targets model plot restores model, then still warns/errors on plot
        write(script, c3 * "\np\n")
        out_plot = IOBuffer()
        @test (
            @test_logs (:warn, r"`plot` \(command_changed\)") read_target(
                :plot;
                store,
                script,
                cache = true,
                on_cache = :ask,
                interactive = true,
                input = IOBuffer("exit\n"),
                io = out_plot,
            )
        ) ==
            130
        @test isempty(String(take!(out_plot))) # did not prompt!

        @test_logs (:warn, r"`plot` \(command_changed\)") begin
            @load_targets store = store script = script cache = true on_outdated = :warn on_cache = :restore model plot
            @test model == 22 # restored from C1 cache!
            @test plot == 130 # still old active value, warned about
        end

        # With on_outdated = :error and on_cache = :restore, model restores, then plot errors
        build_source(c2, dir; cache = true)
        write(script, c3 * "\np\n")
        @test_throws "`plot` (command_changed)" begin
            @load_targets store = store script = script cache = true on_outdated = :error on_cache = :restore model plot
        end
        # model was restored before plot errored
        @test read_target(:model; store, script, cache = true) == 22
        @test_call read_target(:model; store, script, cache = true, on_cache = :restore)
    end
end


@testitem "read_target on a target that failed its first build throws instead of returning empty" begin
    p = assemble_pipeline(target(:bad, () -> error("boom"); error = :continue))
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        @test_throws "no stored object" read_target(:bad; store, on_outdated = :ignore)
    end
end


@testitem "read_target defaults to fast store-only check; check = :pipeline checks code" begin
    using Archer: open_store, object_path
    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), "name = \"Demo\"\n")
        script = joinpath(dir, "_targets.jl")
        write(script, "assemble_pipeline(target(:x, () -> 1))\n")
        store = joinpath(dir, "_targets", "default")
        make_targets(; script, store, root = dir, io = devnull)
        # Replace script with something that throws if loaded: default store-only
        # check must not execute the script.
        write(script, "error(\"should not be loaded\")\n")
        @test (@test_logs read_target(:x; store)) == 1
        @test_throws ArgumentError read_target(:x; store, check = :bogus)
        # Store-only check still catches an object modified outside Archer
        p = object_path(open_store(store), :x)
        write(p, vcat(read(p), UInt8(' ')))
        @test_throws "not up to date" read_target(:x; store, on_outdated = :error)
    end
end
