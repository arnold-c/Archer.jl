module ArcherJSONExt

# Loaded once JSON is: makes `format = :json` (and `JSONFormat(...)`) available.

using JSON: JSON
using Archer: Archer, JSONFormat

Archer.storage_format(::Val{:json}) = JSONFormat()

function Archer.write_value(f::JSONFormat, path::AbstractString, value)
    normalized = Archer.normalize_structured(value)
    open(path, "w") do io
        JSON.json(io, normalized; pretty = f.pretty)
    end
    return path
end

Archer.read_value(::JSONFormat, path::AbstractString) = JSON.parsefile(path)

end
