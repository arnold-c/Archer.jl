# MCMC chains with progress

Pipelines `progress_macros` and `progress_functions`, with helpers in
[`src/progress.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/progress.jl).

This example fits a model by MCMC, with each chain as its own target:

- The chains run in parallel, one job each, and each is stored on its own. Adding a chain
  builds only the new one.
- Each chain reports how far it has got with [`tar_reporter`](@ref), so `tar_make`'s live
  footer shows a bar per chain, and one for the whole set of chains.
- A target after them combines the chains' draws once the slowest one is done.

The sampler is a toy, made slow on purpose so that there is time to watch it. The layout
works the same with a real sampler (see [Your own sampler](#Your-own-sampler) below).

## The sampler

`run_chain` is a random-walk Metropolis sampler for the mean of normally distributed data
(unit variance, flat prior), starting from `chain`. Each iteration waits `delay` seconds,
standing in for an expensive likelihood. After each one it calls
`progress((; iteration, accepted_count))`, if given a `progress` callback:

```@eval
Main.example_source("src/progress.jl")
```

`mean_of` is from
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

## The pipeline

```@eval
Main.example_forms("progress")
```

- `iterations`, `burnin` and `data` are targets, so changing a setting rebuilds exactly what
  uses it.
- `@map(1:4)` (or `tar_map(1:4)`) declares one target per chain: `draws_1` to `draws_4`.
  Chain `k` starts at `k` and waits `4k` ms per iteration, so the chains take about 3, 5, 7
  and 9 s, and finish one after another.
- Each chain runs with its own seed, derived from its name (see [Random
  seeds](../guide/builds.md#Random-seeds)), so the chains differ from each other, and the
  same chain gives the same draws on every build, whatever the number of jobs.
- `posterior_mean` combines the chains after their burn-in. With macros, `draws` outside the
  `@map` is a `NamedTuple` of the four chains (`collect` makes it a vector); with functions,
  [`tar_combine`](@ref) passes them as arguments. `combine_chains` logs with `@info`, which
  is printed above the footer.
- `pauses` and `paused` only give the build more to do, so you can see jobs freed by the
  chains being taken up: each `paused` branch waits a different time.

## Build it

Run it in a terminal, since the live footer is drawn only there, and start Julia with
threads (`julia --project=. -t 4`):

```julia
tar_make(pipeline = :progress_macros, jobs = 3)
```

Below the log, `tar_make` keeps a footer of what is running. The map's chains are grouped
under one heading, with a bar for the whole map, then each chain with its own bar and its
acceptance rate, and a count of the targets done, running and queued:

```
⠼ draws · 3 running  ━━━━━━━━━━━━━━━─────  1/4 done   73%  ~6.9s left  4.8s
    draws_2 4.8s  ━━━━━━━━━━━━━━━━━━━━  496/500   99%  ~0.0s left  acceptance=0.536
    draws_3 4.8s  ━━━━━━━━━━━━━━──────  351/500   70%  ~2.0s left  acceptance=0.516
    draws_4 2.0s  ━━━━────────────────  112/500   22%  ~6.9s left  acceptance=0.545
5/10 targets done · 3 running · 4 queued · 4.8s
```

With 3 jobs, three chains start at once. Each leaves the heading as it finishes, with a
`✔ draws_1 2.82s` line in the log, and its job starts the next target: the fourth chain,
then the `paused` branches. `posterior_mean` runs once the slowest chain is done, and logs
its message above the footer. To run it all again:

```julia
tar_make(pipeline = :progress_macros, jobs = 3, force = true)
```

## Things to try

| Call or change | Gives |
| --- | --- |
| `tar_read(:posterior_mean; pipeline = :progress_macros)` | the estimate of the mean, near 1 |
| `tar_make(pipeline = :progress_macros, jobs = 3, force = true, progress = :lines)` | plain lines instead of the footer (as outside a terminal), with a line every tenth of each chain |
| remove `progress = tar_reporter(iterations)` | nothing rebuilds: code that only shows progress is not part of a target's hash |
| `@map(1:5)` (or `tar_map(1:5)`) | `draws_5` and `posterior_mean` only: the other chains are kept |
| change `burnin` to `200` | `burnin` and `posterior_mean`: the chains do not use it |
| change `iterations` to `1000` | `iterations`, every chain, then `posterior_mean` |
| `tar_make(pipeline = :progress_macros, names = [:draws])` | the template name selects every chain |
| `tar_progress(pipeline = :progress_macros)` | the latest run's status of every target and branch |
| `tar_poll(pipeline = :progress_macros)` | in another session while a build runs: a summary every few seconds |

## Your own sampler

To use this layout with your own model:

- **Report progress through a callback.** [`tar_reporter`](@ref)`(total)` takes a position,
  or a `NamedTuple` with `iteration` (or `position`), and optionally `accepted_count` (shown
  as the acceptance rate) and other fields (shown as `name=value`). For events of another
  shape, `tar_reporter(f, total)` maps each event with `f` first, e.g.
  `tar_reporter(e -> (iteration = e.step,), n)`. Recording an event allocates nothing, so
  it can be called on every iteration.
- **Samplers that report through MCMCProgress.jl** take
  [`tar_mcmc_reporter`](@ref)`()` as their backend instead: see [MCMC samplers with
  MCMCProgress.jl](mcmc_samplers.md).
- **Several chains in one target**, as when a sampler runs its chains on threads, are
  fine too. Add a `chain` field to the events to show a line per chain under the target,
  and give the target `slots` so that the build leaves room for its threads (see
  [Slots](../guide/parallel.md#Slots)). One target per chain, as here, lets the build
  schedule and store the chains separately.
- **Progress flags rebuild.** A plain value that switches a sampler's own progress display
  on or off, such as `progress = false`, is part of the hash. See [Showing progress
  rebuilds nothing](../guide/builds.md#Showing-progress-rebuilds-nothing).

[Progress of a target](../guide/builds.md#Progress-of-a-target) describes the footer and
`tar_reporter` in full.
