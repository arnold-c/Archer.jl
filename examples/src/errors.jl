## errors: targets that fail, and what a failure does

"The square root of `x`, which fails for a negative `x`."
checked_sqrt(x) = x >= 0 ?
    sqrt(x) :
    throw(DomainError(x, "no square root of a negative number"))

const TABLE = Dict("a" => 1, "b" => 2)

"The value of `key` in a small table; fails for a key it does not have."
lookup(key) = TABLE[key]

describe_lookup(value) = value === nothing ? "no value" : "value $value"

"""
    flaky_connection(name)

Fails on its first call in each Julia session (for each `name`), like a
connection that needs a second try. How many calls there have been is kept in
a file, not in a global, since Archer would track a global's value as code.
"""
function flaky_connection(name)
    marker = joinpath(tempdir(), "archer-examples-$(getpid())-$name")
    isfile(marker) && return "connected"
    touch(marker)
    return error("connection reset by peer (this happens once per session)")
end

"Helper that succeeds before the failing step (stays compiled under `trace_guided`)."
@noinline function preprocess_series(xs::AbstractVector{<:Real})
    return [float(x) for x in xs if isfinite(x)]
end

"Inner step that fails when an element falls below the series mean."
@noinline function scale_element(idx::Int, val::Float64, mean_val::Float64)
    delta = val - mean_val
    return checked_sqrt(delta)
end

@noinline function normalize_series(cleaned::Vector{Float64})
    mean_val = sum(cleaned) / length(cleaned)
    out = Vector{Float64}(undef, length(cleaned))
    for (i, v) in enumerate(cleaned)
        out[i] = scale_element(i, v, mean_val)
    end
    return out
end

"""
    analyze_series(xs)

Multi-step helper for exercising `pick_errors` stacktrace scrolling and
`debug_target` (`Debugger.jl` / `Infiltrator.jl`). `preprocess_series` finishes
normally before `normalize_series -> scale_element -> checked_sqrt` fails on an
element below the mean.
"""
function analyze_series(xs)
    cleaned = preprocess_series(xs)
    return normalize_series(cleaned)
end
