# The pipeline of script.jl in the functional form: tar_pipeline, target and
# tar_map, nested. The footer groups the chains the same way, and adding
# `progress = tar_reporter(iterations)` rebuilds nothing here too.
#
#     julia --project=. -t 4,1 functional.jl          # live footer
#     julia --project=. -t 4,1 functional.jl staggered  # chains at different speeds
#     julia --project=. -t 4,1 functional.jl lines    # plain lines
#     julia --project=. -t 4,1 functional.jl rebuild  # adding reporters rebuilds nothing

using Archer
include("model.jl")

# The chain targets of one bundle. As in script.jl, the second version only adds
# the reporter.
function chain_targets(chains::Integer, report::Bool)
    report || return tar_map(1:chains) do k
        target(
            :chain,
            (data, tuning, iterations) ->
                run_chain(Xoshiro(tar_seed()), data, tuning, k; iterations),
        )
    end
    return tar_map(1:chains) do k
        target(
            :chain,
            (data, tuning, iterations) -> run_chain(
                Xoshiro(tar_seed()),
                data,
                tuning,
                k;
                iterations,
                progress = tar_reporter(iterations),
            ),
        )
    end
end

function pipeline(; chains::Integer, report::Bool)
    iterations = target(:iterations, () -> 3000)
    pilot_iterations = target(:pilot_iterations, () -> 400)
    burnin = target(:burnin, () -> 500)
    bundles = tar_map((a = 1.0, b = 3.0)) do truth
        chain = chain_targets(chains, report)
        (
            target(:data, () -> simulate(Xoshiro(tar_seed()), truth)),
            target(
                :tuning,
                (data, pilot_iterations) ->
                    tune_proposal(Xoshiro(tar_seed()), data; pilot_iterations),
            ),
            chain,
            tar_combine(:fit, (burnin, chains...) -> combine_chains(chains, burnin), burnin, chain.chain),
            target(:summary, fit -> summarize(fit)),
        )
    end
    return tar_pipeline(iterations, pilot_iterations, burnin, bundles)
end

run_example(ARGS, pipeline)
