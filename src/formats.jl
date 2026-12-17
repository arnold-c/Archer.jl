## Storage formats
##
## How a target's value is written to and read from its object file. A format is
## a `StorageFormat` value; a target names one with a `Symbol` (`format = :jld2`)
## that `storage_format` resolves. File targets (`format = :file`) are a separate
## kind of target: they store paths, not objects, and have no `StorageFormat`.

"""
    StorageFormat

Supertype of storage formats. A format `F` defines

- `Archer.format_name(::F)::Symbol`, the name recorded in metadata,
- `Archer.extension(::F)::String`, the object file extension (without the dot),
- `Archer.write_value(::F, path, value)` and
- `Archer.read_value(::F, path)`,

and, to be selectable by name, `Archer.storage_format(::Val{name}) = F()`. A
format with options that reading needs also defines

- `Archer.format_options(::F)::Dict{String, Any}`, the options that differ from
  the defaults, as TOML values, recorded in metadata, and
- `Archer.with_options(::F, options)`, the format with recorded `options`.
"""
abstract type StorageFormat end

"""
    ExternalFormat

Supertype of external resource formats (targets that track external data rather
than storing an object in the store, such as [`FileFormat`](@ref) and
[`URLFormat`](@ref)). A custom format `E <: ExternalFormat` implements:

- `Archer.format_name(::E)::Symbol`
- `Archer.external_persist(::E, job, value)` -> `(consumer_value, value_hash, stored_namedtuple)`
- `Archer.external_exists(::E, root, record)::Bool`
- `Archer.external_changed(::E, root, record)::Bool`
- `Archer.external_reason(::E)::Symbol` (default `:external_changed`)
- `Archer.external_value(::E, record)` (default `file_value(record)`)
- `Archer.external_element_hashes(::E, record)` (default `file_element_hashes(record)`)

and optionally `Archer.external_format(::Val{name}) = E()` so it can be selected
by symbol (`format = :name`).
"""
abstract type ExternalFormat end

"External format for local files and directories (`format = :file`)."
struct FileFormat <: ExternalFormat end
format_name(::FileFormat) = :file

"External format for HTTP(S) URLs checked via `HEAD` (`format = :url`)."
struct URLFormat <: ExternalFormat end
format_name(::URLFormat) = :url

"""
    DocumentFormat()

External format for rendered document targets (`format = :document`) that
produce output files from tracked source/input files (see [`DocumentOutputs`](@ref)).
Outputs are exposed to downstream consumers and hashed into `value_hash`
(preserving early cutoff), while input files are tracked for invalidation only.
"""
struct DocumentFormat <: ExternalFormat end
format_name(::DocumentFormat) = :document

"The external format named `name`, e.g. `external_format(Val(:file))`."
function external_format end
external_format(::Val{:file}) = FileFormat()
external_format(::Val{:url}) = URLFormat()
external_format(::Val{:document}) = DocumentFormat()

has_external_format(name::Symbol) = hasmethod(external_format, Tuple{Val{name}})
is_external_format(::ExternalFormat) = true
is_external_format(name::Symbol) = has_external_format(name)
is_external_format(_) = false

resolve_external(f::ExternalFormat) = f
resolve_external(name::Symbol) = external_format(Val(name))

"Whether `t` tracks external data (such as `:file`, `:url`, or a custom `ExternalFormat`) instead of storing an object."
is_external(t) = is_external_format(t.format)

external_reason(::ExternalFormat) = :external_changed
external_reason(::FileFormat) = :file_changed
external_reason(::URLFormat) = :url_changed
external_reason(::DocumentFormat) = :file_changed
external_value(::ExternalFormat, record) = file_value(record)
external_element_hashes(::ExternalFormat, record) = file_element_hashes(record)
format_options(::ExternalFormat) = Dict{String, Any}()
with_options(f::ExternalFormat, options) = f

function available_external_formats()
    names = Symbol[]
    for m in methods(external_format)
        sig = Base.unwrap_unionall(m.sig)
        sig isa DataType && length(sig.parameters) >= 2 || continue
        arg = Base.unwrap_unionall(sig.parameters[2])
        if arg isa DataType && arg <: Val && !isempty(arg.parameters) && arg.parameters[1] isa Symbol
            push!(names, arg.parameters[1])
        end
    end
    return sort!(unique!(names))
end

"""
    format_options(format)::Dict{String, Any}

The options of `format` that differ from those of the format its name gives,
as TOML values. They are recorded in metadata, and `with_options` restores them
to read the object. Formats without options record none.
"""
format_options(::StorageFormat) = Dict{String, Any}()

"""
    with_options(format, options)

`format`, as its name gives it, with the `options` that `format_options`
recorded.
"""
with_options(format::StorageFormat, options) = format

"The format named `name`, e.g. `storage_format(Val(:jld2))`."
function storage_format end

"""
    JLD2Format()

The default format: any Julia value, through JLD2. User types must be defined in
a named module (not `_targets.jl`) to load again.
"""
struct JLD2Format <: StorageFormat end
storage_format(::Val{:jld2}) = JLD2Format()
format_name(::JLD2Format) = :jld2
extension(::JLD2Format) = "jld2"
write_value(::JLD2Format, path::AbstractString, value) = JLD2.jldsave(path; value)
read_value(::JLD2Format, path::AbstractString) = JLD2.load(path, "value")

"""
    JLSFormat()

Julia's Serialization: the fastest for arbitrary values, but a file can only be
read by the Julia version that wrote it, so these targets rebuild after a Julia
upgrade.
"""
struct JLSFormat <: StorageFormat end
storage_format(::Val{:jls}) = JLSFormat()
format_name(::JLSFormat) = :jls
extension(::JLSFormat) = "jls"
write_value(::JLSFormat, path::AbstractString, value) = Serialization.serialize(path, value)
read_value(::JLSFormat, path::AbstractString) = Serialization.deserialize(path)

"Whether objects in `format` can only be read by the Julia version that wrote them."
version_bound(::StorageFormat) = false
version_bound(::JLSFormat) = true

"What to suggest when an object in `format` fails to load."
load_hint(
    ::StorageFormat,
) = "If its type is defined in `_targets.jl`, move the type into a named module " *
    "(for example your project package) and load it with `using`."
load_hint(
    ::JLSFormat,
) = "Serialization files can only be read by the Julia version that wrote them; " *
    "rebuild the target with make_targets()."

const DEFAULT_FORMAT = JLD2Format()

## Structured text formats (`:toml`, `:yaml`, and extension `:json`)

"Insertion-ordered `AbstractDict{String, Any}` used to write deterministic sorted mappings."
struct SortedMap <: AbstractDict{String, Any}
    entries::Vector{Pair{String, Any}}
end
Base.length(m::SortedMap) = length(m.entries)
Base.iterate(m::SortedMap, state...) = iterate(m.entries, state...)
function Base.get(m::SortedMap, k, default)
    ks = string(k)
    for (ek, ev) in m.entries
        ek == ks && return ev
    end
    return default
end
Base.haskey(m::SortedMap, k) = any(p -> p.first == string(k), m.entries)

"""
    normalize_structured(x)

Recursively normalize mappings (`AbstractDict`, `NamedTuple`) into key-sorted
[`SortedMap`](@ref)s, `Tuple`s into `Vector`s, and `Symbol`s into `String`s so
structured text formats (`:json`, `:toml`, `:yaml`) write byte-deterministic
output regardless of `Dict` iteration order.
"""
function normalize_structured(x::AbstractDict)
    pairs_vec = Pair{String, Any}[string(k) => normalize_structured(v) for (k, v) in pairs(x)]
    sort!(pairs_vec; by = first)
    return SortedMap(pairs_vec)
end
function normalize_structured(x::NamedTuple)
    pairs_vec = Pair{String, Any}[string(k) => normalize_structured(v) for (k, v) in pairs(x)]
    sort!(pairs_vec; by = first)
    return SortedMap(pairs_vec)
end
normalize_structured(x::Tuple) = Any[normalize_structured(v) for v in x]
normalize_structured(x::AbstractVector) = Any[normalize_structured(v) for v in x]
normalize_structured(x::Symbol) = String(x)
normalize_structured(x) = x

"""
    TOMLFormat()

TOML text, for mappings (`AbstractDict` or `NamedTuple`) of TOML-compatible
values (numbers, booleans, strings, dates, arrays, nested tables). Keys are
written in sorted order for byte-deterministic caching. Reading returns a
`Dict{String, Any}`.
"""
struct TOMLFormat <: StorageFormat end
storage_format(::Val{:toml}) = TOMLFormat()
format_name(::TOMLFormat) = :toml
extension(::TOMLFormat) = "toml"
function write_value(::TOMLFormat, path::AbstractString, value)
    (value isa AbstractDict || value isa NamedTuple) ||
        throw(ArgumentError(
            "TOMLFormat requires a Dict or NamedTuple at the top level, got `$(typeof(value))`",
        ))
    normalized = normalize_structured(value)
    open(path, "w") do io
        TOML.print(io, normalized; sorted = true)
    end
    return path
end
read_value(::TOMLFormat, path::AbstractString) = TOML.parsefile(path)

"""
    YAMLFormat()

YAML text, for structured values (mappings, vectors, scalars, `nothing`).
Mappings (`AbstractDict` or `NamedTuple`) are written with sorted keys for
byte-deterministic caching. Reading returns the parsed YAML value (e.g.
`Dict{Any, Any}` for mappings).
"""
struct YAMLFormat <: StorageFormat end
storage_format(::Val{:yaml}) = YAMLFormat()
format_name(::YAMLFormat) = :yaml
extension(::YAMLFormat) = "yaml"
function write_value(::YAMLFormat, path::AbstractString, value)
    YAML.write_file(path, normalize_structured(value))
    return path
end
read_value(::YAMLFormat, path::AbstractString) = YAML.load_file(path)

## Formats implemented in package extensions. The types live here so that users
## can write `format = ArrowFormat(compress = :zstd)`; reading and writing are
## defined once the package is loaded.

"""
    ArrowFormat(; compress = nothing)

Arrow IPC files, for any Tables.jl table; `compress` may be `:lz4` or `:zstd`.
Needs `using Arrow`. Reading returns an `Arrow.Table` read into memory (not
memory-mapped, so the file can be replaced on Windows); use
`DataFrame(read_target(:x))` or `copy` for a mutable table.
"""
Base.@kwdef struct ArrowFormat <: StorageFormat
    compress::Union{Nothing, Symbol} = nothing
end
format_name(::ArrowFormat) = :arrow
extension(::ArrowFormat) = "arrow"
format_options(f::ArrowFormat) = f == ArrowFormat() ?
    Dict{String, Any}() :
    Dict{String, Any}("compress" => string(f.compress))
with_options(::ArrowFormat, options) = haskey(options, "compress") ?
    ArrowFormat(; compress = Symbol(options["compress"])) :
    ArrowFormat()

"""
    ParquetFormat()

Parquet files, for any Tables.jl table. Needs `using Parquet2`. Reading returns
a `Parquet2.Dataset`; use `DataFrame(read_target(:x))` for a table.
"""
struct ParquetFormat <: StorageFormat end
format_name(::ParquetFormat) = :parquet
extension(::ParquetFormat) = "parquet"

"""
    CSVFormat(; delim = ',')

CSV text, for any Tables.jl table; mainly for interchange (Arrow is faster).
Needs `using CSV`. Reading returns a `CSV.File`, read with the delimiter the
object was written with.
"""
Base.@kwdef struct CSVFormat <: StorageFormat
    delim::Char = ','
end
format_name(::CSVFormat) = :csv
extension(::CSVFormat) = "csv"
format_options(f::CSVFormat) = f == CSVFormat() ?
    Dict{String, Any}() :
    Dict{String, Any}("delim" => string(f.delim))
with_options(::CSVFormat, options) = haskey(options, "delim") ?
    CSVFormat(; delim = only(options["delim"])) :
    CSVFormat()

"""
    JSONFormat(; pretty = false)

JSON text, for structured values (dicts, named tuples, vectors, scalars,
`nothing`). Needs `using JSON`. Set `pretty = true` or an indent width (e.g.
`pretty = 2`) for formatted output. Mapping keys are written in sorted order for
byte-deterministic caching. Reading returns the parsed JSON value (e.g.
`JSON.Object{String, Any}`).
"""
Base.@kwdef struct JSONFormat <: StorageFormat
    pretty::Union{Bool, Int} = false
end
format_name(::JSONFormat) = :json
extension(::JSONFormat) = "json"
format_options(f::JSONFormat) = f == JSONFormat() ?
    Dict{String, Any}() :
    Dict{String, Any}("pretty" => f.pretty)
with_options(::JSONFormat, options) = haskey(options, "pretty") ?
    JSONFormat(; pretty = options["pretty"]) :
    JSONFormat()

# Packages that provide the formats Archer knows about but does not load itself.
const FORMAT_PACKAGES = Dict(
    :arrow => "Arrow",
    :parquet => "Parquet2",
    :csv => "CSV",
    :json => "JSON",
)

has_storage_format(name::Symbol) = hasmethod(storage_format, Tuple{Val{name}})

"Names of the storage formats currently available."
function available_formats()
    names = Symbol[]
    for m in methods(storage_format)
        sig = Base.unwrap_unionall(m.sig)
        sig isa DataType && length(sig.parameters) >= 2 || continue
        arg = Base.unwrap_unionall(sig.parameters[2])
        if arg isa DataType && arg <: Val && !isempty(arg.parameters) && arg.parameters[1] isa Symbol
            push!(names, arg.parameters[1])
        end
    end
    return sort!(unique!(names))
end

"""
    resolve_format(format)

The `StorageFormat` for a target's `format` option (a name or a format value),
with an error naming the formats available, or the package to load.
"""
function resolve_format(format::StorageFormat)
    !isempty(methods(write_value, Tuple{typeof(format), AbstractString, Any})) && return format
    name = format_name(format)
    throw(ArgumentError(
        "storage format `:$name` needs `using $(get(FORMAT_PACKAGES, name, "the package that defines it"))`",
    ))
end
function resolve_format(name::Symbol)
    has_storage_format(name) && return storage_format(Val(name))
    hint = if haskey(FORMAT_PACKAGES, name)
        "`format = :$name` needs `using $(FORMAT_PACKAGES[name])`"
    else
        all_fmts = vcat(available_external_formats(), available_formats())
        "available formats: " * join((":$f" for f in all_fmts), ", ")
    end
    throw(ArgumentError("unknown storage format `:$name`; $hint"))
end

"Resolve a target's `format` (symbol, `StorageFormat`, or `ExternalFormat`) to its concrete format struct."
resolve_target_format(f::StorageFormat) = resolve_format(f)
resolve_target_format(f::ExternalFormat) = f
resolve_target_format(name::Symbol) = has_external_format(name) ?
    external_format(Val(name)) :
    resolve_format(name)

"How target `t`'s format is recorded in its metadata."
record_format(t) = string(format_name(resolve_target_format(t.format)))

"Record fields describing format `f`: its name, a hash of it, and its options."
format_fields(f::StorageFormat) = (
    format = string(format_name(f)),
    format_hash = canonical_hash(f),
    format_options = format_options(f),
)
format_fields(f::ExternalFormat) = (
    format = string(format_name(f)),
    format_hash = f isa Union{FileFormat, URLFormat, DocumentFormat} ? "" : canonical_hash(f),
    format_options = format_options(f),
)
"Record fields describing target `t`'s format."
format_fields(t) = format_fields(resolve_target_format(t.format))

"""
    same_format(record, t)

Whether `record` was written in target `t`'s current format (including options).
Records from before format options were tracked compare by name only; those from
before they were recorded, by hash, and lack the options of a format that has
any, so the target is rebuilt to record them.
"""
function same_format(record, t)
    current = format_fields(t)
    isempty(record.format_hash) && return record.format == current.format
    return record.format_hash == current.format_hash &&
        record.format_options == current.format_options
end

"The format `record` was written in, with its recorded options."
recorded_format(record) = with_options(
    resolve_format(Symbol(record.format)),
    record.format_options,
)

@testitem "formats resolve by name, with helpful errors" begin
    using Archer: resolve_format, JLD2Format, available_formats, ParquetFormat
    @test resolve_format(:jld2) === JLD2Format()
    @test resolve_format(JLD2Format()) === JLD2Format()
    @test :jld2 in available_formats()
    @test_throws "available formats" resolve_format(:nope)
    if Base.get_extension(Archer, :ArcherParquet2Ext) === nothing
        @test_throws "needs `using Parquet2`" resolve_format(:parquet)
        @test_throws "needs `using Parquet2`" resolve_format(ParquetFormat())
    end
end

@testitem "CSV keeps the missing values of a one-column table" begin
    using CSV, DataFrames
    using Archer: open_store, write_object, read_object, CSVFormat
    s = open_store(joinpath(mktempdir(), "_targets"))
    for column in ([1, missing, 1], [-3, -3, missing], [missing])
        df = DataFrame(c1 = column) # each missing is written as an empty line
        write_object(s, "t", df; format = CSVFormat())
        @test isequal(DataFrame(read_object(s, "t")), df)
    end
end

@testitem "table formats round-trip and write identical bytes for identical tables" setup = [
    JETChecks,
    ObjectFixtures,
] begin
    using Arrow, CSV, Parquet2, DataFrames
    using Archer:
        open_store,
        write_object,
        read_object,
        hash_file,
        ArrowFormat,
        ParquetFormat,
        CSVFormat
    df = DataFrame(a = [1, 2, 3], b = ["x", "y", "z"])
    formats = (
        ArrowFormat(),
        ArrowFormat(compress = :zstd),
        ParquetFormat(),
        CSVFormat(),
        CSVFormat(delim = ';'),
    )
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        for (i, format) in enumerate(formats)
            first_path = store_object(s, "first$i", df, format)
            sleep(1.1) # a writer that embeds a timestamp would now differ
            second_path = store_object(s, "second$i", df, format)
            @test hash_file(first_path) == hash_file(second_path)
            @test DataFrame(read_object(s, "first$i")) == df
            @test_call write_object(s, "first$i", df; format)
            @test_call read_object(s, "first$i")
        end
    end
end

@testitem "property: jld2 and jls read back every plain value" setup = [Properties] begin
    using Archer: open_store, write_object, read_object, canonical_hash, storage_format
    s = open_store(joinpath(mktempdir(), "_targets"))
    # an equal canonical hash means the same types and values throughout
    report = @check config = check_config(;
        max_examples = 300,
    ) rng = property_rng() function values_round_trip(
        x = plain_values(),
        format = Data.SampledFrom([:jld2, :jls]),
    )
        write_object(s, "x", x; format = storage_format(Val(format)))
        return canonical_hash(read_object(s, "x")) == canonical_hash(x)
    end
    @test check_result(report).holds
end

@testitem "property: table formats read back every table" setup = [
    Properties,
    ObjectFixtures,
] begin
    using Arrow, CSV, Parquet2, DataFrames
    using Archer: open_store, read_object, ArrowFormat, ParquetFormat, CSVFormat

    # CSV cannot tell a string such as "1" or "true" from a number or a Bool, so
    # strings for it start with a letter that no other value does.
    strings(csv) = csv ?
        map(s -> "x" * s, Data.Text(Data.SampledFrom(collect("ab ,;\"")); max_len = 3)) :
        Data.Text(Data.Characters(; valid = true); max_len = 3)
    function columns(n, csv)
        of(gen) = Data.Vectors(gen; min_size = n, max_size = n)
        return Data.OneOf(
            of(Data.Integers(-3, 3)),
            of(Data.SampledFrom([0.0, -0.0, 1.5, Inf, NaN])),
            of(Data.Booleans()),
            of(strings(csv)),
            of(Data.OneOf(Data.Integers(-3, 3), Data.Just(missing))),
        )
    end
    tables(csv) = Data.bind(Data.Integers(0, 4)) do n
        map(Data.Vectors(columns(n, csv); min_size = 1, max_size = 3)) do cols
            DataFrame([Symbol(:c, i) => c for (i, c) in enumerate(cols)])
        end
    end

    s = open_store(joinpath(mktempdir(), "_targets"))
    function round_trips(df, format)
        store_object(s, "t", df, format)
        return isequal(DataFrame(read_object(s, "t")), df)
    end
    binary = [ArrowFormat(), ArrowFormat(compress = :zstd), ParquetFormat()]
    report = @check config = check_config(;
        max_examples = 150,
    ) rng = property_rng() function binary_tables_round_trip(
        df = tables(false),
        format = Data.SampledFrom(binary),
    )
        round_trips(df, format)
    end
    @test check_result(report).holds
    report = @check config = check_config(;
        max_examples = 150,
    ) rng = property_rng() function csv_tables_round_trip(
        df = tables(true),
        format = Data.SampledFrom([CSVFormat(), CSVFormat(delim = ';')]),
    )
        round_trips(df, format)
    end
    @test check_result(report).holds
end

@testitem "objects are read with the format options they were written with" begin
    using CSV, DataFrames
    using Archer: open_store, read_meta, write_meta, update
    # one column, so the header has no delimiter to detect
    p = assemble_pipeline(
        target(:semi, () -> DataFrame(c1 = ["x", "x,"]); format = CSVFormat(delim = ';')),
        target(:plain, () -> DataFrame(c1 = ["x", "x;"]); format = :csv),
    )
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        build() = make_targets(p; store, root = dir, io = devnull)
        @test build().built == [:semi, :plain]
        @test DataFrame(read_target(:semi; store)).c1 == ["x", "x,"]
        @test DataFrame(read_target(:plain; store)).c1 == ["x", "x;"]
        s = open_store(store)
        # only options that differ from the format's defaults are recorded
        @test read_meta(s, :semi).format_options == Dict("delim" => ";")
        @test isempty(read_meta(s, :plain).format_options)
        # a record from before options were recorded is rebuilt to record them
        for name in (:semi, :plain)
            write_meta(
                s,
                name,
                update(read_meta(s, name); format_options = Dict{String, Any}()),
            )
        end
        @test outdated_targets(p; store, root = dir) ==
            [(name = :semi, reason = :format_changed)]
        @test build().built == [:semi]
    end
end

@testitem "a target stored as a table format builds, reads and stays up to date" begin
    using Arrow, CSV, Parquet2, DataFrames
    for format in (:arrow, :parquet, :csv)
        p = assemble_pipeline(
            target(:tbl, () -> DataFrame(a = 1:3, b = [0.5, 1.5, 2.5]); format),
            target(:total, tbl -> sum(DataFrame(tbl).a)),
        )
        mktempdir() do dir
            store = joinpath(dir, "_targets")
            build() = make_targets(p; store, root = dir, io = devnull)
            @test build().built == [:tbl, :total]
            @test DataFrame(read_target(:tbl; store)) ==
                DataFrame(a = 1:3, b = [0.5, 1.5, 2.5])
            @test read_target(:total; store) == 6
            @test isempty(build().built)
        end
    end
end

@testitem "the jls format round-trips, and is rebuilt on another Julia version" begin
    using Archer: open_store, read_meta, write_meta, update
    p = assemble_pipeline(
        target(:x, () -> Dict(:a => [1, 2])),
        target(:y, x -> length(x); format = :jls),
    )
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        build() = make_targets(p; store, root = dir, io = devnull)
        @test build().built == [:x, :y]
        @test endswith(something(Archer.find_object(open_store(store), :y)), ".jls")
        @test read_target(:y; store) == 1
        s = open_store(store)
        write_meta(s, :y, update(read_meta(s, :y); julia_version = "1.0.0"))
        @test outdated_targets(p; store, root = dir) == [(name = :y, reason = :missing)]
        @test build().built == [:y]
    end
end

@testitem "an invalidated jls target is rebuilt" begin
    # arnold-c/Archer.jl#7: invalidate_targets keeps the object but drops the record
    p = assemble_pipeline(target(:fit, () -> 1; format = :jls))
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        build() = make_targets(p; store, root = dir, io = devnull)
        @test build().built == [:fit]
        invalidate_targets(; names = :fit, store)
        @test outdated_targets(p; store, root = dir) == [(name = :fit, reason = :missing)]
        @test build().built == [:fit]
        @test read_target(:fit; store) == 1
    end
end

@testitem "changing a target's format rebuilds it and reads the new format" begin
    using Archer: StorageFormat, JLD2Format
    struct Tagged <: StorageFormat
        tag::Int
    end
    Archer.format_name(::Tagged) = :tagged
    Archer.extension(::Tagged) = "tagged"
    Archer.write_value(::Tagged, path, value) = Archer.write_value(
        JLD2Format(),
        path,
        value,
    )
    Archer.read_value(::Tagged, path) = Archer.read_value(JLD2Format(), path)
    Archer.storage_format(::Val{:tagged}) = Tagged(0)
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p(format) = assemble_pipeline(target(:x, () -> [1, 2]), target(:y, x -> sum(x); format))
        build(format) = make_targets(p(format); store, root = dir, io = devnull)
        @test build(:jld2).built == [:x, :y]
        @test outdated_targets(p(:jls); store, root = dir) ==
            [(name = :y, reason = :format_changed)]
        @test build(:jls).built == [:y]
        @test read_target(:y; store) == 3
        s = Archer.open_store(store)
        @test endswith(something(Archer.find_object(s, :x)), ".jld2")
        @test endswith(something(Archer.find_object(s, :y)), ".jls")
        @test build(Tagged(1)).built == [:y]
        @test build(Tagged(1)).built == []
        @test build(Tagged(2)).built == [:y] # options count
        @test read_target(:y; store) == 3
    end
end


@testitem "custom ExternalFormat integrates into make_targets, outdated_targets, and read_target" begin
    struct MockResourceFormat <: ExternalFormat
        versions::Dict{String, String}
    end
    Archer.format_name(::MockResourceFormat) = :mock_res
    Archer.canonical_key(::MockResourceFormat) = ()
    Archer.external_reason(::MockResourceFormat) = :mock_changed
    Archer.external_exists(f::MockResourceFormat, root, rec) = all(k -> haskey(f.versions, k), rec.files)
    Archer.external_changed(f::MockResourceFormat, root, rec) =
        Archer.files_value_hash(rec.files, [f.versions[k] for k in rec.files]) != rec.value_hash
    function Archer.external_persist(f::MockResourceFormat, job, value)
        k = String(value)
        h = f.versions[k]
        vh = Archer.files_value_hash([k], [h])
        return k, vh, (; files = [k], file_scalar = true, file_hashes = [h])
    end

    versions = Dict("table_a" => "v1")
    fmt = MockResourceFormat(versions)
    p = assemble_pipeline(
        target(:src, () -> "table_a"; format = fmt),
        target(:downstream, src -> src * ":" * versions[src]),
    )
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        @test make_targets(p; store, root = dir, io = devnull).built == [:src, :downstream]
        @test read_target(:src; store) == "table_a"
        @test read_target(:downstream; store) == "table_a:v1"
        @test isempty(make_targets(p; store, root = dir, io = devnull).built)

        versions["table_a"] = "v2"
        out = outdated_targets(p; store, root = dir)
        @test out == [(name = :src, reason = :mock_changed), (name = :downstream, reason = :upstream_outdated)]
        @test make_targets(p; store, root = dir, io = devnull).built == [:src, :downstream]
        @test read_target(:downstream; store) == "table_a:v2"
    end
end

@testitem "structured text formats (json, toml, yaml) round-trip deterministically" setup = [
    JETChecks,
    ObjectFixtures,
] begin
    using JSON
    using Archer:
        open_store,
        read_object,
        hash_file,
        JSONFormat,
        TOMLFormat,
        YAMLFormat

    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        # Dict with keys inserted in different orders vs NamedTuple produce identical bytes
        d1 = Dict("z" => 1, "a" => "hello", "nested" => Dict("y" => [1, 2, 3], "x" => true))
        d2 = Dict("nested" => Dict("x" => true, "y" => [1, 2, 3]), "a" => "hello", "z" => 1)
        nt = (z = 1, nested = (y = (1, 2, 3), x = true), a = :hello)

        for (i, fmt) in enumerate((
            TOMLFormat(),
            YAMLFormat(),
            JSONFormat(),
            JSONFormat(; pretty = true),
            JSONFormat(; pretty = 4),
        ))
            p1 = store_object(s, "d1_$i", d1, fmt)
            p2 = store_object(s, "d2_$i", d2, fmt)
            p3 = store_object(s, "nt_$i", nt, fmt)
            @test hash_file(p1) == hash_file(p2) == hash_file(p3)
            loaded = read_object(s, "d1_$i")
            @test loaded["z"] == 1
            @test loaded["a"] == "hello"
            @test loaded["nested"]["x"] == true
            @test loaded["nested"]["y"] == [1, 2, 3]
        end

        # JSON and YAML also support vectors and `nothing`
        for fmt in (JSONFormat(), YAMLFormat())
            p = store_object(s, "arr_$(Archer.format_name(fmt))", [1, nothing, "ok"], fmt)
            @test isfile(p)
            @test read_object(s, "arr_$(Archer.format_name(fmt))") == [1, nothing, "ok"]
        end

        # TOML rejects non-mapping top-level values with a clear error
        @test_throws ArgumentError store_object(s, "bad_toml", [1, 2, 3], TOMLFormat())
    end
end

@testitem "structured text formats build, read, and stay up to date in pipelines" begin
    using JSON
    for (fmt, expected_ext) in (
        (:json, ".json"),
        (JSONFormat(; pretty = 2), ".json"),
        (:toml, ".toml"),
        (:yaml, ".yaml"),
    )
        p = assemble_pipeline(
            target(:stats, () -> Dict("total" => 120, "excluded" => 15, "label" => "cohort_a"); format = fmt),
            target(:remaining, stats -> stats["total"] - stats["excluded"]),
        )
        mktempdir() do dir
            store = joinpath(dir, "_targets")
            build() = make_targets(p; store, root = dir, io = devnull)
            @test build().built == [:stats, :remaining]
            @test endswith(something(Archer.find_object(Archer.open_store(store), :stats)), expected_ext)
            @test read_target(:stats; store)["label"] == "cohort_a"
            @test read_target(:remaining; store) == 105
            @test isempty(build().built)
            # Invalidate only :remaining so it reloads :stats from the store on disk
            invalidate_targets(; names = :remaining, store)
            @test build().built == [:remaining]
            @test read_target(:remaining; store) == 105
        end
    end
end
