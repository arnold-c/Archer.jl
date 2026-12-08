## Batched replication
##
## Thousands of one-rep branches each cost a record, an object file and hashing.
## `replicate_targets` instead runs `reps` replications per branch over `batches` branches.
## Measured on a 2000-branch target: about 2.5 ms per built branch (object
## writes ~0.5 ms, records ~0.15 ms, the rest scheduling, logging and hashing)
## and 0.5 ms per up-to-date branch, so batching, not a cheaper record format,
## is what pays off.

"The seed of global replication index `rep` (see [`replicate_targets`](@ref))."
function rep_seed(rep::Integer, base::Union{Nothing, UInt64} = something(CURRENT_TARGET_SEED[], CURRENT_SEED[], Some(nothing)))
    base === nothing && return nothing
    return parse(UInt64, canonical_hash((:rep, base, Int(rep)))[1:16]; base = 16)
end

"""
    replicate_targets(name, f; batches, reps, deps = nothing, kwargs...)

Run `f` `batches * reps` times, as `batches` branches of `reps` replications
each, for simulations with many cheap repetitions. `f` takes the values of its
dependencies (by argument name, or `deps`) and each replication runs with its
own seed, derived from the branch seed and its index, so results do not depend
on how the work is batched across runs. Returns three targets: `name_batch`
(the batch numbers), `name_batches` (one branch per batch) and `name`, the
vector of all replications in order, which is what consumers should use.
Other keyword arguments go to the batch target (see [`target`](@ref)).
"""
function replicate_targets(
    name::Symbol,
    f;
    batches::Integer,
    reps::Integer,
    deps::Union{Nothing, AbstractVector{Symbol}} = nothing,
    kwargs...,
)
    dependencies = deps === nothing ? arg_names(f, name) : collect(Symbol, deps)
    return rep_targets(name, f, (), dependencies; batches, reps, kwargs...)
end

# `leading` arguments are passed to `f` before its dependencies. They are captured
# by the batch target's closure, so they are part of its command hash.
function rep_targets(
    name::Symbol,
    f,
    leading::Tuple,
    dependencies;
    batches,
    reps,
    kwargs...,
)
    reps >= 1 || throw(ArgumentError("replicate_targets: batches and reps must be positive"))
    n = Int(reps)
    return batch_targets(
        name,
        (b, args...) -> run_reps(b, f, n, (leading..., args...)),
        dependencies;
        batches,
        kwargs...,
    )
end

# `run(batch, values...)` runs one batch, given the values of `dependencies`.
function batch_targets(name::Symbol, run, dependencies; batches, kwargs...)
    batches >= 1 || throw(ArgumentError("replicate_targets: batches and reps must be positive"))
    batch = Symbol(name, :_batch)
    runs = Symbol(name, :_batches)
    return [
        target(batch, () -> collect(1:Int(batches))),
        target(runs, run; deps = [batch; dependencies], pattern = batch, kwargs...),
        target(name, xs -> isempty(xs) ? Any[] : reduce(vcat, xs); deps = [runs]),
    ]
end

"Run `f(args...)` `reps` times for `batch`, each replication with a seed derived from its global index."
function run_reps(batch::Integer, f, reps::Int, args)
    offset = (Int(batch) - 1) * reps
    base = something(CURRENT_TARGET_SEED[], CURRENT_SEED[], Some(nothing))
    # For a MacroCommand, resolve scope and argument vector once per batch rather
    # than invoking `c.scope` and allocating `args` on every replication.
    if f isa MacroCommand
        scope = Base.invokelatest(f.scope)
        resolved = Vector{Any}(undef, length(f.refs))
        for i in eachindex(resolved, f.refs, f.inputs)
            resolved[i] = input_value(f.inputs[i], args, scope, f.refs[i])
        end
        return _run_reps_loop(offset, base, f.body, reps, resolved)
    end
    return _run_reps_loop(offset, base, f, reps, args)
end
# Backward-compatible 3-arg form (for any direct callers/tests).
run_reps(f, reps::Int, args) = run_reps(1, f, reps, args)

function _run_reps_loop(offset::Int, base::Union{Nothing, UInt64}, f, reps::Int, args)
    return map(1:reps) do r
        s = rep_seed(offset + r, base)
        if s === nothing
            return Base.invokelatest(f, args...)
        end
        Random.seed!(s)
        return with(() -> Base.invokelatest(f, args...), CURRENT_SEED => s)
    end
end

"""
    map_replicate_targets(name, f, values; batches, reps, names = nothing, deps = nothing, kwargs...)

[`replicate_targets`](@ref) for each element of `values`, as with [`map_targets`](@ref): `f`
receives the element first, then its dependencies. Returns the `map_targets` groups,
so `m.name` lists each element's vector of replications.
"""
function map_replicate_targets(
    name::Symbol,
    f,
    values;
    batches,
    reps,
    names = nothing,
    deps::Union{Nothing, AbstractVector{Symbol}} = nothing,
    kwargs...,
)
    dependencies = if deps === nothing
        all_args = arg_names(f, name)
        isempty(all_args) &&
            throw(ArgumentError(
                "map_replicate_targets `$name`: function must take at least one argument (the mapped value)",
            ))
        all_args[2:end]
    else
        collect(Symbol, deps)
    end
    return map_targets(values; names) do v
        rep_targets(name, f, (v,), dependencies; batches, reps, kwargs...)
    end
end

@testitem "replicate_targets batches replications reproducibly" setup = [
    SourceFixtures,
    JETChecks,
] begin
    @test_call replicate_targets(:draws, scale -> scale * rand(); batches = 2, reps = 3)
    code(batches, reps) = """
    p = assemble_pipeline(
        target(:scale, () -> 10),
        replicate_targets(:draws, scale -> scale * rand(); batches = $batches, reps = $reps),
        target(:n, draws -> length(draws)),
    )
    """
    mktempdir() do dir
        s = build_source(code(2, 3), dir)
        @test length(s.branches[:draws_batches]) == 2
        @test read_values(dir, :n) == (6,)
        draws = only(read_values(dir, :draws))
        @test allunique(draws) && all(d -> 0 <= d <= 10, draws)
        @test isempty(build_source(code(2, 3), dir).built)
        s = build_source(code(3, 3), dir) # one more batch: one new branch
        @test length(s.branches[:draws_batches]) == 1
        @test only(read_values(dir, :draws))[1:6] == draws
    end
end

@testitem "property: more batches extend the replications, and build only the new ones" setup = [
    Properties,
] begin
    pipeline(batches, reps) = assemble_pipeline(replicate_targets(:draws, () -> rand(); batches, reps))
    function build(p, store; jobs = 1)
        return make_targets(p; store, root = dirname(store), io = devnull, jobs)
    end
    fresh() = joinpath(mktempdir(), "_targets")

    report = @check config = check_config(;
        max_examples = 20,
    ) rng = property_rng() function batches_extend(
        batches = Data.Integers(1, 3),
        more = Data.Integers(1, 2),
        reps = Data.Integers(1, 3),
        jobs = Data.SampledFrom([1, 4]),
    )
        small, large, grown = fresh(), fresh(), fresh()
        build(pipeline(batches, reps), small)
        build(pipeline(batches + more, reps), large; jobs)
        build(pipeline(batches, reps), grown)
        s = build(pipeline(batches + more, reps), grown; jobs)
        draws = read_target(:draws; store = large)
        return allunique(draws) &&
            draws[1:(batches * reps)] == read_target(:draws; store = small) &&
            read_target(:draws; store = grown) == draws &&
            length(s.branches[:draws_batches]) == more
    end
    @test check_result(report).holds
end

@testitem "map_replicate_targets replicates per value" setup = [JETChecks] begin
    m = map_replicate_targets(:sim, (mu, n) -> mu + n, (a = 1, b = 100); batches = 2, reps = 2)
    @test_call map_replicate_targets(:sim, (mu, n) -> mu + n, (a = 1, b = 100); batches = 2, reps = 2)
    p = assemble_pipeline(target(:n, () -> 0.5), m)
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        make_targets(p; store, root = dir, io = devnull)
        @test read_target(:sim_a; store) == fill(1.5, 4)
        @test read_target(:sim_b; store) == fill(100.5, 4)
    end
end


@testitem "replicate_targets seeds do not depend on batching and keep concrete element type" setup = [
    SourceFixtures,
] begin
    code(batches, reps) = """
    p = assemble_pipeline(
        replicate_targets(:draws, () -> rand(); batches = $batches, reps = $reps),
    )
    """
    mktempdir() do d1
        mktempdir() do d2
            build_source(code(2, 6), d1)
            build_source(code(4, 3), d2)
            v1 = only(read_values(d1, :draws))
            v2 = only(read_values(d2, :draws))
            @test v1 == v2
            @test v1 isa Vector{Float64}
            @test length(v1) == 12
        end
    end
end
