# Dynamic branching, with macros: `pattern` runs a target once per element of
# another target (a branch each), and consumers receive the vector of branch
# values. The function form is in ../branching_functions/_targets.jl.
#
#     make_targets(pipeline = :branching_macros)

using Archer
using ArcherExamples

@pipeline begin
    @target sizes = [10, 100, 1000]
    @target rates = [0.5, 2.0]
    # one branch per size; each receives one element of `sizes`
    @target draws = exponential_draws(sizes) pattern = sizes
    # branching over a branching target: one branch per `draws` branch
    @target means = mean_of(draws) pattern = draws
    # a plain target: receives every branch of `means`, as a vector
    @target overall_mean = mean_of(means)
    # pattern combinators: every combination of sizes and rates (6 branches) ...
    @target grid_means = mean_of(exponential_draws(sizes, rates)) pattern = cross(
        sizes,
        rates,
    )
    # ... elements paired by position, from the first two sizes (2 branches) ...
    @target paired = (sizes, rates) pattern = map(head(sizes, 2), rates)
    # ... and two sizes picked at random, the same two on every build
    @target picked = sizes pattern = sample(sizes, 2)
end
