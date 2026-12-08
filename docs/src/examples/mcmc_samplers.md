# MCMC samplers with MCMCProgress.jl

The script
[`examples/.test-progress-bar/script.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/.test-progress-bar/script.jl),
in its own project.

Many samplers draw their own progress bars. Samplers that report through
[MCMCProgress.jl](https://github.com/JuliaBayes/MCMCProgress.jl) let the caller choose how
progress is shown, by passing a *backend*. Given [`tar_mcmc_reporter`](@ref)`()` as the
backend, a run is drawn under the target that started it, in `tar_make`'s live footer, so
it does not fight with the footer or with the log of other targets.

This example checks how they get on. Its pipeline mixes two MCMC targets, which report
their runs through MCMCProgress.jl, with ordinary targets that run alongside them:

- `draws` samples "model A", and `refit` samples "model B". `refit` depends on `draws`, so
  the two runs are never drawn at once. Each run has two chains, a warm-up phase and a sampling
  phase, and a made-up acceptance rate per chain, shown as live diagnostics.
- `features` logs with `@info` while model A samples, and `diagnostics` logs while model B
  samples: their messages are printed above the footer.
- `noisy` prints straight to stdout instead of logging.
- `boot` is a branching target whose branches start and finish throughout, so the footer
  changes while the runs are drawn.

The script builds the pipeline into a temporary store, so every run builds everything and
nothing is kept.

## Set up

From `examples/.test-progress-bar/`:

```sh
julia --project=. -e 'using Pkg; Pkg.instantiate()'
```

On Julia 1.10, run `Pkg.develop(path = "../..")` before `Pkg.instantiate()`, as for the
[other examples](index.md#Setting-up).

## Run it

Run it in a terminal, since the live footer is drawn only there. Start Julia with an
interactive thread too (`-t 4,1`), so the footer keeps ticking while the targets keep the
default threads busy. The argument chooses how the runs are shown:

```sh
julia --project=. -t 4,1 script.jl footer    # tar_mcmc_reporter: each run under its target
julia --project=. -t 4,1 script.jl lines     # tar_mcmc_reporter, with Archer's footer off
julia --project=. -t 4,1 script.jl term      # MCMCProgress's TermBackend, for comparison
julia --project=. -t 4,1 script.jl logging   # MCMCProgress's ProgressLoggingBackend
```

With `footer`, a run is drawn under its target: the run's label, then a line per chain with
its phase, a bar, its position and an estimate of the time left in the phase, followed by
the chain's diagnostics:

```
⠹ draws (missing) 2.1s
    model A
    chain 1/2  Sampling  ━━━━━━━━━━━━────────  124/200   62%  ~1.2s left
      acceptance=0.81
    chain 2/2  Warmup    ━━━━━━━━━━━━━━━━━━──   90/100   90%  ~0.2s left
      acceptance=0.67
…
```

With `lines`, the build prints plain lines instead of a footer, and `tar_mcmc_reporter`
hands each run to another MCMCProgress backend: the one named by the `mcmc_reporter`
preference, here Term's. The same happens outside a terminal, on worker processes, and
outside a build:

```@eval
Main.example_source(".test-progress-bar/LocalPreferences.toml"; language = "toml")
```

`term` and `logging` use MCMCProgress's own backends throughout, to compare with how runs
are shown without Archer's help.

## The script

The samplers are fakes: each chain runs a warm-up and a sampling phase of fixed lengths,
sleeping at each step. They report through MCMCProgress's interface (`progress`,
`chain_at`, `open_phase!`, `advance!`, `close_phase!`), as a real sampler would, with the
backend as a keyword argument.

```@eval
Main.example_source(".test-progress-bar/script.jl")
```

## In your own pipeline

- Load MCMCProgress (`using MCMCProgress`) where the pipeline is declared, and pass
  `backend = tar_mcmc_reporter()` to a sampler that takes an MCMCProgress backend.
- Passing it as a keyword argument leaves it out of the target's hash, as MCMCProgress's own
  backends are, so adding it rebuilds nothing (see [Showing progress rebuilds
  nothing](../guide/builds.md#Showing-progress-rebuilds-nothing)).
- A run of one chain, as when each chain is its own target, goes on the target's own line,
  as in [MCMC chains with progress](mcmc_chains.md).
- `tar_mcmc_reporter(; footer = false)` always uses the fallback backend, and
  `tar_mcmc_reporter(; fallback = "none")` shows nothing outside the footer. Their defaults
  are the `mcmc_reporter_footer` and `mcmc_reporter` preferences.

[Progress of MCMC samplers](../guide/builds.md#Progress-of-MCMC-samplers) describes it in
full.
