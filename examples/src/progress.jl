## progress: long targets that report how far they have got

"`n` normal draws with mean 1."
observations(n) = randn(n) .+ 1.0

"""
    run_chain(data, chain; iterations, delay, progress = nothing)

A random-walk Metropolis sampler for the mean of `data` (unit variance, flat
prior), starting from `chain`. Each iteration waits `delay` seconds, standing
in for an expensive likelihood. After each one it calls
`progress((; iteration, accepted_count))`, if given: pass `progress_reporter(iterations)`
to show the chain's progress on its target's line in `make_targets`'s footer.
Returns the draws.
"""
function run_chain(data, chain; iterations, delay, progress = nothing)
    logp(μ) = -sum(abs2, data .- μ) / 2
    μ, accepted_count = float(chain), 0
    draws = Vector{Float64}(undef, iterations)
    for iteration in 1:iterations
        proposal = μ + 0.2 * randn()
        if log(rand()) < logp(proposal) - logp(μ)
            μ, accepted_count = proposal, accepted_count + 1
        end
        draws[iteration] = μ
        sleep(delay)
        progress === nothing || progress((; iteration, accepted_count))
    end
    return draws
end

"The draws of all `chains` after the first `burnin` of each, logging how many there are."
function combine_chains(chains, burnin)
    draws = reduce(vcat, (c[(burnin + 1):end] for c in chains))
    @info "combined $(length(chains)) chains: $(length(draws)) draws"
    return draws
end

"Wait `seconds`, then return them."
pause(seconds) = (sleep(seconds); seconds)
