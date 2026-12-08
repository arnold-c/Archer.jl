# Static branching and fragments, with functions. The macro form is in
# ../mapping_macros/_targets.jl.
#
#     tar_make(pipeline = :mapping_functions)
#
# `tar_map` calls its template once per value and suffixes the names of the
# targets it returns: `smoothed_short`, `error_short`, `smoothed_medium`, ...
# Within one call, `error`'s argument `smoothed` means that call's `smoothed`.

using Archer
using ArcherExamples

const WINDOWS = (short = 3, medium = 9, long = 31)

windows = tar_map(WINDOWS) do window
    (
        target(:smoothed, signal -> moving_average(signal, window)),
        target(:error, (smoothed, truth) -> rmse(smoothed, truth)),
    )
end

# Targets can be declared apart from the pipeline (in another file, or returned
# by a function) and passed to `tar_pipeline` with the rest.
reporting = (target(:report, best -> describe_best(best)),)

tar_pipeline(
    target(:truth, () -> sine_wave(200)),
    target(:signal, truth -> add_noise(truth, 0.3)),
    windows,
    # `tar_combine` passes a group's values positionally, in order
    tar_combine(
        :best,
        (errors...) -> best_window(NamedTuple{keys(WINDOWS)}(errors)),
        windows.error,
    ),
    reporting,
)
