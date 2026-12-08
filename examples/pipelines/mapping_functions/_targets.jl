# Static branching and fragments, with functions. The macro form is in
# ../mapping_macros/_targets.jl.
#
#     make_targets(pipeline = :mapping_functions)
#
# `map_targets` calls its template once per value and suffixes the names of the
# targets it returns: `smoothed_short`, `error_short`, `smoothed_medium`, ...
# Within one call, `error`'s argument `smoothed` means that call's `smoothed`.

using Archer
using ArcherExamples

const WINDOWS = (short = 3, medium = 9, long = 31)

windows = map_targets(WINDOWS) do window
    (
        target(:smoothed, signal -> moving_average(signal, window)),
        target(:error, (smoothed, truth) -> rmse(smoothed, truth)),
    )
end

# Targets can be declared apart from the pipeline (in another file, or returned
# by a function) and passed to `assemble_pipeline` with the rest.
reporting = (target(:report, best -> describe_best(best)),)

assemble_pipeline(
    target(:truth, () -> sine_wave(200)),
    target(:signal, truth -> add_noise(truth, 0.3)),
    windows,
    # `combine_targets` passes a group's values positionally, in order
    combine_targets(
        :best,
        (errors...) -> best_window(NamedTuple{keys(WINDOWS)}(errors)),
        windows.error,
    ),
    reporting,
)
