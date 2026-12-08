## Julia-version-independent encoding of expressions and plain data
##
## `Expr` printing and the `Serialization` format may change between Julia
## releases, so everything that is persisted as a hash goes through this single
## tagged, length-prefixed byte encoding instead. `LineNumberNode`s are ignored
## so that moving code does not change its hash.

"""
    Archer.canonical_key(x)

Extension point for canonical hashing of custom (especially mutable) types used
as globals, closure captures, `@map_targets` values, or dynamic branch elements. Return
plain Julia data (e.g. a `Tuple` or `NamedTuple`) representing `x`'s semantic
identity, or `nothing` (the default) to use Archer's built-in rules.

Archer automatically prefixes the returned representation with `typeof(x)` so
distinct types never collide.
"""
canonical_key(::Any) = nothing
canonical_key(r::Regex) = (r.pattern, r.compile_options, r.match_options)
canonical_key(d::Dates.TimeType) = Dates.value(d)

# Streaming SHA-256 sink so `canonical_hash` does not allocate a full byte buffer
# for large arrays or nested data structures.
mutable struct SHA256Sink <: IO
    const ctx::SHA.SHA256_CTX
    const buf::Vector{UInt8}
    len::Int
end
SHA256Sink() = SHA256Sink(SHA.SHA256_CTX(), Vector{UInt8}(undef, 4096), 0)

function flush_sink!(s::SHA256Sink)
    s.len == 0 && return nothing
    SHA.update!(s.ctx, @view s.buf[1:s.len])
    s.len = 0
    return nothing
end

function Base.write(s::SHA256Sink, b::UInt8)
    s.len == length(s.buf) && flush_sink!(s)
    s.len += 1
    @inbounds s.buf[s.len] = b
    return 1
end

function Base.unsafe_write(s::SHA256Sink, p::Ptr{UInt8}, n::UInt)
    n == 0 && return UInt(0)
    if s.len + n <= length(s.buf)
        GC.@preserve s unsafe_copyto!(pointer(s.buf, s.len + 1), p, n)
        s.len += Int(n)
    else
        flush_sink!(s)
        if n >= length(s.buf)
            SHA.update!(s.ctx, unsafe_wrap(Array, p, n))
        else
            GC.@preserve s unsafe_copyto!(pointer(s.buf, 1), p, n)
            s.len = Int(n)
        end
    end
    return n
end

function finish_sink!(s::SHA256Sink)
    flush_sink!(s)
    return bytes2hex(SHA.digest!(s.ctx))
end

canonical_bytes(x) = (io = IOBuffer(); write_canonical(io, x); take!(io))

"Hex SHA-256 of the canonical encoding of `x`."
function canonical_hash(x)
    s = SHA256Sink()
    write_canonical(s, x)
    return finish_sink!(s)
end

# Hex SHA-256 of a collection of already-computed hashes or strings, order-independent.
combine_hashes(hashes) = bytes2hex(SHA.sha256(
    join(sort!(collect(String, hashes)), "\n")::String,
))

# Types are written with their module path relative to Base, not to Main: how a
# type prints in Main depends on what the session happens to have loaded (for
# example a package exporting a name that clashes with one of ours), and the
# hash must be the same in every process.
# Generated names (see `stable_name`) are written without their counters.
type_string(T) = strip_counters(sprint(show, T; context = :module => Base))

# Julia numbers the functions it generates (keyword bodies `#f#12`, anonymous
# functions `#3#4`, closures `#f##0`) from a counter shared by the whole module,
# so their numbers change whenever code defined earlier in the module does, and
# differ between a fresh session and one where Revise re-evaluated code. A `#`
# never precedes a digit in other names that reach a hash.
strip_counters(s::AbstractString) = replace(s, r"(?<=#)\d+" => "")

"""
    stable_name(name::Symbol)

`name` without the module-wide counters of generated functions: `#f#12`
becomes `#f#` and `#3#4` becomes `##`. Other names are unchanged. What a
generated function does is hashed from its definition, not its name.
"""
stable_name(name::Symbol) = startswith(String(name), '#') ?
    Symbol(strip_counters(String(name))) :
    name

"Whether `T` is the type of a function Julia generated: an anonymous function or closure."
is_generated_function_type(T) = T isa DataType &&
    T <: Function &&
    startswith(String(nameof(T)), '#')

function write_tagged(io::IO, tag::Char, payload::AbstractString)
    write(io, UInt8(tag))
    write(io, string(ncodeunits(payload)), UInt8(':'), payload)
end

write_count(io::IO, tag::Char, n::Integer) = (write(io, UInt8(tag), string(n), UInt8(':')))

write_canonical(io::IO, ::Nothing) = write(io, UInt8('N'))
write_canonical(io::IO, ::Missing) = write(io, UInt8('m'))
write_canonical(io::IO, x::Bool) = write(io, UInt8('B'), x ? UInt8('1') : UInt8('0'))
function write_canonical(io::IO, x::Integer)
    write_tagged(io, 'I', string(type_string(typeof(x)), ":", x))
end
function write_canonical(io::IO, x::AbstractFloat)
    payload = isprimitivetype(typeof(x)) ? bitstring(x) : string(x)
    write_tagged(io, 'F', string(type_string(typeof(x)), ":", payload))
end
write_canonical(io::IO, x::AbstractString) = write_tagged(io, 'S', String(x))
write_canonical(io::IO, x::Symbol) = write_tagged(io, 'Y', String(x))
write_canonical(io::IO, x::Char) = write_tagged(io, 'C', string(UInt32(x)))
write_canonical(io::IO, x::Module) = write_tagged(io, 'O', string(x))
write_canonical(io::IO, x::Type) = write_tagged(io, 'K', type_string(x))
write_canonical(io::IO, x::GlobalRef) = write_tagged(io, 'G', string(x.mod, ".", x.name))
write_canonical(io::IO, x::QuoteNode) = (
    write(io, UInt8('Q'));
    write_canonical(io, x.value)
)

function write_each(io::IO, tag::Char, xs, n::Integer = length(xs))
    write_count(io, tag, n)
    for x in xs
        write_canonical(io, x)
    end
end

write_canonical(io::IO, x::Tuple) = write_each(io, 'T', x)
write_canonical(io::IO, x::NamedTuple) = (
    write_each(io, 'M', keys(x));
    write_each(io, 'v', values(x))
)
write_canonical(io::IO, x::Pair) = write_each(io, 'P', (x.first, x.second))
function write_canonical(io::IO, x::AbstractArray{T}) where {T}
    if x isa Array
        write_tagged(io, 'A', string(type_string(T), size(x)))
    else
        # Distinguish non-Array AbstractArrays (e.g. UnitRange, OffsetArray, SVector)
        # by their concrete type and axes while preserving golden hashes for `Array`.
        write_tagged(io, 'A', string(type_string(typeof(x)), ":", axes(x)))
    end
    write_count(io, 'a', length(x))
    # Fast path for homogeneous primitive numeric arrays: hoist `type_string(T)`
    # outside the loop instead of running `sprint` + regex on every element.
    if isconcretetype(T) && T <: Integer && T !== Bool
        prefix = type_string(T) * ":"
        for v in x
            write_tagged(io, 'I', string(prefix, v))
        end
    elseif isconcretetype(T) && T <: AbstractFloat && isprimitivetype(T)
        prefix = type_string(T) * ":"
        for v in x
            write_tagged(io, 'F', string(prefix, bitstring(v)))
        end
    else
        for i in eachindex(x)
            if isassigned(x, i)
                write_canonical(io, x[i])
            else
                write(io, UInt8('_'))
            end
        end
    end
end

# Unordered collections are encoded in a canonical order of their element encodings.
function write_unordered(io::IO, tag::Char, encoded::Vector{Vector{UInt8}})
    write_count(io, tag, length(encoded))
    foreach(e -> write(io, e), sort!(encoded))
end

write_canonical(io::IO, x::AbstractDict) = write_unordered(
    io,
    'D',
    [canonical_bytes(k => v) for (k, v) in x],
)
write_canonical(io::IO, x::AbstractSet) = write_unordered(
    io,
    'H',
    [canonical_bytes(e) for e in x],
)

function write_canonical(io::IO, x::Expr)
    args = filter(a -> !(a isa LineNumberNode), x.args)
    write_tagged(io, 'E', String(x.head))
    write_each(io, 'e', args)
end
write_canonical(io::IO, ::LineNumberNode) = nothing

# Anonymous functions and closures by what they do (the hashes of their
# methods' definitions, see `method_hash`) and the values they capture, since
# their type names carry module-wide counters. Methods are sorted so that their
# order does not matter.
function write_closure(io::IO, f)
    write_tagged(io, 'L', type_string(typeof(f)))
    write_each(io, 'l', sort!([something(method_hash(m).hash, "") for m in methods(f)]))
    names = sort!(collect(fieldnames(typeof(f))))
    write_count(io, 'r', length(names))
    for n in names
        if isdefined(f, n)
            write_canonical(io, getfield(f, n))
        else
            write(io, UInt8('_'))
        end
    end
end

# Custom `canonical_key` hooks, then plain immutable structs by type name and
# fields; anything else falls back to Serialization, which is not guaranteed
# stable across Julia versions.
function write_canonical(io::IO, x::T) where {T}
    key = canonical_key(x)
    if key !== nothing
        write_tagged(io, 'X', type_string(T))
        write_canonical(io, key)
    elseif is_generated_function_type(T)
        write_closure(io, x)
    elseif x isa Function && Base.issingletontype(T)
        write_tagged(io, 'U', type_string(T))
    elseif isstructtype(T) && !ismutabletype(T)
        write_tagged(io, 'R', type_string(T))
        write_count(io, 'r', nfields(x))
        for i in 1:nfields(x)
            if isdefined(x, i)
                write_canonical(io, getfield(x, i))
            else
                write(io, UInt8('_'))
            end
        end
    else
        @warn "hashing a value of type $T with Serialization, which is not stable across Julia versions" _id = Symbol(
            string(T),
        ) maxlog = 1
        buf = IOBuffer()
        Serialization.serialize(buf, x)
        write_tagged(io, 'Z', String(take!(buf)))
    end
end

@testitem "types are encoded independently of what Main has loaded" begin
    using Archer: type_string
    @test type_string(Archer.Cross) == "Archer.Cross" # even after `using Archer`
    @test type_string(Int) == "Int64"
    @test type_string(Vector{Union{Symbol, Archer.Pattern}}) ==
        "Vector{Union{Archer.Pattern, Symbol}}"
end

@testitem "canonical hash distinguishes values and ignores ordering of unordered collections" setup = [
    JETChecks,
] begin
    using Archer: canonical_hash
    @test canonical_hash(1) != canonical_hash(1.0)
    @test canonical_hash(1) != canonical_hash(Int32(1))
    @test canonical_hash("a") != canonical_hash(:a)
    @test canonical_hash((1, 2)) != canonical_hash([1, 2])
    @test canonical_hash([1, 2]) != canonical_hash([2, 1])
    @test canonical_hash([1 2; 3 4]) != canonical_hash([1 3; 2 4])
    @test canonical_hash(Dict(:a => 1, :b => 2)) == canonical_hash(Dict(:b => 2, :a => 1))
    @test canonical_hash(Set([1, 2, 3])) == canonical_hash(Set([3, 2, 1]))
    @test canonical_hash((a = 1, b = 2)) != canonical_hash((b = 1, a = 2))
    @test canonical_hash(["ab", "c"]) != canonical_hash(["a", "bc"]) # length-prefixed
    @test canonical_hash(1 // 2) == canonical_hash(1 // 2)
    @test canonical_hash(nothing) != canonical_hash(missing)
    @test_call canonical_hash((
        1,
        1.0,
        "a",
        :a,
        'c',
        [1 2; 3 4],
        Dict(:a => 1),
        Set([1]),
        (a = 1,),
        1 // 2,
        nothing,
        missing,
        :(f(x)),
    ))
end

@testitem "property: canonical hash identifies values up to the order of unordered collections" setup = [
    Properties,
] begin
    using Archer: canonical_hash
    values = plain_values()

    "Whether `x` and `y` have the same types and values throughout, in any order inside dicts and sets."
    same(x, y) = typeof(x) == typeof(y) && same_parts(x, y)
    same_parts(x, y) = isequal(x, y)
    same_parts(x::AbstractArray, y) = size(x) == size(y) && all(same.(x, y))
    same_parts(x::Union{Tuple, NamedTuple}, y) = all(same.(Tuple(x), Tuple(y)))
    same_parts(x::Pair, y) = same(x.first, y.first) && same(x.second, y.second)
    same_parts(x::Expr, y) = x.head === y.head &&
        same_parts(
            filter(a -> !(a isa LineNumberNode), x.args),
            filter(a -> !(a isa LineNumberNode), y.args),
        )
    same_parts(x::Union{AbstractDict, AbstractSet}, y) = length(x) == length(y) &&
        all(a -> any(b -> same(a, b), y), x)

    # `x` with `g` applied to its parts. Dicts and sets are refilled in reverse into
    # larger tables, which usually changes the order they iterate in.
    refill(x, pairs) = foldl(push!, reverse(pairs); init = sizehint!(empty(x), 64))
    map_parts(g, x) = x
    map_parts(g, x::Array{Any}) = reshape(Any[g(a) for a in x], size(x))
    map_parts(g, x::Union{Tuple, NamedTuple}) = map(g, x)
    map_parts(g, x::Pair) = g(x.first) => g(x.second)
    map_parts(g, x::Dict{Any, Any}) = refill(x, [g(k) => g(v) for (k, v) in x])
    map_parts(g, x::Set{Any}) = refill(x, [g(a) for a in x])
    map_parts(g, x::Expr) = Expr(x.head, map(g, x.args)...)
    reordered(x) = map_parts(reordered, x)
    function with_line_numbers(x)
        y = map_parts(with_line_numbers, x)
        y isa Expr || return y
        return Expr(
            y.head,
            (a for arg in y.args for a in (LineNumberNode(7, :here), arg))...
        )
    end

    # A near miss: a value of another type or sign, or a container of another kind.
    twin(x::Int) = Int32(x)
    twin(x::Int32) = Int(x)
    twin(x::Float64) = -x # 0.0 and -0.0 too
    twin(x::Bool) = Int(x)
    twin(x::String) = Symbol(x)
    twin(x::Symbol) = String(x)
    twin(x::Char) = string(x)
    twin(::Nothing) = missing
    twin(::Missing) = nothing
    twin(x::Vector{Any}) = Tuple(x)
    twin(x::Matrix{Any}) = vec(x)
    twin(x::Tuple) = Any[x...]
    twin(x::NamedTuple) = Tuple(x)
    twin(x::Pair) = (x.first, x.second)
    twin(x::Dict{Any, Any}) = Set{Any}(x)
    twin(x::Set{Any}) = Any[x...]
    twin(x::Expr) = Expr(x.head === :call ? :tuple : :call, x.args...)
    "`x` with its `k[]`th part, depth first and itself first, swapped for its twin."
    function twin_at(x, k::Ref{Int})
        (k[] -= 1) == 0 && return twin(x)
        return map_parts(y -> twin_at(y, k), x)
    end
    count_parts(x) = (k = Ref(0); twin_at(x, k); -k[]) # `k` never reaches 0

    report = @check config = check_config(;
        max_examples = 1000,
    ) rng = property_rng() function hash_identifies_values(
        x = values,
        y = values,
        k = Data.Integers(1, 40),
    )
        h = canonical_hash(x)
        h == canonical_hash(deepcopy(x)) || return false
        h == canonical_hash(reordered(x)) || return false
        h == canonical_hash(with_line_numbers(x)) || return false
        near = twin_at(x, Ref(mod1(k, count_parts(x))))
        (h == canonical_hash(near)) == same(x, near) || return false
        return (h == canonical_hash(y)) == same(x, y)
    end
    @test check_result(report).holds
end

@testitem "canonical hash of expressions ignores line numbers and formatting" begin
    using Archer: canonical_hash
    a = Meta.parse("function f(x)\n    # comment\n    x + 1\nend")
    b = Meta.parse("function f(x) x+1 end")
    c = Meta.parse("function f(x)\n    x + 2\nend")
    @test canonical_hash(a) == canonical_hash(b)
    @test canonical_hash(a) != canonical_hash(c)
    @test canonical_hash(:(f(x))) != canonical_hash(:(g(x)))
    @test canonical_hash(:(a.b)) == canonical_hash(Meta.parse("a.b"))
end

@testitem "canonical hash is stable: golden values" begin
    using Archer: canonical_hash
    # If these change, hashes persisted by older versions or other Julia
    # versions would no longer match and users would see spurious rebuilds.
    @test canonical_hash(Meta.parse("function f(x)\n x + 1\nend")) ==
        "59872c26ddfbd709d0b17a2f716d7ca0e513e51314b42e1ab2d43705c1329445"
    @test canonical_hash((a = 1, b = "two", c = [1.0, 2.0], d = Dict(:k => 'v'))) ==
        "3093e8c336749dd9afbbaa2a5afd94f104aad5e094c775c71108e4f862a170d8"
end

@testitem "canonical hash is identical across processes" begin
    using Archer: canonical_hash
    expr = "canonical_hash((x = [1, 2, 3], y = Dict(:a => 'b'), z = :(f(g(1)))))"
    here = canonical_hash((x = [1, 2, 3], y = Dict(:a => 'b'), z = :(f(g(1)))))
    project = dirname(Base.active_project())
    cmd = `$(Base.julia_cmd()) --startup-file=no --project=$project -e "using Archer; print($(string("Archer.", expr)))"`
    @test read(cmd, String) == here
end


@testitem "canonical_key handles custom mutable structs, Regex, BigFloat, and non-Array ranges" begin
    using Archer: canonical_hash
    using Dates
    mutable struct CustomModel
        param::Int
        _cache::Vector{Int}
    end
    Archer.canonical_key(m::CustomModel) = (m.param,)
    @test (@test_logs canonical_hash(CustomModel(1, [1, 2]))) ==
        (@test_logs canonical_hash(CustomModel(1, Int[])))
    @test canonical_hash(CustomModel(1, Int[])) != canonical_hash(CustomModel(2, Int[]))
    @test (@test_logs canonical_hash(r"abc")) != (@test_logs canonical_hash(r"def"))
    @test (@test_logs canonical_hash(Date(2026, 1, 1))) != canonical_hash(Date(2026, 1, 2))
    @test canonical_hash(BigFloat("1.5")) != canonical_hash(BigFloat("2.5"))
    @test canonical_hash(1:3) != canonical_hash([1, 2, 3])
    undef_vec = Vector{Any}(undef, 2)
    undef_vec[1] = 1
    @test canonical_hash(undef_vec) == canonical_hash(undef_vec)
end
