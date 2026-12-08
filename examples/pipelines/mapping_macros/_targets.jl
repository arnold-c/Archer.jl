# Static branching and fragments, with macros. The function form is in
# ../mapping_functions/_targets.jl.
#
#     make_targets(pipeline = :mapping_macros)
#
# `@map_targets` declares its block's targets once per value, with suffixed names:
# `smoothed_short`, `error_short`, `smoothed_medium`, ... Within the block,
# `smoothed` means that branch's `smoothed`.

using Archer
using ArcherExamples

const WINDOWS = (short = 3, medium = 9, long = 31)

# A fragment: targets declared apart from the pipeline (in another file, or
# returned by a function), spliced into the block below. Names are resolved
# when the pipeline is put together, so it can refer to `best`.
reporting = @targets begin
    @target report = describe_best(best)
end

@pipeline begin
    @target truth = sine_wave(200)
    @target signal = add_noise(truth, 0.3)
    @map_targets(WINDOWS) do window
        @target smoothed = moving_average(signal, window)
        @target error = rmse(smoothed, truth)
    end
    # outside the @map_targets, `error` is all of its targets: (short = ..., medium = ..., long = ...)
    @target best = best_window(error)
    reporting
end
