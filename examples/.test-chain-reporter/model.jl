# A toy posterior and a random-walk Metropolis sampler that reports progress
# through a plain `progress` callback, as run_deterministic_chain does: no
# Archer, no MCMCProgress. The sleep stands in for an expensive likelihood.

using Random: Random, Xoshiro, randn

const STEP_SECONDS = 0.001

"""
Whether chains run at different speeds (the `staggered` mode): chain `k` waits
`k` times `STEP_SECONDS` per iteration (`sleep` works in whole milliseconds), so
chain 1 finishes first and chain 4 last, about four times as late. Read from the
environment, which Archer does not hash (it would hash a global `Ref`).
"""
staggered() = get(ENV, "CHAIN_REPORTER_STAGGERED", "false") == "true"

"Data drawn from a normal distribution with mean `truth` and standard deviation 2."
simulate(rng::Random.AbstractRNG, truth::Real; n::Integer = 200) = truth .+ 2 .* randn(rng, n)

"Log posterior of (mean, log standard deviation) under flat priors."
function logposterior(θ, data)
    μ, logσ = θ
    σ = exp(logσ)
    return -length(data) * logσ - sum(abs2, data .- μ) / (2σ^2)
end

"""
    run_mh(rng, data, start, scale; iterations, progress = nothing, step_seconds)

Random-walk Metropolis from `start` with step `scale`, waiting `step_seconds`
per iteration. After each iteration, calls
`progress((; iteration, accepted_count))` if given.
"""
function run_mh(
    rng,
    data,
    start,
    scale;
    iterations::Integer,
    progress = nothing,
    step_seconds::Real = STEP_SECONDS,
)
    current = collect(Float64, start)
    lp = logposterior(current, data)
    samples = Matrix{Float64}(undef, iterations, 2)
    accepted_count = 0
    for iteration in 1:iterations
        proposal = current .+ scale .* randn(rng, 2)
        lp_new = logposterior(proposal, data)
        if log(rand(rng)) < lp_new - lp
            current, lp = proposal, lp_new
            accepted_count += 1
        end
        samples[iteration, :] .= current
        sleep(step_seconds)
        progress === nothing || progress((; iteration, accepted_count))
    end
    return (; samples, accepted = accepted_count / iterations)
end

"""
A short pilot run that picks a step size and a starting point. It uses a fixed
number of pilot iterations, not one pilot per chain, so adding a chain does not
change it, and so does not rebuild the other chains.
"""
function tune_proposal(rng, data; pilot_iterations::Integer, progress = nothing)
    start = [sum(data) / length(data), 0.0]
    pilot = run_mh(rng, data, start, 0.1; iterations = pilot_iterations, progress)
    scale = pilot.accepted > 0.4 ? 0.2 : 0.05
    return (; start = pilot.samples[end, :], scale)
end

"""
    run_chain(rng, data, tuning, chain; iterations, progress = nothing)

One main chain from `tuning`, with its own `rng`. Like run_deterministic_chain,
it adds its chain number to every progress event.
"""
function run_chain(rng, data, tuning, chain::Integer; iterations::Integer, progress = nothing)
    chain_progress = progress === nothing ? nothing : event -> progress(merge(event, (; chain)))
    start = tuning.start .+ 0.1 .* randn(rng, 2)
    step_seconds = staggered() ? STEP_SECONDS * chain : STEP_SECONDS
    return run_mh(
        rng,
        data,
        start,
        tuning.scale;
        iterations,
        progress = chain_progress,
        step_seconds,
    )
end

"The chains' draws after `burnin`, stacked."
combine_chains(chains, burnin::Integer) = reduce(vcat, (c.samples[(burnin + 1):end, :] for c in chains))

"Posterior means of the mean and standard deviation."
summarize(draws) = (; mean = sum(draws[:, 1]) / size(draws, 1), sd = sum(exp, draws[:, 2]) / size(draws, 1))

"""
    run_example(args, make_pipeline)

Run the example in mode `first(args)`:

- `footer` (the default): a live build, with the chains of each bundle grouped
  under one heading and each chain's progress on its own line;
- `staggered`: as `footer`, but chain `k` runs `k` times slower, so
  chains finish one by one: each leaves its bundle's heading as it finishes, the
  freed slot starts the next chain, and the last chain of a bundle gets its own
  line;
- `lines`: plain lines, with a progress line logged every tenth of each chain;
- `rebuild`: build the pipeline without reporters, add them, then add a fifth
  chain, printing what each build rebuilt. The first two builds are quiet; the
  third is shown, so you can watch the new chains run.

`make_pipeline(; chains, report)` builds the pipeline, with or without
`progress = tar_reporter(...)` on the chains.
"""
function run_example(args, make_pipeline)
    mode = isempty(args) ? "footer" : first(args)
    mode == "rebuild" && return rebuild_check(make_pipeline)
    modes = ("footer", "staggered", "lines")
    mode in modes || error("mode must be one of $(join(modes, ", ")) or rebuild, got $mode")
    ENV["CHAIN_REPORTER_STAGGERED"] = string(mode == "staggered")
    progress = mode == "lines" ? :lines : :live
    mktempdir() do dir
        tar_make(
            make_pipeline(; chains = 4, report = true);
            store = joinpath(dir, "_targets"),
            progress,
            jobs = 4,
        )
    end
    return nothing
end

function rebuild_check(make_pipeline)
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        # the build's output, including the reporters' lines, goes to `io`
        built(p; io = devnull) = sort(tar_make(p; store, io, jobs = 4).built)
        first = built(make_pipeline(; chains = 4, report = false))
        println("1. 4 chains, no reporters: built ", length(first), " targets")
        println("2. add progress = tar_reporter(...): rebuilt ", built(make_pipeline(; chains = 4, report = true)))
        println("   (expected: nothing)")
        println("3. add a fifth chain, shown as it builds:")
        fifth = built(make_pipeline(; chains = 5, report = true); io = stdout)
        println("   rebuilt ", fifth)
        println("   (expected: chain_5_a, chain_5_b, fit_a, fit_b, summary_a, summary_b)")
    end
    return nothing
end
