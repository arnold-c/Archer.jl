## Content-addressed blob storage and pluggable metadata backends
##
## `AbstractBlobStore` stores immutable content-addressed blobs keyed by
## `(blob_hash, ext)`. `AbstractMetaStore` stores per-target `Record` metadata.
## Both `Store` and `LocalTargetCache` build on these primitives so that active
## targets and historical cache entries share one blob layer with O(1) lookups
## and zero-copy restores.

"""
    AbstractBlobStore

Supertype of content-addressed blob stores holding immutable serialized target
objects keyed by `(blob_hash, ext)`. Subtypes implement:

- `Archer.blob_exists(::B, blob_hash, ext)::Bool`
- `Archer.put_blob!(::B, blob_hash, ext, src_path)`
- `Archer.fetch_blob!(::B, blob_hash, ext, dest_path)::Bool`
- `Archer.delete_blob!(::B, blob_hash, ext)`
- `Archer.list_blobs(::B)::Vector{Tuple{String, String, Int}}`
"""
abstract type AbstractBlobStore end

"""
    LocalBlobStore(root)

A local content-addressed blob store storing immutable files under
`<root>/<prefix>/<blob_hash>.<ext>`.
"""
struct LocalBlobStore <: AbstractBlobStore
    root::String
end
LocalBlobStore(root::AbstractString) = LocalBlobStore(abspath(String(root)))

function blob_path(b::LocalBlobStore, blob_hash::AbstractString, ext::AbstractString)
    prefix = isempty(blob_hash) ? "00" : first(blob_hash, min(2, length(blob_hash)))
    return joinpath(b.root, prefix, "$(blob_hash).$(ext)")
end

blob_exists(b::LocalBlobStore, blob_hash::AbstractString, ext::AbstractString) =
    !isempty(blob_hash) && isfile(blob_path(b, blob_hash, ext))

function put_blob!(
    b::LocalBlobStore,
    blob_hash::AbstractString,
    ext::AbstractString,
    src::AbstractString,
)
    dest = blob_path(b, blob_hash, ext)
    isfile(dest) && return dest
    return link_or_copy_atomic(src, dest)
end

function fetch_blob!(
    b::LocalBlobStore,
    blob_hash::AbstractString,
    ext::AbstractString,
    dest::AbstractString,
)
    src = blob_path(b, blob_hash, ext)
    isfile(src) || return false
    link_or_copy_atomic(src, dest)
    return true
end

function delete_blob!(b::LocalBlobStore, blob_hash::AbstractString, ext::AbstractString)
    rm(blob_path(b, blob_hash, ext); force = true)
    return nothing
end

function parse_blob_filename(filename::AbstractString)
    occursin(".tmp-", filename) && return nothing
    dot = findlast('.', filename)
    (dot === nothing || dot == 1 || dot == lastindex(filename)) && return nothing
    return filename[1:prevind(filename, dot)], filename[nextind(filename, dot):end]
end

function list_blobs(b::LocalBlobStore)
    out = Tuple{String, String, Int}[]
    isdir(b.root) || return out
    for (dir, _, files) in walkdir(b.root), f in files
        parsed = parse_blob_filename(f)
        parsed === nothing && continue
        push!(out, (parsed[1], parsed[2], Int(filesize(joinpath(dir, f)))))
    end
    return out
end

"Whether two blob stores point to the exact same underlying storage."
same_blob_store(a::LocalBlobStore, b::LocalBlobStore) =
    normpath(abspath(a.root)) == normpath(abspath(b.root))
same_blob_store(a::AbstractBlobStore, b::AbstractBlobStore) = a === b

"Delete every blob in `b` not in `live_blobs` (set of `(blob_hash, ext)`). Returns `(removed, bytes)`."
function sweep_blobs!(
    b::AbstractBlobStore,
    live_blobs::AbstractSet{Tuple{String, String}};
    dry_run::Bool = false,
)
    removed = 0
    bytes = 0
    for (h, ext, sz) in list_blobs(b)
        (h, ext) in live_blobs && continue
        removed += 1
        bytes += sz
        dry_run || delete_blob!(b, h, ext)
    end
    if !dry_run && b isa LocalBlobStore
        remove_empty_dirs!(b.root)
    end
    return removed, bytes
end

"""
    AbstractMetaStore

Supertype of metadata stores holding per-target [`Record`](@ref) values.
Subtypes implement `meta_read`, `meta_write!`, `meta_delete!`, and `meta_list`.
"""
abstract type AbstractMetaStore end

"""
    TomlMetaStore(root)

Stores one TOML file per target or branch under `<root>/<key>.toml`.
"""
struct TomlMetaStore <: AbstractMetaStore
    root::String
end
TomlMetaStore(root::AbstractString) = TomlMetaStore(abspath(String(root)))

meta_file_path(m::TomlMetaStore, key) = joinpath(m.root, split(string(key, ".toml"), '/')...)

function meta_read(m::TomlMetaStore, key)
    path = meta_file_path(m, key)
    isfile(path) || return nothing
    return Record(TOML.parsefile(path))
end

meta_write!(m::TomlMetaStore, key, r) = atomic_open(
    io -> TOML.print(io, record_dict(r)),
    meta_file_path(m, key),
)

meta_delete!(m::TomlMetaStore, key) = rm(meta_file_path(m, key); force = true)

function meta_list(m::TomlMetaStore)
    isdir(m.root) || return String[]
    keys = String[]
    for (root, _, files) in walkdir(m.root), f in files
        endswith(f, ".toml") || continue
        rel = relpath(joinpath(root, f), m.root)
        push!(keys, replace(chopsuffix(rel, ".toml"), '\\' => '/'))
    end
    return sort!(keys)
end
