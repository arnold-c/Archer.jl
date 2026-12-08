## branching: dynamic branching over the elements of a target

"`n` draws from an exponential distribution with rate `rate`."
exponential_draws(n, rate = 1.0) = randexp(n) ./ rate

"The mean of `xs`."
mean_of(xs) = sum(xs) / length(xs)
