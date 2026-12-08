# MCMC samplers with MCMCProgress.jl

The script
[`examples/.test-progress-bar/script.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/.test-progress-bar/script.jl),
in its own project.

Samplers that report through [MCMCProgress.jl](https://github.com/JuliaBayes/MCMCProgress.jl)
let the caller choose how progress is shown, by passing a *backend*. With
[`mcmc_progress_reporter`](@ref)`()` as the backend, a run is drawn under its target in
`make_targets`'s live footer instead of drawing bars of its own over it.

This example puts that under stress. Its pipeline mixes two MCMC targets with ordinary
targets that write to the terminal while the runs are drawn:

- `draws` samples "model A", and `refit` samples "model B". `refit` depends on `draws`, so
  the two runs are never drawn at once. Each run has two chains, a warm-up phase and a sampling
  phase, and a made-up acceptance rate per chain, shown as live diagnostics.
- `features` logs with `@info` while model A samples, and `diagnostics` logs while model B
  samples: their messages are printed above the footer.
- `noisy` prints straight to stdout instead of logging.
- `boot` is a branching target whose branches start and finish throughout, so the footer
  changes while the runs are drawn.

Unlike the other examples, this is a script rather than a pipeline directory: it builds an
`Archer.Pipeline` value and passes it to `make_targets` directly, with a temporary `store`, since an
`Archer.Pipeline` value would otherwise be built into the current pipeline's store. Every run
builds everything, and nothing is kept.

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
julia --project=. -t 4,1 script.jl footer    # mcmc_progress_reporter: each run under its target
julia --project=. -t 4,1 script.jl lines     # mcmc_progress_reporter, with Archer's footer off
julia --project=. -t 4,1 script.jl term      # MCMCProgress's TermBackend, for comparison
julia --project=. -t 4,1 script.jl logging   # MCMCProgress's ProgressLoggingBackend
```

Each mode, recorded:

:::tabs

== footer

```@raw html
<AsciinemaPlayer src="/casts/samplers-footer.cast" />
```

== lines

```@raw html
<AsciinemaPlayer src="/casts/samplers-lines.cast" />
```

== term

```@raw html
<AsciinemaPlayer src="/casts/samplers-term.cast" />
```

== logging

```@raw html
<AsciinemaPlayer src="/casts/samplers-logging.cast" />
```

:::

With `footer`, each run is drawn under its target, a line per chain with its phase and
diagnostics:

```
⠹ draws (missing) 2.1s
    model A
    chain 1/2  Sampling  ━━━━━━━━━━━━────────  124/200   62%  ~1.2s left
      acceptance=0.81
    chain 2/2  Warmup    ━━━━━━━━━━━━━━━━━━──   90/100   90%  ~0.2s left
      acceptance=0.67
…
```

With `lines`, there is no footer to draw in, so `mcmc_progress_reporter` hands each run to the
backend named by the `mcmc_reporter` preference. The project sets it to Term's:

```@eval
Main.example_source(".test-progress-bar/LocalPreferences.toml"; language = "toml")
```

`term` and `logging` use MCMCProgress's own backends throughout, to compare with how runs
are shown without Archer's help.

## The script

The samplers are fakes: each chain runs a warm-up and a sampling phase of fixed lengths,
sleeping at each step. They report through MCMCProgress's interface (`progress`,
`chain_at`, `open_phase!`, `advance!`, `close_phase!`), as a real sampler would, and take
the backend as an argument, so that one sampler serves every mode.

Unlike [MCMC chains with progress](mcmc_chains.md), each run's chains share one target and
run on threads that the sampler starts itself (`Threads.@spawn`). The build does not know
about those threads: in a real pipeline, give such a target `slots = 2` (one per chain), so
the build leaves room for them (see [Slots](../guide/parallel.md#Slots)).

```@eval
Main.example_source(".test-progress-bar/script.jl")
```

## In your own pipeline

Pass `backend = mcmc_progress_reporter()` to the sampler, with `using MCMCProgress` in the
pipeline's script or package. [Progress of MCMC
samplers](../guide/builds.md#Progress-of-MCMC-samplers) describes the options and
preferences.
