# Check that hashes survive a change of Julia version, so that upgrading Julia
# does not mark anything outdated. Run it once per Julia version, against the
# same stores, e.g. with juliaup, from the repository root:
#
#   julia +1.10 examples/version_check.jl --reset     # build with the oldest version
#   julia +1.11 examples/version_check.jl             # must build nothing
#   julia +release examples/version_check.jl          # must build nothing
#
# Each later run exits with status 1 if a target was rebuilt. It also prints, per
# target, how its code was hashed: `source` hashes are stable across Julia
# versions, while `lowered` ones are not (those targets are *expected* to rebuild
# once, and the run says so instead of failing).
#
# Both basics pipelines are checked, since functions are hashed from their source
# and macro targets from their expressions. Their stores live in
# `examples/.version_check/<pipeline>/` (set ARCHER_VERSION_CHECK_DIR to put them
# elsewhere).

# A temporary environment with this repository's Archer and the examples'
# helpers, so the script runs under any Julia version without a manifest of its own.
using Pkg
Pkg.activate(; temp = true, io = devnull)
Pkg.develop(
    [PackageSpec(; path = dirname(@__DIR__)), PackageSpec(; path = @__DIR__)];
    io = devnull,
)
using Archer

const PIPELINES = (:basics_functions, :basics_macros)

function main(args)
    dir = get(ENV, "ARCHER_VERSION_CHECK_DIR", joinpath(@__DIR__, ".version_check"))
    "--reset" in args && rm(dir; recursive = true, force = true)
    return maximum(
        pipeline -> check_pipeline(pipeline, joinpath(dir, string(pipeline))),
        PIPELINES,
    )
end

function check_pipeline(pipeline, store)
    first_run = !isdir(store)
    println(
        "Julia ",
        VERSION,
        ", ",
        pipeline,
        first_run ? "  (first run: building the reference store)" : "",
    )
    summary = make_targets(; pipeline, root = @__DIR__, store, io = devnull)
    println("  built:   ", summary.built)
    println("  skipped: ", summary.skipped)

    meta = target_metadata(; store)
    println("  hash source per target:")
    for row in meta
        println(
            "    ",
            rpad(row.name, 20),
            row.hash_source,
            "   command ",
            first(row.command_hash, 8),
            "  code ",
            first(row.code_hash, 8),
            "  (built with Julia ",
            row.julia_version,
            ")",
        )
    end
    open(
        io -> println(io, "Julia ", VERSION, ": built=", summary.built),
        joinpath(store, "versions.log"),
        "a",
    )

    first_run && return 0
    isempty(summary.built) &&
        (println("OK: nothing rebuilt under Julia ", VERSION); return 0)
    lowered = [Symbol(row.name) for row in meta if row.hash_source == "lowered"]
    if all(in(lowered), summary.built)
        println("Rebuilt only targets hashed from lowered code (expected): ", summary.built)
        return 0
    end
    println("FAIL: targets with source-based hashes were rebuilt under Julia ", VERSION)
    return 1
end

exit(main(ARGS))
