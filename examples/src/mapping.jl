## mapping: static branching, a copy of some targets for each of a few values

"One period of a sine wave, at `n` points."
sine_wave(n) = [sin(2π * i / n) for i in 1:n]

"`xs` plus normal noise with standard deviation `sd`."
add_noise(xs, sd) = xs .+ sd .* randn(length(xs))

"The moving average of `xs` over `window` points (fewer at the ends)."
function moving_average(xs, window)
    half = window ÷ 2
    return map(eachindex(xs)) do i
        nearby = xs[max(firstindex(xs), i - half):min(lastindex(xs), i + half)]
        sum(nearby) / length(nearby)
    end
end

"The root mean squared difference between `xs` and `truth`."
rmse(xs, truth) = sqrt(sum(abs2, xs .- truth) / length(xs))

"The window with the smallest error, from a `NamedTuple` of errors keyed by window."
best_window(errors::NamedTuple) = (window = argmin(errors), rmse = minimum(errors))

describe_best(best) = "best window: $(best.window) (rmse $(round(best.rmse; digits = 3)))"
