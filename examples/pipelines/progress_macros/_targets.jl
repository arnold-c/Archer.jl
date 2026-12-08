# Progress in the terminal, with macros. The function form is in
# ../progress_functions/_targets.jl. In a terminal, start Julia with threads
# (`julia -t 4`), then
#
#     make_targets(pipeline = :progress_macros, jobs = 3)
#
# Below the log, `make_targets` keeps a footer of what is running. The four chains
# of the `@map_targets` are grouped under one heading with a bar for the map, and each
# chain shows its own bar, from `progress_reporter`. Chain k waits 4k ms per
# iteration, so the chains finish one after another: each leaves the heading
# when done, its job starts the next target (the fourth chain, or a `paused`
# branch), and `posterior_mean` runs once the slowest chain is done. The
# `paused` branches take different times too, so they also finish one by one.

using Archer
using ArcherExamples

@pipeline begin
    @target iterations = 500
    @target burnin = 100
    @target data = observations(100)
    # `progress = progress_reporter(iterations)` shows the chain's progress on its line.
    # It is left out of the target's hash: adding or removing it rebuilds nothing.
    @map_targets(1:4) do chain
        @target draws = run_chain(
            data,
            chain;
            iterations,
            delay = 0.004 * chain,
            progress = progress_reporter(iterations),
        )
    end
    # `combine_chains` logs with @info: messages appear above the footer
    @target posterior_mean = mean_of(combine_chains(collect(draws), burnin))
    @target pauses = [0.5, 1.5, 2.5, 3.5]
    @target paused = pause(pauses) pattern = pauses
end
