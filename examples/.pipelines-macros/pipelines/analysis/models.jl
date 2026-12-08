fit_mean(xs) = (n = length(xs), mean = sum(xs) / length(xs))
summarize_fit(fit) = "n = $(fit.n), mean = $(round(fit.mean; digits = 2))"
