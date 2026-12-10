## Dynamic branching
##
## A branching target (`pattern = :other`) runs once per element of the pattern
## target's vector. Each branch is stored and checked like a small target under
## the key "name/id", where the id comes from the element's hash rather than its
## position, so inserting or reordering elements leaves other branches alone.

const BRANCH_ID_LENGTH = 8

"Name of some target that uses `name` in its pattern, or `nothing`."
function pattern_use_of(p::Pipeline, name::Symbol)
    i = findfirst(t -> name in pattern_names(t.pattern), p.targets)
    return i === nothing ? nothing : p.targets[i].name
end

"""
    disambiguate(hashes)

Make identity hashes unique: the second and later occurrences of a hash are
rehashed together with their occurrence count, so duplicate elements get their
own branches.
"""
function disambiguate(hashes::Vector{String})
    seen = Dict{String, Int}()
    return map(hashes) do h
        n = get!(seen, h, 0) + 1
        seen[h] = n
        n == 1 ? h : canonical_hash((h, n))
    end
end

"""
    Archer.branch_elements(x)

Extension point: the elements a branching target maps over when its pattern
target's value is `x`. The default accepts an `AbstractVector`; the DataFrames
extension maps a `GroupedDataFrame` to (copies of) its groups.
"""
branch_elements(x::AbstractVector) = x
branch_elements(x) = error(
    "a pattern target must return a vector (or a value with an `Archer.branch_elements` method), not a `$(typeof(x))`",
)

"Whether `x` can be a pattern value: it has a `branch_elements` method beyond the fallback."
has_branch_elements(x) = which(branch_elements, Tuple{typeof(x)}).sig !==
    Tuple{typeof(branch_elements), Any}

"""
    Archer.element_hashes(x)

Identity hashes of the elements of pattern value `x` (one per element of
[`branch_elements`](@ref), unique). Extension point for values whose elements
deserve a better identity than their canonical hash.
"""
element_hashes(x) = element_hashes(branch_elements(x))
element_hashes(values::AbstractVector) = disambiguate(
    String[canonical_hash(v) for v in values]
)

"""
    branch_ids(hashes)

Short branch ids for identity hashes: the first $BRANCH_ID_LENGTH hex characters, extended for
the (rare) elements whose short ids collide.
"""
function branch_ids(hashes::Vector{String})
    short = String[h[1:BRANCH_ID_LENGTH] for h in hashes]
    allunique(short) && return short
    counts = Dict{String, Int}()
    foreach(id -> counts[id] = get(counts, id, 0) + 1, short)
    return String[
        counts[short[i]] > 1 ? hashes[i][1:min(end, 2 * BRANCH_ID_LENGTH)] : short[i]
        for i in eachindex(short)
    ]
end

# Identity hashes of a file target's paths: the path together with its content hash.
file_element_hashes(record::Record) = disambiguate(
    String[canonical_hash((f, h)) for (f, h) in zip(record.files, record.file_hashes)]
)

"""
    pattern_elements(ctx, up, t)

The elements of pattern target `up` that branching target `t` maps over, as
(branch id, identity hash) in order, read from `up`'s record without loading
its value. If `up` is itself branching, its elements are its branches: each
keeps the upstream branch's id, and its hash is that branch's value hash.
"""
function pattern_elements(
    store::Store,
    up::Target,
    t::Target,
    load_value;
    strict::Bool = true,
)
    record = read_meta(store, up.name)
    if record === nothing
        strict && error("no metadata record for pattern target `$(up.name)`")
        return nothing
    end
    if up.pattern !== nothing
        return [
            PatternElement(id, h)
            for (id, h) in zip(record.branches, record.branch_hashes)
        ]
    end
    up_fmt = resolve_target_format(up.format)
    hashes = if up_fmt isa ExternalFormat
        if record.file_scalar
            strict && error(
                "target `$(up.name)` is the pattern of `$(t.name)`, so it must return a vector of paths",
            )
            return nothing
        end
        external_element_hashes(up_fmt, record)
    elseif record.elements_recorded
        record.element_hashes
    else
        # built before it was a pattern: work the hashes out now, and keep them
        val = load_value(up.name)
        val === nothing && !strict && return nothing
        hs = element_hashes(val)::Vector{String}
        write_meta(
            store,
            up.name,
            update(record; element_hashes = hs, elements_recorded = true),
        )
        hs
    end
    return [PatternElement(id, h) for (id, h) in zip(branch_ids(hashes), hashes)]
end
pattern_elements(ctx::BuildContext, up::Target, t::Target) = pattern_elements(
    ctx.store,
    up,
    t,
    name -> get_value!(ctx, name);
    strict = true,
)

"""
    pattern_branches(p, store, t, load_value; strict = true)
    pattern_branches(ctx, t)

The branches of branching target `t`, in pattern order. A branch over a single
pattern target keeps that element's id and hash; a branch combining several
elements is identified by the hash of their hashes, in pattern order.
"""
function pattern_branches(
    p::Pipeline,
    store::Store,
    t::Target,
    load_value;
    strict::Bool = true,
)
    pat = t.pattern
    pat === nothing && return Branch[]
    cached_els = Dict{Symbol, Vector{PatternElement}}()
    for name in pattern_names(pat)
        els = pattern_elements(store, get_target(p, name), t, load_value; strict)
        els === nothing && return nothing
        cached_els[name] = els
    end
    combos = select_combinations(pat, name -> cached_els[name], resolve_seed(p, t))
    if all(c -> length(c) == 1, combos)
        return [Branch(only(c).element.id, only(c).element.hash, c) for c in combos]
    end
    hashes = disambiguate([
        canonical_hash(Tuple(pick.element.hash for pick in c))
        for c in combos
    ])
    return [Branch(id, h, c) for (id, h, c) in zip(branch_ids(hashes), hashes, combos)]
end
pattern_branches(ctx::BuildContext, t::Target) = pattern_branches(
    ctx.pipeline,
    ctx.store,
    t,
    name -> get_value!(ctx, name);
    strict = true,
)

"The value of one pick of a branch, loaded only when the branch has to be built."
function pick_value(ctx::BuildContext, pick::Pick)
    up = get_target(ctx.pipeline, pick.name)
    up.pattern === nothing || return read_object(ctx.store, "$(up.name)/$(pick.element.id)")
    return branch_elements(get_value!(ctx, up.name))[pick.index]
end

# What a branch receives for dependency `d`: its element(s) if `d` is in the pattern.
function branch_arg(ctx::BuildContext, b::Branch, d::Symbol)
    picks = filter(p -> p.name == d, b.picks)
    isempty(picks) && return get_value!(ctx, d)
    length(picks) == 1 && return pick_value(ctx, only(picks))
    return Tuple(pick_value(ctx, p) for p in picks)
end

"All branch values of a branching target, in pattern order."
function load_branches(store::Store, name::Symbol)
    record = read_meta(store, name)::Record
    return Any[read_object(store, "$name/$id") for id in record.branches]
end

"Remove the refs and records of branches that are no longer in the pattern."
function prune_branches!(store::Store, name::Symbol, keep::Vector{String})
    for dir in ("refs", "meta")
        path = joinpath(store.root, dir, string(name))
        isdir(path) || continue
        for entry in readdir(path)
            first(split(entry, '.')) in keep || rm(joinpath(path, entry); force = true)
        end
    end
end

combined_hash(hashes::Vector{String}) = bytes2hex(SHA.sha256(join(hashes, "\n")::String))

function branch_dep_hashes(
    t::Target,
    b::Branch,
    upstream_hashes::AbstractDict{Symbol, String},
)
    function dep_hash(d)
        hashes = [p.element.hash for p in b.picks if p.name == d]
        isempty(hashes) && return upstream_hashes[d]
        return length(hashes) == 1 ? only(hashes) : canonical_hash(Tuple(hashes))
    end
    return Dict{Symbol, String}(d => dep_hash(d) for d in t.deps)
end
branch_dep_hashes(ctx::BuildContext, t::Target, b::Branch) = branch_dep_hashes(
    t,
    b,
    ctx.value_hashes,
)

"""
    plan_branching!(ctx, t, cmd, code) -> Vector{ScheduledJob}

One lightweight [`ScheduledJob`](@ref) per outdated branch of branching target
`t` (no branch arguments are loaded into memory yet). Up-to-date branches
contribute their stored value hashes; the target is finished (see
[`finish_branching!`](@ref)) once its last job is committed, or right away if
there is none.
"""
function plan_branching!(ctx::BuildContext, t::Target, cmd, code)
    elements = pattern_branches(ctx, t)
    progress = BranchProgress(
        t,
        cmd,
        code,
        elements,
        fill("", length(elements)),
        Int[],
        Int[],
        Int[],
        read_meta(ctx.store, t.name),
        0,
        nothing,
    )
    forced = t.name in ctx.forced
    bypass_cache = forced || (t.name in ctx.invalidated)
    parent_seed = resolve_seed(ctx.pipeline, t)
    jobs = ScheduledJob[]
    for (i, el) in enumerate(elements)
        key = "$(t.name)/$(el.id)"
        dep_hashes = branch_dep_hashes(ctx, t, el)
        seed = resolve_seed(ctx.pipeline, t, key)
        seed_str = seed_string(seed)
        reason = outdated_reason(
            ctx.store,
            t,
            cmd,
            code,
            dep_hashes;
            seed = seed_str,
            forced,
            root = ctx.root,
            key,
            refresh_signatures = true,
        )
        if reason === nothing
            progress.hashes[i] = stored_value_hash(ctx.store, key)
            continue
        end
        if !bypass_cache && ctx.cache !== nothing && can_read_cache(t, cmd, reason)
            ah = action_hash(t, cmd, code, dep_hashes; seed = seed_str, key)
            cached = lookup_cached(ctx.cache, t, ah; key)
            if cached !== nothing &&
                    restore_object_from_cache!(ctx.store, ctx.cache, key, ah, cached)
                progress.hashes[i] = cached.value_hash
                push!(progress.restored, i)
                event!(ctx, key, :restored)
                continue
            end
        end
        push!(
            jobs,
            ScheduledJob(
                t,
                key,
                i,
                seed,
                parent_seed,
                reason,
                cmd,
                code,
                dep_hashes,
                nothing,
                el,
            ),
        )
    end
    progress.pending = length(jobs)
    ctx.branching[t.name] = progress
    isempty(jobs) && finish_branching!(ctx, progress)
    return jobs
end

"Record one branch's outcome; returns whether its target is now finished."
function commit_branch!(ctx::BuildContext, r::JobResult; keep_going::Bool)
    job = r.job
    t = job.target
    if failed(r)
        record_job_failure!(ctx, r)
        event!(ctx, job.key, :errored; r.seconds)
    else
        fault_point(:before_record, job.key)
        rec = job_record(r)
        write_meta(ctx.store, job.key, rec)
        cache_if_enabled!(ctx, t, job.key, job.cmd, job.code, job.dep_hashes, job.seed, rec)
        event!(ctx, job.key, :built; r.seconds)
    end
    log!(ctx, done_line(r))
    # a sibling branch already failed the target and the build is stopping
    progress = get(ctx.branching, t.name, nothing)
    progress === nothing && return false
    progress.pending -= 1
    if failed(r)
        progress.failure === nothing && (progress.failure = r.exception)
        push!(progress.failed, job.branch)
        if stops_build(t, keep_going)
            push!(ctx.summary.errored, t.name)
            delete!(ctx.branching, t.name)
            throw(TargetError(job.key, r.exception, user_frames(r.backtrace)))
        end
    else
        progress.hashes[job.branch] = r.value_hash
        push!(progress.built, job.branch)
    end
    progress.pending > 0 && return false
    finish_branching!(ctx, progress)
    return true
end

"Commit a branching target as a whole once all its branches are done."
function finish_branching!(ctx::BuildContext, progress::BranchProgress)
    t = progress.target
    delete!(ctx.branching, t.name)
    ids = [el.id for el in progress.elements]
    built = [ids[i] for i in sort(progress.built)]
    isempty(built) || (ctx.summary.branches[t.name] = built)
    if progress.failure !== nothing && t.error !== :trim
        push!(ctx.summary.errored, t.name)
        event!(ctx, t.name, :errored)
        record_failure!(ctx, t, progress.failure)
        t.error === :null && null_value!(ctx, t)
        return nothing
    end
    # with error = :trim, failed branches are left out (and retried next time)
    kept = setdiff(eachindex(ids), progress.failed)
    trimmed = ids[sort(progress.failed)]
    isempty(trimmed) || (ctx.summary.trimmed[t.name] = trimmed)
    all_ids = ids
    ids = ids[kept]
    hashes = progress.hashes[kept]
    value_hash = combined_hash(hashes)
    deps = Dict{String, String}(string(d) => ctx.value_hashes[d] for d in t.deps)
    parent_seed = seed_string(resolve_seed(ctx.pipeline, t))
    parent_rec = Record(;
        command_hash = something(progress.cmd.hash, ""),
        code_hash = progress.code,
        hash_source = string(progress.cmd.kind),
        dep_hashes = deps,
        value_hash,
        format_fields(t)...,
        built_at = string(Dates.now(Dates.UTC)),
        seed = parent_seed,
        branches = ids,
        branch_hashes = hashes,
        trimmed,
        # a trimmed target stays outdated until every branch succeeds
        error = isempty(trimmed) ?
            "" :
            "branches failed and were trimmed: $(join(trimmed, ", "))",
    )
    fault_point(:before_parent_record, t.name)
    write_meta(ctx.store, t.name, parent_rec)
    clear_if_invalidated!(ctx, t.name)
    if ctx.cache !== nothing && isempty(trimmed) && cacheable(t, progress.cmd)
        dep_syms = Dict{Symbol, String}(d => ctx.value_hashes[d] for d in t.deps)
        parent_ah = action_hash(
            t,
            progress.cmd,
            progress.code,
            dep_syms;
            seed = parent_seed,
        )
        cache_store_parent!(ctx.cache, t.name, parent_ah, parent_rec)
    end
    prune_branches!(ctx.store, t.name, all_ids)
    ctx.value_hashes[t.name] = value_hash
    previous = progress.previous
    changed = !isempty(built) ||
        !isempty(progress.restored) ||
        previous === nothing ||
        previous.branches != ids ||
        previous.value_hash != value_hash ||
        !isempty(previous.error)
    if !isempty(built) || (changed && isempty(progress.restored))
        push!(ctx.summary.built, t.name)
        event!(ctx, t.name, :built)
        log!(
            ctx,
            styled"{success:✔ $(t.name): $(length(built)) of $(length(ids)) branches built}",
        )
    elseif !isempty(progress.restored)
        push!(ctx.summary.restored, t.name)
        event!(ctx, t.name, :restored)
        log!(
            ctx,
            styled"{info:↺ $(t.name): $(length(progress.restored)) of $(length(ids)) branches restored (cached)}",
        )
    else
        push!(ctx.summary.skipped, t.name)
        event!(ctx, t.name, :skipped)
        log!(ctx, "· $(t.name): $(length(ids)) branches up to date")
    end
    return nothing
end

@testmodule BranchFixtures begin
    using Archer
    export grid_code

    "A pipeline with a pattern target `grid` (elements given by `elements`), `fits` over it, and a `summary`."
    grid_code(; elements = "[1, 2, 3]", fit = "g * 10 + offset", extra = "") = """
    $extra
    p = assemble_pipeline(
        target(:offset, () -> 5),
        target(:grid, () -> $elements),
        target(:fits, (offset, grid) -> $(replace(fit, "g" => "grid")); pattern = :grid),
        target(:summary, fits -> sum(fits)),
    )
    """
end

@testitem "branching over a GroupedDataFrame runs once per group" setup = [
    SourceFixtures,
] begin
    using DataFrames
    code(rows::Vector{String}) = """
    using DataFrames
    p = assemble_pipeline(
        target(:groups, () -> groupby(DataFrame(g = $(repr(rows)), x = 1:$(length(rows))), :g)),
        target(:totals, groups -> (groups.g[1], sum(groups.x)); pattern = :groups),
    )
    """
    mktempdir() do dir
        s = build_source(code(["a", "b", "a"]), dir)
        @test length(s.branches[:totals]) == 2
        @test only(read_values(dir, :totals)) == [("a", 4), ("b", 2)]
        s = build_source(code(["a", "b", "a", "c"]), dir)
        @test length(s.branches[:totals]) == 1 # only the new group
        @test only(read_values(dir, :totals))[3] == ("c", 4)
    end
end

@testitem "branch ids come from element hashes and survive reordering" begin
    using Archer: element_hashes, branch_ids, disambiguate
    h = element_hashes([:a, :b, :c])
    @test allunique(h)
    ids = branch_ids(h)
    @test all(==(8) ∘ length, ids)
    # an element keeps its id whatever its position or neighbours
    @test branch_ids(element_hashes([:c, :a, :x]))[[2, 1]] == ids[[1, 3]]
    # duplicates are told apart by occurrence
    d = element_hashes([:a, :a, :a])
    @test allunique(d) && d[1] == h[1]
    @test disambiguate(["x", "y", "x"])[[1, 2]] == ["x", "y"]
    # colliding short ids are extended
    @test branch_ids(["12345678aaaa", "12345678bbbb", "99999999cccc"]) ==
        ["12345678aaaa", "12345678bbbb", "99999999"]
end

@testitem "a branching target maps over its pattern and aggregates" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        code = grid_code()
        s = build_source(code, dir)
        @test s.built == [:offset, :grid, :fits, :summary]
        @test length(s.branches[:fits]) == 3
        @test read_target(:fits; store = joinpath(dir, "_targets")) == [15, 25, 35]
        @test read_values(dir, :summary) == (75,)
        again = build_source(code, dir)
        @test isempty(again.built) && isempty(again.branches)
        @test again.skipped == [:offset, :grid, :fits, :summary]
    end
end

@testitem "adding, removing and reordering elements builds only what changed" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    using Archer: open_store, meta_keys
    mktempdir() do dir
        build_source(grid_code(), dir)
        store = open_store(joinpath(dir, "_targets"))
        before = filter(startswith("fits/"), meta_keys(store))
        @test length(before) == 3
        s = build_source(grid_code(; elements = "[1, 2, 3, 4]"), dir)
        @test s.built == [:grid, :fits, :summary]
        @test length(s.branches[:fits]) == 1 # one new branch
        @test read_values(dir, :summary) == (120,)
        s = build_source(grid_code(; elements = "[4, 3, 2, 1]"), dir) # reordered
        @test s.built == [:grid, :fits, :summary] # order is part of the aggregate...
        @test !haskey(s.branches, :fits) # ...but no branch is rebuilt
        s = build_source(grid_code(; elements = "[1, 3]"), dir) # shrunk
        @test !haskey(s.branches, :fits)
        @test length(filter(startswith("fits/"), meta_keys(store))) == 2 # pruned
        @test length(readdir(joinpath(dir, "_targets", "refs", "fits"))) == 2
        @test read_values(dir, :summary) == (50,)
    end
end

@testitem "editing one element, the code, or a shared argument rebuilds the right branches" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        build_source(grid_code(), dir)
        s = build_source(grid_code(; elements = "[1, 2, 7]"), dir) # one element changed
        @test length(s.branches[:fits]) == 1
        @test read_values(dir, :summary) == (15 + 25 + 75,)
        s = build_source(
            grid_code(; elements = "[1, 2, 7]", fit = "g * 10 + offset + 0"),
            dir,
        )
        @test length(s.branches[:fits]) == 3 # new code: every branch
        s = build_source(
            grid_code(;
                elements = "[1, 2, 7]",
                fit = "g * 10 + offset + 0",
                extra = "# note",
            ),
            dir,
        )
        @test isempty(s.built) # a comment changes nothing
    end
    mktempdir() do dir
        code(offset) = replace(grid_code(), "() -> 5" => "() -> $offset")
        build_source(code(5), dir)
        s = build_source(code(6), dir) # a whole (non-pattern) argument
        @test length(s.branches[:fits]) == 3
    end
end

@testitem "a deleted branch object rebuilds only that branch" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        build_source(grid_code(), dir)
        refs = joinpath(dir, "_targets", "refs", "fits")
        victim = first(sort(readdir(refs)))
        rm(joinpath(refs, victim))
        s = build_source(grid_code(), dir)
        @test s.branches[:fits] == [chopsuffix(victim, ".ref")]
        @test s.built == [:fits] # same value: aggregate cut off
    end
end

@testitem "branching over branches maps 1:1 and rebuilds one chain" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        code(elements) = """
        p = assemble_pipeline(
            target(:grid, () -> $elements),
            target(:fits, grid -> grid * 10; pattern = :grid),
            target(:preds, fits -> fits + 1; pattern = :fits),
            target(:all, preds -> sum(preds)),
        )
        """
        s = build_source(code("[1, 2, 3]"), dir)
        @test length(s.branches[:fits]) == length(s.branches[:preds]) == 3
        @test sort(s.branches[:fits]) ==
            sort(s.branches[:preds]) # preds reuses fits' branch ids
        @test read_values(dir, :all) == (63,)
        s = build_source(code("[1, 2, 9]"), dir)
        @test length(s.branches[:fits]) == 1
        @test length(s.branches[:preds]) == 1
        @test read_values(dir, :all) == (11 + 21 + 91,)
    end
end

@testitem "duplicate elements get their own branches" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        s = build_source(grid_code(; elements = "[2, 2, 2]"), dir)
        @test length(s.branches[:fits]) == 3
        @test read_target(:fits; store = joinpath(dir, "_targets")) == [25, 25, 25]
    end
end

@testitem "pattern targets must return vectors, and errors are per branch" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        @test_throws "must return a vector" build_source(grid_code(; elements = "5"), dir)
    end
    mktempdir() do dir
        code(elements) = """
        p = assemble_pipeline(
            target(:grid, () -> $elements),
            target(:fits, grid -> grid == 2 ? error("bad") : grid * 2; pattern = :grid),
            target(:after, fits -> sum(fits)),
        )
        """
        s = build_source(code("[1, 2, 3]"), dir; keep_going = true)
        @test s.errored == [:fits]
        @test s.blocked == [:after]
        @test length(s.branches[:fits]) == 2 # the other branches were built
        key = only(keys(s.errors))           # the failed branch, by its key
        @test startswith(key, "fits/") && s.errors[key] == "bad"
        @test_throws TargetError build_source(
            code("[1, 2, 3]"),
            dir,
        )                                        # the failure is retried
        s = build_source(code("[1, 5, 3]"), dir) # the failing element is gone
        @test s.built == [:grid, :fits, :after]
        @test length(s.branches[:fits]) == 1
        @test read_values(dir, :after) == (2 + 10 + 6,)
    end
end

@testitem "branching over a file target: one branch per file" setup = [
    SourceFixtures,
    FileFixtures,
] begin
    mktempdir() do dir
        code = """
        p = assemble_pipeline(
            target(:inputs, () -> ["a.txt", "b.txt"]; format = :file),
            target(:sizes, inputs -> filesize(inputs); pattern = :inputs),
            target(:total, sizes -> sum(sizes)),
        )
        """
        write_files(dir, "a.txt" => "123", "b.txt" => "45")
        s = build_source(code, dir)
        @test length(s.branches[:sizes]) == 2
        @test read_values(dir, :total) == (5,)
        write_files(dir, "b.txt" => "4567")
        s = build_source(code, dir)
        @test length(s.branches[:sizes]) == 1
        @test read_values(dir, :total) == (7,)
    end
end

@testitem "static branching: generated targets, closures and an explicit combine" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(third) = """
        models = (:ols, :lasso, $third)
        fits = [target(Symbol(:fit_, i), () -> string(m)) for (i, m) in enumerate(models)]
        p = assemble_pipeline(
            fits,
            target(:all_fits, (xs...) -> join(xs, ","); deps = [Symbol(:fit_, i) for i in 1:3]),
        )
        """
        @test build_source(code(":ridge"), dir).built == [:fit_1, :fit_2, :fit_3, :all_fits]
        @test read_values(dir, :all_fits) == ("ols,lasso,ridge",)
        s = build_source(
            code(":elasticnet"),
            dir,
        ) # same source text, different captured value
        @test s.built == [:fit_3, :all_fits]
        @test s.skipped == [:fit_1, :fit_2]
        @test read_values(dir, :all_fits) == ("ols,lasso,elasticnet",)
    end
end

@testitem "outdated_targets and dot_graph understand branching targets" setup = [
    SourceFixtures,
    BranchFixtures,
] begin
    mktempdir() do dir
        build_source(grid_code(), dir)
        @test isempty(outdated_source(grid_code(), dir))
        @test outdated_source(grid_code(; elements = "[1, 2, 4]"), dir) ==
            [
                (name = :grid, reason = :command_changed),
                (name = :fits, reason = :upstream_outdated),
                (name = :summary, reason = :upstream_outdated),
            ]
        m, _ = load_source(grid_code(); dir)
        p = Base.invokelatest(getproperty, m, :p)
        dot = string(dot_graph(p; store = joinpath(dir, "_targets"), root = dir))
        @test occursin("label=\"fits [3]\"", dot)
        @test !occursin("label=\"summary [", dot)
    end
end

@testitem "branching loads upstream branch objects lazily with bounded prefetch" begin
    const PREFETCH_READS = Ref(0)
    struct CountingFormat <: Archer.StorageFormat end
    Archer.storage_format(::Val{:counting_prefetch}) = CountingFormat()
    Archer.format_name(::CountingFormat) = :counting_prefetch
    Archer.extension(::CountingFormat) = "jls"
    Archer.write_value(::CountingFormat, path::AbstractString, v) =
        Archer.write_value(Archer.JLSFormat(), path, v)
    function Archer.read_value(::CountingFormat, path::AbstractString)
        PREFETCH_READS[] += 1
        return Archer.read_value(Archer.JLSFormat(), path)
    end

    mktempdir() do dir
        store = joinpath(dir, "_targets")
        fmt = CountingFormat()
        seen_at_run = Int[]
        p = assemble_pipeline(
            target(:grid, () -> collect(1:5)),
            target(:fits, grid -> grid * 10; pattern = :grid, format = fmt),
            target(
                :preds,
                fits -> (push!(seen_at_run, PREFETCH_READS[]); fits + 1);
                pattern = :fits,
            ),
        )
        # initial build: fits values are produced into store, preds reads them lazily
        make_targets(p; store, root = dir, io = devnull, jobs = 1, prefetch = 0)
        @test read_target(:preds; store) == [11, 21, 31, 41, 51]

        # rebuild only preds with prefetch = 0: each branch is read only right before it runs
        PREFETCH_READS[] = 0
        empty!(seen_at_run)
        make_targets(
            p;
            store,
            root = dir,
            io = devnull,
            names = [:preds],
            force = true,
            jobs = 1,
            prefetch = 0,
        )
        @test seen_at_run == [1, 2, 3, 4, 5]

        # with prefetch = 2: running branch 1 has prefetched at most 2 upcoming branches (<= 3 total)
        PREFETCH_READS[] = 0
        empty!(seen_at_run)
        make_targets(
            p;
            store,
            root = dir,
            io = devnull,
            names = [:preds],
            force = true,
            jobs = 1,
            prefetch = 2,
        )
        @test length(seen_at_run) == 5
        @test seen_at_run[1] <= 3
        @test seen_at_run[2] <= 4
        @test seen_at_run[end] == 5
        @test_throws ArgumentError make_targets(p; store, root = dir, io = devnull, prefetch = -1)
    end
end
