const STORE_FORMAT_VERSION = 2

"""
    project_root()

Directory of the active `Project.toml`.
"""
function project_root()
    project = Base.active_project()
    project === nothing &&
        error("no active project: activate one or pass `store` explicitly")
    return dirname(project)
end

"""
    Store(root)
    Store(root, blobs, meta)

A `_targets/`-style store holding content-addressed blobs (`blobs`), per-key
object pointers (`refs/`), and metadata records (`meta`). Open one with
[`open_store`](@ref).
"""
struct Store{B <: AbstractBlobStore, M <: AbstractMetaStore}
    root::String
    blobs::B
    meta::M
end
Store(root::AbstractString) = begin
    r = abspath(String(root))
    Store(r, LocalBlobStore(joinpath(r, "blobs")), TomlMetaStore(joinpath(r, "meta")))
end

"A `Store` for a store or a path to one (without creating anything)."
as_store(store::Store) = store
as_store(store::AbstractString) = Store(abspath(String(store)))

"""
    default_store_path()

The store used when none is given: in a document a build is rendering, that
build's store; else the store of a pipeline chosen with `use_pipeline_locally!` or
`use_pipeline_globally!`; else a notebook's `targets-store:` front matter (relative
to the document); else the current pipeline's store, `_targets/<name>/` (see
[`current_pipeline`](@ref)).
"""
function default_store_path()
    options = notebook_options()
    rendered_by_make(options) && return something(
        notebook_store(options),
        pipeline_store(current_pipeline()),
    )
    chosen = chosen_pipeline()
    chosen === nothing || return pipeline_store(chosen)
    return something(notebook_store(options), pipeline_store(current_pipeline()))
end

"""
    open_store(root = default_store_path())

Create the store layout if needed, or validate an existing store's format version.
"""
function open_store(root::AbstractString = default_store_path())
    store = Store(abspath(String(root)))
    root = store.root
    info_path = joinpath(root, "store.toml")
    if isfile(info_path)
        version = get(TOML.parsefile(info_path), "format_version", nothing)
        version == STORE_FORMAT_VERSION ||
            error(
                "store at `$root` has format version $(repr(version)), but this version of Archer " *
                    "supports $STORE_FORMAT_VERSION; destroy and rebuild it, or use a matching Archer version",
            )
    else
        mkpath.(joinpath.(root, ("blobs", "refs", "meta", "log")))
        atomic_open(info_path) do io
            TOML.print(
                io,
                Dict(
                    "format_version" => STORE_FORMAT_VERSION,
                    "julia_version" => string(VERSION),
                ),
            )
        end
        write(joinpath(root, ".gitignore"), "*\n")
    end
    return store
end

read_store_info(s::Store) = TOML.parsefile(joinpath(s.root, "store.toml"))

write_store_info(s::Store, info::AbstractDict) = atomic_open(
    io -> TOML.print(io, info),
    joinpath(s.root, "store.toml"),
)

"""
    record_groups!(s, groups)

Save the pipeline's [`map_targets`](@ref) groups in `store.toml`, so helpers that
see only the store (`invalidate_targets`, `delete_targets`) can expand group names.
"""
function record_groups!(s::Store, groups::AbstractDict{Symbol, Vector{Symbol}})
    info = read_store_info(s)
    stored = Dict{String, Any}(string(k) => string.(v) for (k, v) in groups)
    get(info, "groups", Dict{String, Any}()) == stored && return nothing
    info["groups"] = stored
    write_store_info(s, info)
    return nothing
end

"The groups recorded by the last `make_targets` (none if the store does not exist yet)."
function stored_groups(s::Store)
    isfile(joinpath(s.root, "store.toml")) || return Dict{Symbol, Vector{Symbol}}()
    return Dict{Symbol, Vector{Symbol}}(
        Symbol(k) => Symbol.(v)
        for (k, v) in get(read_store_info(s), "groups", Dict())
    )
end

"Targets explicitly invalidated by `invalidate_targets` (bypasses cache reads until rebuilt)."
function invalidated_targets(s::Store)
    isfile(joinpath(s.root, "store.toml")) || return Set{Symbol}()
    raw = get(read_store_info(s), "invalidated", String[])
    return Set{Symbol}(Symbol.(raw))
end

function mark_invalidated!(s::Store, names)
    isfile(joinpath(s.root, "store.toml")) || return nothing
    info = read_store_info(s)
    current = Set{String}(string.(get(info, "invalidated", String[])))
    before = length(current)
    for n in names
        push!(current, string(n))
    end
    length(current) == before && return nothing
    info["invalidated"] = sort!(collect(current))
    write_store_info(s, info)
    return nothing
end

function clear_invalidated!(s::Store, names)
    isfile(joinpath(s.root, "store.toml")) || return nothing
    info = read_store_info(s)
    haskey(info, "invalidated") || return nothing
    current = Set{String}(string.(info["invalidated"]))
    before = length(current)
    for n in names
        delete!(current, string(n))
    end
    length(current) == before && return nothing
    if isempty(current)
        delete!(info, "invalidated")
    else
        info["invalidated"] = sort!(collect(current))
    end
    write_store_info(s, info)
    return nothing
end

"""
The file for `key` (plus `suffix`) under the store's `dir`. A branch key such as
`fits/1a2b3c4d` names a file in a subdirectory; its parts are joined so that the
path uses one separator throughout (on Windows, a path with a `/` differs from
the same path that `joinpath` and `readdir` spell with `\\`).
"""
key_path(s::Store, dir::AbstractString, key, suffix = "") = joinpath(
    s.root,
    dir,
    split(string(key, suffix), '/')...,
)

"Path to the 1-line pointer file mapping `key` to its content-addressed blob."
ref_path(s::Store, key) = key_path(s, "refs", key, ".ref")

"Read `(blob_hash, ext)` pointed to by `key`'s ref file, or `nothing`."
function read_ref(s::Store, key)
    path = ref_path(s, key)
    isfile(path) || return nothing
    parts = split(strip(read(path, String)), '\t')
    length(parts) == 2 || return nothing
    return String(parts[1]), String(parts[2])
end

"Atomically point `key` to content-addressed blob `(blob_hash, ext)`."
function write_ref!(s::Store, key, blob_hash::AbstractString, ext::AbstractString)
    atomic_open(io -> print(io, blob_hash, '\t', ext), ref_path(s, key))
    return nothing
end

delete_ref!(s::Store, key) = rm(ref_path(s, key); force = true)

"All `(blob_hash, ext)` pairs referenced by active ref files in `store`."
function active_ref_blobs(s::Store)
    blobs = Set{Tuple{String, String}}()
    dir = joinpath(s.root, "refs")
    isdir(dir) || return blobs
    for (root, _, files) in walkdir(dir), f in files
        (endswith(f, ".ref") && !occursin(".tmp-", f)) || continue
        parts = split(strip(read(joinpath(root, f), String)), '\t')
        length(parts) == 2 && push!(blobs, (String(parts[1]), String(parts[2])))
    end
    return blobs
end

"Where the object of `key` currently lives in `s` (its CAS blob path if stored, else its ref path)."
function object_path(s::Store, key, format::StorageFormat = DEFAULT_FORMAT)
    found = find_object(s, key)
    found === nothing || return found
    return ref_path(s, key)
end

"""
The content-addressed blob file of `key`, or `nothing`. O(1) lookup via `key`'s
ref pointer (never scans directories).
"""
function find_object(s::Store, key)
    ref = read_ref(s, key)
    ref === nothing && return nothing
    h, ext = ref
    s.blobs isa LocalBlobStore || return nothing
    path = blob_path(s.blobs, h, ext)
    return isfile(path) ? path : nothing
end

"Object files stored for `key` (at most one under CAS)."
function object_files(s::Store, key)
    p = find_object(s, key)
    return p === nothing ? String[] : String[p]
end

"The file extension of the format `key`'s record names, or `nothing` if unknown."
function recorded_extension(s::Store, key)
    record = read_meta(s, key)
    return record === nothing ? nothing : format_extension(record)
end

"The file extension of the format `record` names, or `nothing` if that format is not loaded."
function format_extension(record)
    name = Symbol(record.format)
    any(f -> f === name, available_formats()) || return nothing
    return String(extension(storage_format(Val(name))))
end

meta_path(s::Store, key) = key_path(s, "meta", key, ".toml")
log_path(s::Store) = joinpath(s.root, "log", "progress.log")

"""
    atomic_write(f, path)

Call `f(tmp)` with a temporary path in the same directory, then rename it over
`path`. A failure leaves any previous file untouched and removes the temporary.
"""
function atomic_write(f, path::AbstractString)
    mkpath(dirname(path))
    tmp = path * ".tmp-" * string(rand(UInt32); base = 16)
    try
        f(tmp)
        mv(tmp, path; force = true)
    finally
        rm(tmp; force = true)
    end
    return path
end

"Like [`atomic_write`](@ref), but `f` receives an open `IO`."
atomic_open(f, path::AbstractString) = atomic_write(tmp -> open(f, tmp, "w"), path)

## Fault points

"""
A function `(point, key) -> nothing` that tests set to crash a build at a
named point (see `fault_point`); `nothing` otherwise.
"""
const FAULT = ScopedValue{Union{Nothing, Function}}(nothing)

"""
    fault_point(point, key)

A place where a test may crash the build (`FAULT`), between two writes that a
real crash or interrupt could separate:

- `:formats_pending`: `key`'s object was written in a new format, and its
  file in the old format not yet removed;
- `:object_written`: a job has written `key`'s object, not yet its record;
- `:before_record`: the scheduler is about to write `key`'s record;
- `:before_parent_record`: a branching target's branch records are written,
  and its own record (`key`) is about to be.
"""
fault_point(point::Symbol, key) = (f = FAULT[]; f === nothing || f(point, key); nothing)

## Objects

"""
    write_object(s, key, value; format = JLD2Format())

Write `value` into the store's content-addressed blob store in `format` and
atomically point `key` to that blob. Returns the blob's path.
"""
function write_object(s::Store, key, value; format::StorageFormat = DEFAULT_FORMAT)
    ext = String(extension(format))::String
    blobs_dir = s.blobs isa LocalBlobStore ? s.blobs.root : joinpath(s.root, "blobs")
    mkpath(blobs_dir)
    tmp = joinpath(blobs_dir, ".tmp-" * string(rand(UInt64); base = 16) * "." * ext)
    blob_hash = ""
    dest = ""
    try
        write_value(format, tmp, value)
        blob_hash = hash_file(tmp)
        if s.blobs isa LocalBlobStore
            dest = blob_path(s.blobs, blob_hash, ext)
            if !isfile(dest)
                mkpath(dirname(dest))
                mv(tmp, dest; force = true)
            else
                rm(tmp; force = true)
            end
        else
            put_blob!(s.blobs, blob_hash, ext, tmp)
            dest = tmp
        end
    finally
        rm(tmp; force = true)
    end
    write_ref!(s, key, blob_hash, ext)
    return dest
end

has_object(s::Store, key) = find_object(s, key) !== nothing

"""
    object_signature(path)

Cheap fingerprint of an object file: its size, modification time and inode.
Every write replaces the file (see [`atomic_write`](@ref)), so a new inode
shows a rewrite even within the clock's resolution.
"""
function object_signature(path::AbstractString)
    st = stat(path)
    return string(st.size, ":", st.mtime, ":", st.inode)
end

"""
    read_object(s, key)

The stored object of `key`, read in the format recorded in its metadata (or,
without metadata, the format its file extension names).
"""
function read_object(s::Store, key)
    path = find_object(s, key)
    path === nothing &&
        error("no stored object for target `$key` at $(object_path(s, key))")
    format = object_format(s, key, path)
    try
        return read_value(format, path)
    catch e
        e isa InterruptException && rethrow()
        error(
            "could not load the stored object for `$key`: $(sprint(showerror, e))\n" *
                load_hint(format),
        )
    end
end

"""
The format to read `key`'s object file at `path` in: the one its record names,
with its options, unless the file is in another format, as after an interrupt
between writing a value in a new format and recording it; then, and without a
record, the format its extension names.
"""
function object_format(s::Store, key, path::AbstractString)
    record = read_meta(s, key)
    ext = last(split(basename(path), '.'))
    if record !== nothing && record.format != "import" && !has_external_format(Symbol(record.format))
        recorded = format_extension(record)
        # a format that is not loaded: let recorded_format say what to load
        (recorded === nothing || recorded == ext) && return recorded_format(record)
    end
    for name in available_formats()
        format = storage_format(Val(name))
        extension(format) == ext && return format
    end
    error("no storage format is available for the object $path")
end

delete_object(s::Store, key) = delete_ref!(s, key)

## Metadata

"""
    Record

Everything remembered about a built target; see the plan for field meanings.
Stored as one TOML file per target, written after the object (the commit marker).
"""
Base.@kwdef struct Record
    command_hash::String = ""
    code_hash::String = ""
    hash_source::String = "source"
    dep_hashes::Dict{String, String} = Dict{String, String}()
    value_hash::String = ""
    format::String = "jld2"
    built_at::String = ""
    seconds::Float64 = 0.0
    error::String = ""
    julia_version::String = string(VERSION)
    # A hash of the storage format and its options, and the options that differ
    # from the format's defaults, to read the object with (see formats.jl).
    format_hash::String = ""
    format_options::Dict{String, Any} = Dict{String, Any}()
    # The seed the target ran with (see seeds.jl), empty if it was not seeded.
    seed::String = ""
    # File targets keep no object: the paths they returned, whether it was a single
    # path, and per-path stat signatures and content hashes (see files.jl).
    files::Vector{String} = String[]
    file_scalar::Bool = true
    file_signatures::Vector{String} = String[]
    file_hashes::Vector{String} = String[]
    # Document targets (`format = :document`) track source/input files separately
    # from produced outputs (`files`), so `value_hash` and consumer values reflect
    # outputs only while edits to inputs still trigger rebuilds.
    input_files::Vector{String} = String[]
    input_signatures::Vector{String} = String[]
    input_hashes::Vector{String} = String[]
    # The object file's signature when this record was written (see
    # `object_signature`); empty in records from before it was kept.
    object_signature::String = ""
    # Content hash of the stored blob file (equals `value_hash` unless a custom
    # `Archer.value_hash` hook is defined).
    blob_hash::String = ""
    # An imported target (`format = "import"`): where its value lives, a
    # pipeline name or an absolute store path (see imports.jl).
    import_from::String = ""
    # A report reading other pipelines' targets: the value hash of each, by
    # "pipeline/name", when it was rendered.
    import_hashes::Dict{String, String} = Dict{String, String}()
    # A branching target lists its branches (ids and value hashes, in pattern order);
    # a target that is some target's pattern lists the identity hashes of its elements.
    branches::Vector{String} = String[]
    branch_hashes::Vector{String} = String[]
    element_hashes::Vector{String} = String[]
    elements_recorded::Bool = false
    # Ids of failed branches left out of an `error = :trim` target's value.
    trimmed::Vector{String} = String[]
    # The user's stack frames of the last failure, innermost first.
    traceback::Vector{String} = String[]
    # Warnings logged while the target last ran.
    warnings::Vector{String} = String[]
end

Base.:(==)(a::Record, b::Record) = all(
    getfield(a, f) == getfield(b, f)
    for f in fieldnames(Record)
)

"A copy of `r` with some fields replaced."
update(r::Record; changes...) = Record(; merge(
    NamedTuple(f => getfield(r, f) for f in fieldnames(Record)),
    NamedTuple(changes),
)...)

record_dict(r::Record) = Dict{String, Any}(
    string(f) => getfield(r, f)
    for f in fieldnames(Record)
)

function Record(d::AbstractDict)
    known = Set(string.(fieldnames(Record)))
    kwargs = (Symbol(k) => v for (k, v) in d if k in known)
    return Record(; kwargs...)
end

"Content-addressed blob hash of `r` (falls back to `value_hash` when unset)."
blob_id(r::Record) = isempty(r.blob_hash) ? r.value_hash : r.blob_hash

write_meta(s::Store, key, r::Record) = meta_write!(s.meta, key, r)

read_meta(s::Store, key) = meta_read(s.meta, key)

delete_meta(s::Store, key) = meta_delete!(s.meta, key)

"""
    meta_keys(store)

Keys of all stored records (`"model"`, or `"fits/1a2b3c4d"` for branches), sorted.
"""
meta_keys(s::Store) = meta_list(s.meta)

"""
    target_metadata(; pipeline = nothing, store = nothing)

All metadata records as a vector of `NamedTuple`s (a Tables.jl-compatible table),
from `pipeline`'s store (or `store`, or the current pipeline's).
"""
function target_metadata(;
    pipeline::Union{Nothing, Symbol} = nothing,
    store::Union{Store, AbstractString} = store_of(pipeline),
)
    s = as_store(store)
    return [meta_row(s, k) for k in meta_keys(s)]
end

function meta_row(s::Store, key)
    r = read_meta(s, key)::Record
    return (; name = key, (f => getfield(r, f) for f in fieldnames(Record))...)
end

@testitem "open_store creates a versioned layout and validates it" setup = [JETChecks] begin
    using Archer: open_store, STORE_FORMAT_VERSION
    using TOML
    mktempdir() do dir
        root = joinpath(dir, "_targets")
        s = open_store(root)
        @test isdir(joinpath(root, "blobs")) &&
            isdir(joinpath(root, "refs")) &&
            isdir(joinpath(root, "meta")) &&
            isdir(joinpath(root, "log"))
        @test read(joinpath(root, ".gitignore"), String) == "*\n"
        @test TOML.parsefile(joinpath(root, "store.toml"))["format_version"] ==
            STORE_FORMAT_VERSION
        @test open_store(root).root == s.root # reopening is fine
        @test_call open_store(root)
        write(joinpath(root, "store.toml"), "format_version = 999\n")
        @test_throws "format version" open_store(root)
    end
end

@testitem "objects round-trip through JLD2" setup = [JETChecks] begin
    using Archer: open_store, write_object, read_object, has_object, delete_object
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        values = Dict(
            :nt => (a = 1, b = "two", c = [1.0, 2.0]),
            :dict => Dict("x" => 1, "y" => [1, 2]),
            :matrix => rand(3, 3),
            :nothing => nothing,
        )
        for (k, v) in values
            @test !has_object(s, k)
            write_object(s, k, v)
            @test has_object(s, k)
            @test read_object(s, k) == v
            @test_call write_object(s, k, v)
        end
        @test_call read_object(s, :nt)
        write_object(s, "fits/1a2b3c4d", 42) # branch-style key
        @test read_object(s, "fits/1a2b3c4d") == 42
        delete_object(s, :nt)
        @test !has_object(s, :nt)
        @test_throws "no stored object" read_object(s, :nt)
    end
end

@testitem "an object left in a new format by an interrupt reads in its own format" begin
    using Archer:
        open_store,
        write_object,
        write_meta,
        read_object,
        Record,
        format_fields,
        storage_format
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        jld2, jls = storage_format(Val(:jld2)), storage_format(Val(:jls))
        write_object(s, :u, [1, 2, 3]; format = jld2)
        write_meta(s, :u, Record(; format_fields(jld2)...))
        # a rebuild in another format wrote its object (removing the old file),
        # then was interrupted before writing its record
        write_object(s, :u, [4, 5, 6]; format = jls)
        @test read_object(s, :u) == [4, 5, 6]
    end
end

@testitem "a failed write never corrupts or leaves temporaries" begin
    using Archer: open_store, write_object, read_object, atomic_open, object_path
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        write_object(s, :good, [1, 2, 3])
        # an unserializable-by-design failure part-way through a write
        path = joinpath(dir, "target.txt")
        write(path, "old")
        @test_throws ErrorException atomic_open(path) do io
            write(io, "partial")
            error("killed mid-write")
        end
        @test read(path, String) == "old"
        @test readdir(dir) == ["_targets", "target.txt"]
        @test read_object(s, :good) == [1, 2, 3]
        @test isempty(filter(contains(".tmp-"), readdir(dirname(object_path(s, :good)))))
    end
end

@testitem "property: every record reads back as it was written" setup = [Properties] begin
    using Archer: open_store, write_meta, read_meta, Record

    # Any field values a record can hold, of the types its fields declare: text
    # with any valid characters, floats but NaN (which equals nothing), and the
    # TOML values format options hold.
    text = Data.Text(Data.Characters(; valid = true); max_len = 6)
    function field_values(::Type{T}) where {T}
        T === String && return text
        T === Float64 && return Data.Floats{Float64}(; nans = false)
        T === Bool && return Data.Booleans()
        T === Vector{String} && return Data.Vectors(text; max_size = 3)
        T === Dict{String, String} && return Data.Dicts(text, text; max_size = 3)
        T === Dict{String, Any} && return map(
            Dict{String, Any},
            Data.Dicts(
                text,
                Data.OneOf(text, Data.Integers{Int}(), Data.Booleans());
                max_size = 3,
            ),
        )
        error("no values for record fields of type $T")
    end
    records = map(
        (values...) -> Record(; zip(fieldnames(Record), values)...),
        (field_values(T) for T in fieldtypes(Record))...
    )

    s = open_store(joinpath(mktempdir(), "_targets"))
    report = @check config = check_config(;
        max_examples = 300,
    ) rng = property_rng() function records_round_trip(r = records)
        write_meta(s, "k", r)
        return read_meta(s, "k") == r
    end
    @test check_result(report).holds
end

@testitem "metadata round-trips and target_metadata assembles a table" setup = [JETChecks] begin
    using Archer:
        open_store,
        write_meta,
        read_meta,
        delete_meta,
        Record,
        target_metadata,
        meta_keys
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        @test read_meta(s, :model) === nothing
        r = Record(
            command_hash = "abc",
            code_hash = "def",
            dep_hashes = Dict("clean" => "123"),
            value_hash = "456",
            seconds = 1.5,
        )
        write_meta(s, :model, r)
        write_meta(s, "fits/1a2b3c4d", Record(value_hash = "789"))
        @test read_meta(s, :model) == r
        @test meta_keys(s) == ["fits/1a2b3c4d", "model"]
        table = target_metadata(; store = s)
        @test map(row -> row.name, table) == ["fits/1a2b3c4d", "model"]
        @test table[2].command_hash == "abc"
        @test table[2].dep_hashes == Dict("clean" => "123")
        @test_call write_meta(s, :model, r)
        @test_call read_meta(s, :model)
        @test_call target_metadata(; store = s)
        delete_meta(s, :model)
        @test meta_keys(s) == ["fits/1a2b3c4d"]
    end
end


@testitem "Store and default LocalTargetCache share one CAS blob store with zero-copy restore" begin
    using Archer: open_store, open_cache, same_blob_store, find_object
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        s = open_store(store)
        c = open_cache(s; cache = true)
        @test same_blob_store(s.blobs, c.blobs)

        p1 = assemble_pipeline(target(:a, () -> [1, 2, 3]))
        p2 = assemble_pipeline(target(:a, () -> [4, 5, 6]))
        make_targets(p1; store = s, root = dir, cache = true, io = devnull)
        blob1 = find_object(s, :a)
        @test blob1 !== nothing && startswith(blob1, s.blobs.root)
        make_targets(p2; store = s, root = dir, cache = true, io = devnull)
        blob2 = find_object(s, :a)
        @test blob2 != blob1
        # Restoring p1 points straight back to the exact same immutable blob file!
        res = restore_targets(p1; store = s, root = dir, cache = true, io = devnull)
        @test res.restored == [:a]
        @test find_object(s, :a) == blob1
        @test read_target(:a; store = s) == [1, 2, 3]
    end
end
