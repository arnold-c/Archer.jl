# Shared by the reproductions in this folder. Each builds a throwaway project,
# then reports whether the bug it looks for shows up.

using Targets

"Write `code` as `_targets.jl` in a fresh directory; return the directory and the script."
function project(code::AbstractString)
    dir = mktempdir()
    script = joinpath(dir, "_targets.jl")
    write(script, code)
    return dir, script
end

store_of(dir) = joinpath(dir, "_targets")

build(dir, script; kwargs...) = tar_make(;
    script,
    store = store_of(dir),
    root = dir,
    io = devnull,
    kwargs...,
)

"""
Print the verdict and exit: 1 when the bug reproduces (like a failing check, and
like everystate's non-zero exit for a violated invariant), 0 when it does not.
"""
function verdict(bug::AbstractString, reproduced::Bool, details)
    println(reproduced ? "REPRODUCED" : "not reproduced", ": ", bug)
    foreach(line -> println("  ", line), details)
    exit(reproduced ? 1 : 0)
end
