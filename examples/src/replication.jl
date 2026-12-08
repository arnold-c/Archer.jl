## replication: many cheap random repetitions, batched

"The mean of a resample (with replacement) of `xs`."
bootstrap_mean(xs) = mean_of(rand(xs, length(xs)))

"Whether a z test on `n` normal draws shifted by `shift` detects the shift."
detects_shift(n; shift = 0.5) = mean_of(randn(n) .+ shift) * sqrt(n) > 1.96

"The central 95% of the values in `xs`."
function interval(xs)
    sorted = sort(xs)
    at(p) = sorted[clamp(round(Int, p * length(sorted)), 1, length(sorted))]
    return (lower = at(0.025), upper = at(0.975))
end
