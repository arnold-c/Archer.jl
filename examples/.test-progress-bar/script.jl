# How Archer's live footer gets on with progress bars drawn by targets.
#
# The pipeline mixes two MCMC targets, which draw their own progress bars, with
# ordinary targets that run alongside them: some log with `@info` (printed above
# the footer), one prints straight to stdout, and a dynamic branching target
# starts and finishes branches throughout, so the footer changes while the bars
# are drawn. The second model starts from the first's draws, so the two bars are
# never drawn at once; diagnostics of the first model log while it samples.
#
# Run in a terminal (the footer is only drawn when stdout is a TTY), with threads
# so the jobs overlap and the footer ticks on the interactive thread:
#
#     julia --project=. -t 4,1 script.jl footer   # mcmc_progress_reporter: runs under their target
#     julia --project=. -t 4,1 script.jl lines    # mcmc_progress_reporter, Archer footer off
#     julia --project=. -t 4,1 script.jl term     # MCMCProgress TermBackend
#     julia --project=. -t 4,1 script.jl logging  # MCMCProgress ProgressLoggingBackend
#
# Outside the live footer (`lines`), `mcmc_progress_reporter` hands runs to the backend
# named by the `mcmc_reporter` preference in LocalPreferences.toml: Term here.

using MCMCProgress
using Term
using ProgressLogging
using TerminalLoggers: TerminalLogger
using Logging: with_logger
using Archer

const WARMUP = 100
const DRAWS = 200
const STEP_SECONDS = 0.02
const JOBS = 4

## The samplers

"Run `steps` fake iterations of a phase called `name` on `chain`."
function run_phase!(chain, name, steps)
    phase = open_phase!(chain, name, Determinate(steps))
    for step in 1:steps
        sleep(STEP_SECONDS)
        advance!(phase, step)
    end
    close_phase!(phase)
    return nothing
end

function fake_sampler(backend, label)
    # a made-up acceptance rate per chain, shown as live diagnostics
    acceptance() = [(acceptance = 0.6 + 0.3 * rand(),) for _ in 1:2]
    progress(; label, nchains = 2, backend, diagnostics = acceptance) do run
        @sync for chain in 1:2
            Threads.@spawn begin
                run_phase!(chain_at(run, chain), "Warmup", WARMUP)
                run_phase!(chain_at(run, chain), "Sampling", DRAWS)
            end
        end
    end
    return DRAWS
end

sample_footer(label) = fake_sampler(mcmc_progress_reporter(), label)
sample_term(label) = fake_sampler(TermBackend(), label)
sample_logging(label) = with_logger(
    () -> fake_sampler(ProgressLoggingBackend(), label),
    TerminalLogger(),
)

## The other targets

function load_raw()
    @info "reading raw data"
    sleep(1.0)
    return collect(1:100)
end

function clean(raw)
    sleep(0.5)
    return filter(iseven, raw)
end

"Slow feature engineering that logs as it goes, while the first model samples."
function features(data)
    for step in 1:5
        sleep(0.8)
        @info "features: step $step of 5"
    end
    return sum(data)
end

"A target that prints straight to stdout instead of logging."
function noisy(data)
    for i in 1:3
        sleep(1.2)
        println("noisy: plain println $i of 3")
    end
    return length(data)
end

"Checks on the first model that log while the second model samples."
function diagnostics(draws)
    for check in ("r-hat", "ess", "divergences")
        sleep(1.0)
        @info "diagnostics: $check ok"
    end
    return draws
end

reps() = collect(1:8)

"One bootstrap replicate per branch, so jobs start and finish during sampling."
function boot(data, reps)
    sleep(0.4 + 0.1 * reps)
    return sum(data) / reps
end

function report(refit, diagnostics, features, noisy, boot)
    @info "report" refit diagnostics features noisy n_boot = length(boot)
    return (; refit, diagnostics, features, noisy, boot = sum(boot))
end

function build_pipeline(sampler)
    return assemble_pipeline(
        target(:raw, load_raw),
        target(:data, raw -> clean(raw)),
        target(:draws, data -> sampler("model A")),
        target(:refit, draws -> sampler("model B (from A)")),
        target(:diagnostics, draws -> diagnostics(draws)),
        target(:features, data -> features(data)),
        target(:noisy, data -> noisy(data)),
        target(:reps, reps),
        target(:boot, (data, reps) -> boot(data, reps); pattern = :reps),
        target(
            :report,
            (refit, diagnostics, features, noisy, boot) -> report(
                refit,
                diagnostics,
                features,
                noisy,
                boot,
            ),
        ),
    )
end

function main(args)
    mode = isempty(args) ? "footer" : first(args)
    sampler = Dict(
        "footer" => sample_footer,
        "lines" => sample_footer,
        "term" => sample_term,
        "logging" => sample_logging,
    )[mode]
    display_mode = mode == "lines" ? :lines : :live
    pipeline = build_pipeline(sampler)
    mktempdir() do store_dir
        make_targets(
            pipeline;
            store = joinpath(store_dir, "_targets"),
            progress = display_mode,
            jobs = JOBS,
        )
    end
end

main(ARGS)
