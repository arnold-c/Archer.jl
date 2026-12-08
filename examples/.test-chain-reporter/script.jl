# Per-chain MCMC targets with tar_reporter, in the macro form.
#
# Each data bundle (a, b) has a tuning target, one target per chain, and a fit
# that combines them, from a fragment spliced into an outer @map, as an
# mcmc_targets fragment would be. The sampler only takes a `progress` callback;
# the chain targets pass it tar_reporter(iterations).
#
# Run from this directory, in a terminal, with threads so the chains overlap:
#
#     julia --project=. -t 4,1 script.jl          # live footer: chains grouped per bundle
#     julia --project=. -t 4,1 script.jl staggered  # chains at different speeds
#     julia --project=. -t 4,1 script.jl lines    # plain lines: a log line every 10%
#     julia --project=. -t 4,1 script.jl rebuild  # adding reporters rebuilds nothing,
#                                                 # then watch a fifth chain build
#
# functional.jl builds the same pipeline with tar_pipeline and tar_map.

using Archer
include("model.jl")

# Two versions of the fragment, written out in full: the second only adds
# `progress = tar_reporter(iterations)`, which is left out of the chains' hashes.
function mcmc_targets(; chains::Integer, report::Bool)
    report || return @targets begin
        @target tuning = tune_proposal(Xoshiro(tar_seed()), data; pilot_iterations)
        @map(1:chains) do k
            @target chain = run_chain(Xoshiro(tar_seed()), data, tuning, k; iterations)
        end
        @target fit = combine_chains(collect(chain), burnin)
    end
    return @targets begin
        @target tuning = tune_proposal(Xoshiro(tar_seed()), data; pilot_iterations)
        @map(1:chains) do k
            @target chain = run_chain(
                Xoshiro(tar_seed()),
                data,
                tuning,
                k;
                iterations,
                progress = tar_reporter(iterations),
            )
        end
        @target fit = combine_chains(collect(chain), burnin)
    end
end

# Each setting is its own target, so a chain depends only on what it uses:
# changing `burnin` rebuilds the fits, not the chains.
pipeline(; chains::Integer, report::Bool) = @pipeline begin
    @target iterations = 3000
    @target pilot_iterations = 400
    @target burnin = 500
    @map((a = 1.0, b = 3.0)) do truth
        @target data = simulate(Xoshiro(tar_seed()), truth)
        mcmc_targets(; chains, report)
        @target summary = summarize(fit)
    end
end

run_example(ARGS, pipeline)
