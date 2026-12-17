## Helpers for the `typst_*` example pipelines

"Summary statistics of `xs` as a plain string-keyed `Dict` for `:json` storage."
function summary_dict(xs)
    return Dict(
        "n" => length(xs),
        "mean" => sum(xs) / length(xs),
        "min" => minimum(xs),
        "max" => maximum(xs),
    )
end

"Write an exclusion-criteria CSV file from raw and cleaned numbers and return `path`."
function write_exclusions_csv(raw, clean, path)
    mkpath(dirname(path))
    n_raw = length(raw)
    n_clean = length(clean)
    n_dropped = n_raw - n_clean
    open(path, "w") do io
        println(io, "stage,count,excluded")
        println(io, "Screened,", n_raw, ",0")
        println(io, "Drop missing,", n_clean, ",", n_dropped)
        println(io, "Final cohort,", n_clean, ",0")
    end
    return path
end

"Count values in `xs` at or above `threshold`, as a `Dict` for `:json` storage."
function count_above(xs, threshold)
    return Dict(
        "threshold" => threshold,
        "count" => count(>=(threshold), xs),
    )
end

"""
Stage the in-repo `typst/archer` package under `output/_typst_packages/local/archer/0.1.0`
so the example `.typ` files can `#import "@local/archer:0.1.0"` before `@preview/archer`
is published to Typst Universe. Returns constant `typst_args` pointing to that directory.
"""
function archer_typst_args(archer_pkg_dir::AbstractString)
    root = Base.active_project() === nothing ? pwd() : dirname(Base.active_project())
    rel_pkg_root = "output/_typst_packages"
    dest = joinpath(root, rel_pkg_root, "local", "archer", "0.1.0")
    src = joinpath(archer_pkg_dir, "typst", "archer")
    mkpath(dest)
    for (dir, _, files) in walkdir(src)
        rel = relpath(dir, src)
        target_dir = rel == "." ? dest : joinpath(dest, rel)
        mkpath(target_dir)
        for fname in files
            src_file = joinpath(dir, fname)
            dst_file = joinpath(target_dir, fname)
            bytes = read(src_file)
            if !isfile(dst_file) || read(dst_file) != bytes
                write(dst_file, bytes)
            end
        end
    end
    return String["--package-path", rel_pkg_root]
end
