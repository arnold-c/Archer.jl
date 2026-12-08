# Dynamic branching, with functions: `pattern` runs a target once per element
# of another target (a branch each), and consumers receive the vector of branch
# values. The macro form is in ../branching_macros/_targets.jl.
#
#     make_targets(pipeline = :branching_functions)

using Archer
using ArcherExamples

assemble_pipeline(
    target(:sizes, () -> [10, 100, 1000]),
    target(:rates, () -> [0.5, 2.0]),
    # one branch per size; each receives one element of `sizes`
    target(:draws, sizes -> exponential_draws(sizes); pattern = :sizes),
    # branching over a branching target: one branch per `draws` branch
    target(:means, draws -> mean_of(draws); pattern = :draws),
    # a plain target: receives every branch of `means`, as a vector
    target(:overall_mean, means -> mean_of(means)),
    # pattern combinators: every combination of sizes and rates (6 branches) ...
    target(
        :grid_means,
        (sizes, rates) -> mean_of(exponential_draws(sizes, rates));
        pattern = Cross(:sizes, :rates),
    ),
    # ... elements paired by position, from the first two sizes (2 branches) ...
    target(
        :paired,
        (sizes, rates) -> (sizes, rates);
        pattern = Map(Head(:sizes, 2), :rates),
    ),
    # ... and two sizes picked at random, the same two on every build
    target(:picked, sizes -> sizes; pattern = Sample(:sizes, 2)),
)
