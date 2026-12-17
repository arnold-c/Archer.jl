"""
The functions the example pipelines in `pipelines/` call, one file per feature.

Keeping them in a package (rather than in `_targets.jl`) is how Archer
projects are meant to be laid out: the pipeline script only says which targets
there are, and stored values of types defined here can be read back later.
Archer tracks the source of everything here, since it is under the project
directory: edit a function (with Revise loaded) and the targets that reach it
rebuild.
"""
module ArcherExamples

using Random: randexp, randn

include("basics.jl")
export read_numbers, drop_missing, rescale, describe, write_summary

include("branching.jl")
export exponential_draws, mean_of

include("mapping.jl")
export sine_wave, add_noise, moving_average, rmse, best_window, describe_best

include("replication.jl")
export bootstrap_mean, detects_shift, interval

include("errors.jl")
export checked_sqrt, lookup, describe_lookup, flaky_connection, analyze_series, fit_regression

include("parallel.jl")
export slow_square, not_thread_safe

include("progress.jl")
export observations, run_chain, combine_chains, pause

include("storage.jl")
export make_table, write_csv, expensive_total

include("typst.jl")
export summary_dict, write_exclusions_csv, count_above, archer_typst_args

end
