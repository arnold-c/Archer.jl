function plain_targets(ts)
    ds = declarations(ts)
    all(d -> d isa PlainDeclaration, ds) ||
        throw(ArgumentError(
            "map_targets/combine_targets expects plain `target()` values (inside `@targets`, use `@map_targets`)",
        ))
    return Target[(d::PlainDeclaration).target for d in ds]
end

"""
    map_targets(template, values; names = nothing)

Static branching: call `template(value)` for each element of `values` and give
every target it returns a suffix, so `:fit` becomes `:fit_ols`. A dependency (or
`pattern`) naming another target from the same template call is renamed with
the same suffix; any other dependency is left alone. `template` returns a
target or a collection of targets.

Returns a `NamedTuple` mapping each template name to its generated targets
(`m.fit == [fit_ols, fit_lasso]`); pass it to [`assemble_pipeline`](@ref) and
combine a group with [`combine_targets`](@ref).

Suffixes come from `names` when given: a collection with one suffix per
element, or a function of the element. Otherwise, for each element:

- the key, when `values` is a `NamedTuple` or `AbstractDict`;
- the element itself, when it is a `Symbol`, string or integer, or a tuple of
  those (joined with `_`, for crossings from `Iterators.product`);
- its position (1, 2, ...) otherwise.

```julia
m = map_targets((ols = OLS(), lasso = Lasso(0.1))) do model
    (
        target(:fit, raw -> fit(model, raw)),          # fit_ols, fit_lasso
        target(:summary, fit -> summarize(fit)),       # depends on fit_ols / fit_lasso
    )
end
assemble_pipeline(target(:raw, load), m, combine_targets(:all, (xs...) -> reduce(vcat, xs), m.summary))
```
"""
function map_targets(template, values; names = nothing)
    elements = map_elements(values)
    suffixes = map_suffixes(values, elements, names)
    branches = map(
        (v, s) -> suffix_branch(plain_targets(template(v)), s),
        elements,
        suffixes,
    )
    return group_by_template(branches)
end

"""
    combine_targets(name, f, targets...; kwargs...)

A target that depends on every target in `targets` (which may be nested
collections, such as a group from [`map_targets`](@ref)) and passes their values to
`f` positionally, in order. Keyword arguments go to [`target`](@ref).
"""
combine_targets(name::Symbol, f, ts...; kwargs...) = target(
    name,
    f;
    deps = [t.name for t in plain_targets(ts)],
    kwargs...,
)

map_elements(xs::Union{NamedTuple, AbstractDict}) = collect(Base.values(xs))
map_elements(xs) = vec(collect(xs))

function map_suffixes(values, elements, names)
    suffixes = string.(given_suffixes(values, elements, names))
    length(suffixes) == length(elements) ||
        throw(ArgumentError(
            "map_targets: `names` has $(length(suffixes)) suffixes for $(length(elements)) values",
        ))
    dup = findfirst(s -> count(==(s), suffixes) > 1, suffixes)
    dup === nothing ||
        throw(ArgumentError(
            "map_targets: suffix `$(suffixes[dup])` is used more than once; pass `names = ...`",
        ))
    return suffixes
end

given_suffixes(values, elements, names::Function) = map(names, elements)
given_suffixes(values, elements, names) = vec(collect(names))
given_suffixes(values::Union{NamedTuple, AbstractDict}, elements, ::Nothing) = collect(keys(
    values,
))
given_suffixes(values, elements, ::Nothing) = [
    default_suffix(v, i)
    for (i, v) in enumerate(elements)
]

const SimpleValue = Union{Symbol, AbstractString, Integer}
default_suffix(v::SimpleValue, i) = v
default_suffix(v::Tuple{Vararg{SimpleValue}}, i) = join(v, "_")
default_suffix(v, i) = i

function suffix_branch(ts::Vector{Target}, suffix::AbstractString)
    local_names = Set(t.name for t in ts)
    rename(n) = n in local_names ? branch_name(n, suffix) : n
    return [
        t.name => with_fields(
            t;
            name = rename(t.name),
            deps = rename.(t.deps),
            pattern = map_names(rename, t.pattern),
            group = t.name,
            expansion = t.expansion === nothing ? t.name : branch_name(t.expansion, suffix),
        )
        for t in ts
    ]
end

function branch_name(name::Symbol, suffix::AbstractString)
    new = Symbol(name, :_, suffix)
    Base.isidentifier(new) ||
        throw(ArgumentError(
            "map_targets: suffix `$suffix` gives `$new`, which is not a valid target name; pass `names = ...`",
        ))
    return new
end

# `branches` holds `template name => generated target` pairs, one vector per value.
function group_by_template(branches)
    bases = Symbol[]
    by_base = Dict{Symbol, Vector{Target}}()
    for branch in branches, (base, t) in branch
        if !haskey(by_base, base)
            push!(bases, base)
            by_base[base] = Target[]
        end
        push!(by_base[base], t)
    end
    return NamedTuple{Tuple(bases)}(Tuple(by_base[b] for b in bases))
end

@testitem "mapped targets record the expansion they belong to, nested or not" begin
    using Archer
    expansions(ts) = Dict(t.name => t.expansion for t in ts)
    p = @pipeline begin
        @target settings = 1
        @map_targets((a = 1, b = 2)) do bundle
            @target tuning = bundle + settings
            @map_targets(1:2) do k
                @target chain = tuning + k
            end
        end
    end
    e = expansions(p.targets)
    @test e[:settings] === nothing
    @test e[:tuning_a] == e[:tuning_b] == :tuning
    @test e[:chain_1_a] == e[:chain_2_a] == :chain_a
    @test e[:chain_1_b] == :chain_b
    # map_targets, the same way
    m = map_targets((a = 1, b = 2)) do v
        (target(:tuning, () -> v), map_targets(k -> target(:chain, () -> v + k), 1:2))
    end
    e = expansions(Iterators.flatten(values(m)))
    @test e[:tuning_a] == :tuning
    @test e[:chain_1_a] == e[:chain_2_a] == :chain_a
    @test e[:chain_2_b] == :chain_b
end

@testitem "map_targets suffixes: keys, simple values, positions or given names" begin
    using Archer
    names_for(values; kw...) = [
        t.name
        for t in map_targets(v -> target(:x, () -> v), values; kw...).x
    ]
    struct Spec
        alpha::Float64
    end
    @test names_for((:ols, :lasso)) == [:x_ols, :x_lasso]
    @test names_for([1, 3]) == [:x_1, :x_3]
    @test names_for((ols = Spec(1), lasso = Spec(2))) == [:x_ols, :x_lasso]
    @test names_for(Dict(:a => Spec(1))) == [:x_a]
    @test names_for(Iterators.product((:a, :b), (1, 2))) == [:x_a_1, :x_b_1, :x_a_2, :x_b_2]
    @test names_for([Spec(1), Spec(2)]) == [:x_1, :x_2]
    @test names_for([Spec(1), Spec(2)]; names = s -> Int(s.alpha * 10)) == [:x_10, :x_20]
    @test names_for([Spec(1), Spec(2)]; names = (:lo, :hi)) == [:x_lo, :x_hi]
end

@testitem "map_targets renames dependencies within a branch only" setup = [JETChecks] begin
    using Archer
    template(k) = (
        target(:grid, () -> [1, 2]),
        target(:fit, (raw, grid) -> (k, raw, grid); pattern = :grid),
        target(:summary, fit -> fit),
    )
    m = map_targets(template, (:a, :b))
    @test_call map_targets(template, (:a, :b))
    @test_call map_targets(template, (a = 1, b = 2); names = string)
    @test keys(m) == (:grid, :fit, :summary)
    @test [t.name for t in m.fit] == [:fit_a, :fit_b]
    @test m.fit[2].deps == [:raw, :grid_b]
    @test m.fit[2].pattern == :grid_b
    @test m.summary[1].deps == [:fit_a]
    all = combine_targets(:all, (xs...) -> xs, m.summary)
    @test all.deps == [:summary_a, :summary_b]
    @test_call combine_targets(:all, (xs...) -> xs, m.summary)
    p = assemble_pipeline(target(:raw, () -> 1), m, all)
    @test p.order == [:raw, :grid_a, :grid_b, :fit_a, :fit_b, :summary_a, :summary_b, :all]
end

@testitem "map_targets errors name the problem and suggest `names`" begin
    using Archer
    make(values; kw...) = map_targets(v -> target(:x, () -> v), values; kw...)
    @test_throws "used more than once" make([1, 1])
    @test_throws "not a valid target name" make(["a b"])
    @test_throws "not a valid target name" make([-1])
    @test_throws "2 suffixes for 3 values" make(1:3; names = (:a, :b))
end

@testitem "map_targets: changing one value rebuilds only its branch" setup = [
    SourceFixtures,
] begin
    mktempdir() do dir
        code(lasso) = """
        m = map_targets((ols = 1, lasso = $lasso)) do w
            (target(:fit, raw -> raw * w), target(:summary, fit -> fit + 1))
        end
        p = assemble_pipeline(target(:raw, () -> 10), m, combine_targets(:all, (xs...) -> sum(xs), m.summary))
        """
        @test build_source(code(2), dir).built ==
            [:raw, :fit_ols, :fit_lasso, :summary_ols, :summary_lasso, :all]
        @test read_values(dir, :all) == (32,)
        s = build_source(code(3), dir)
        @test s.built == [:fit_lasso, :summary_lasso, :all]
        @test read_values(dir, :all) == (42,)
    end
end
