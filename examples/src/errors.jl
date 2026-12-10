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
    cleaned = [float(x) for x in xs if isfinite(x)]
    # A small smoothing pass that succeeds cleanly; runs natively under `trace_guided`.
    acc = 0.0
    for _ in 1:20_000
        for v in cleaned
            acc = 0.99 * acc + 0.01 * v
        end
    end
    return acc >= 0 ? cleaned : cleaned
end

"Leaf calculation that passes a negative deviation into `checked_sqrt`."
@noinline function compute_deviation(idx::Int, centered::Float64, offset::Float64)
    delta = centered - offset
    return checked_sqrt(delta)
end

"Inner per-element scaling step with local variables to inspect in `debug>`."
@noinline function scale_element(idx::Int, val::Float64, mean_val::Float64, offset::Float64)
    centered = val - mean_val
    return compute_deviation(idx, centered, offset)
end

@noinline function normalize_window(window::Vector{Float64}, offset::Float64)
    window_mean = sum(window) / length(window)
    out = Vector{Float64}(undef, length(window))
    for (i, v) in enumerate(window)
        out[i] = scale_element(i, v, window_mean, offset)
    end
    return out
end

"Recursive refinement passes so the call stack is deep enough to scroll and step through."
@noinline function refine_window(window::Vector{Float64}, depth::Int, offset::Float64)
    depth <= 0 && return normalize_window(window, offset)
    adjusted = [v + 0.1 * depth for v in window]
    return refine_window(adjusted, depth - 1, offset)
end

@noinline function rescale_window(cleaned::Vector{Float64}, stage::Int, fold::Int)
    offset = 0.5 * (stage - 1) + 0.25 * (fold - 1)
    return refine_window(cleaned, 12, offset)
end

@noinline function score_batch(cleaned::Vector{Float64}, stage::Int, fold::Int)
    batch_size = length(cleaned)
    batch_size == 0 && error("empty batch")
    return rescale_window(cleaned, stage, fold)
end

@noinline function evaluate_fold(cleaned::Vector{Float64}, stage::Int, fold::Int)
    return score_batch(cleaned, stage, fold)
end

@noinline function evaluate_stage(cleaned::Vector{Float64}, stage::Int)
    total = 0.0
    for fold in 1:2
        scores = evaluate_fold(cleaned, stage, fold)
        total += sum(scores)
    end
    return total
end

@noinline function run_analysis_stages(cleaned::Vector{Float64}; n_stages::Int = 2)
    results = Float64[]
    for stage in 1:n_stages
        push!(results, evaluate_stage(cleaned, stage))
    end
    return results
end

"""
    analyze_series(xs)

Deeply nested multi-step helper for exercising `pick_errors` full-screen
stacktrace scrolling and `debug_target` (`Debugger.jl` / `Infiltrator.jl`).
`preprocess_series` finishes normally (and stays compiled under
`debugger_compile = "trace_guided"`) before the nested analysis chain
(`run_analysis_stages` → `evaluate_stage` → `evaluate_fold` → `score_batch` →
`rescale_window` → `refine_window` → `normalize_window` → `scale_element` →
`compute_deviation` → `checked_sqrt`) fails on an element below the window mean.
"""
function analyze_series(xs)
    cleaned = preprocess_series(xs)
    return run_analysis_stages(cleaned; n_stages = 2)
end

## Second nested failure: collinear design matrix in a small linear fit

@noinline function check_invertible(gram::Matrix{Float64}, col_stds::Vector{Float64})
    diag_vals = [gram[i, i] for i in 1:size(gram, 1)]
    min_diag = minimum(diag_vals)
    min_diag > 1e-12 || throw(
        ArgumentError(
            "singular Gram matrix: column with near-zero variance (min_diag = $min_diag, col_stds = $col_stds)",
        ),
    )
    return gram
end

@noinline function solve_normal_equations(
    Z::Matrix{Float64},
    y::Vector{Float64},
    col_stds::Vector{Float64},
)
    gram = Z' * Z
    rhs = Z' * y
    check_invertible(gram, col_stds)
    return gram \ rhs
end

@noinline function standardize_columns(X::Matrix{Float64})
    n, p = size(X)
    col_means = [sum(@view X[:, j]) / n for j in 1:p]
    col_stds = [sqrt(sum((X[i, j] - col_means[j])^2 for i in 1:n) / n) for j in 1:p]
    Z = zeros(Float64, n, p)
    for j in 1:p
        s = col_stds[j]
        for i in 1:n
            Z[i, j] = s == 0.0 ? 0.0 : (X[i, j] - col_means[j]) / s
        end
    end
    return Z, col_means, col_stds
end

@noinline function prepare_design(X::Matrix{Float64}, y::Vector{Float64})
    size(X, 1) == length(y) ||
        throw(DimensionMismatch("X has $(size(X, 1)) rows but y has $(length(y))"))
    return standardize_columns(X)
end

"""
    fit_regression(X, y)

Nested linear-model helper that fails with a descriptive `ArgumentError` when
a predictor column has zero variance, leaving `X`, `y`, `col_means`, `col_stds`,
and `gram` ready to inspect across frames in `debug_target(:model_fit)`.
"""
function fit_regression(X::Matrix{Float64}, y::Vector{Float64})
    Z, col_means, col_stds = prepare_design(X, y)
    return solve_normal_equations(Z, y, col_stds)
end
