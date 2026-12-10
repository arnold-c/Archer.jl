# Errors, with functions: what a failure does is each target's `error` option,
# and `retries` tries again within the build. The macro form is in
# ../errors_macros/_targets.jl.
#
#     make_targets(pipeline = :errors_functions)
#
# Some targets here fail on purpose. With the default, `error = :stop`, a
# failure stops the build; these modes let it finish, and every failed target
# is tried again on the next build.

using Archer
using ArcherExamples

assemble_pipeline(
    target(:inputs, () -> [4.0, -1.0, 9.0]),
    # :trim: the branch for -1.0 fails and is left out, so `roots` is [2.0, 3.0]
    target(:roots, inputs -> checked_sqrt(inputs); pattern = :inputs, error = :trim),
    # :null: `value` fails, and its consumers receive `nothing` instead
    target(:value, () -> lookup("c"); error = :null),
    target(:value_text, value -> describe_lookup(value)),
    # :continue: `strict` fails and blocks its descendants, but the build goes on
    target(:strict, () -> checked_sqrt(-4.0); error = :continue),
    target(:after_strict, strict -> strict + 1),
    # multi-step failures for inspecting deeper stacktraces and `debug_target`
    target(:series, () -> [10.0, 12.0, 2.0, 14.0]),
    target(:analysis, series -> analyze_series(series); error = :continue),
    target(:design_matrix, () -> [1.0 5.0 2.0; 2.0 5.0 4.0; 3.0 5.0 7.0; 4.0 5.0 9.0]),
    target(:response, () -> [3.1, 6.2, 9.8, 12.4]),
    target(:model_fit, (design_matrix, response) -> fit_regression(design_matrix, response); error = :continue),
    # retries: fails on its first attempt in each session, then succeeds
    target(:connection, () -> flaky_connection("errors_functions"); retries = 2),
)
