# MCMC chains with progress

Pipelines `progress_macros` and `progress_functions`, with helpers in
[`src/progress.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/progress.jl).

This example fits a model by MCMC with each chain as its own target, so the chains run in
parallel and are stored separately, and shows their progress in `make_targets`'s live footer.
The sampler is a toy, made slow on purpose so that there is time to watch it.

## The sampler

`run_chain` is a random-walk Metropolis sampler for the mean of normally distributed data
(unit variance, flat prior), starting from `chain`. Each iteration waits `delay` seconds,
standing in for an expensive likelihood. After each one it calls
`progress((; iteration, accepted_count))`, if given a `progress` callback. Those two field
names are the ones [`progress_reporter`](@ref) understands, so it can be passed as the callback
directly: `iteration` moves the bar, and `accepted_count` is shown as the acceptance rate.

```@eval
Main.example_source("src/progress.jl")
```

`mean_of` is from
[`src/branching.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/branching.jl).

## The pipeline

```@eval
Main.example_forms("progress")
```

- `iterations`, `burnin` and `data` are targets, so changing a setting rebuilds only what
  uses it: the chains do not use `burnin`, so a new burn-in reruns only `posterior_mean`.
- `@map_targets(1:4)` (or `map_targets(1:4)`) declares one target per chain, `draws_1` to `draws_4`.
  Each value is used twice: as the suffix of the chain's name, and as `chain` in its code,
  where it sets the starting point and the delay. Chain `k` waits `4k` ms per iteration, so
  the chains take about 3, 5, 7 and 9 s, and finish one after another.
- Each chain's random numbers come from a seed derived from its name, so the chains differ
  from each other, and each gives the same draws on every build, whatever the number of
  jobs. See [Adding chains](#Adding-chains) below for what that means when the map changes.
- `posterior_mean` waits for every chain, then drops each chain's burn-in and pools the
  rest. With macros, `draws` outside the `@map_targets` is a `NamedTuple` of the four chains, and
  `collect` makes it a vector; with functions, [`combine_targets`](@ref) passes the chains as
  separate arguments after `burnin`.
- `pauses` and `paused` only give the build more to do, so you can see the jobs that the
  chains free being taken up.

## Build it

Run it in a terminal, since the live footer is drawn only there, and start Julia with
threads (`julia --project=. -t 4`):

```julia
make_targets(pipeline = :progress_macros, jobs = 3)
```

Below the log, `make_targets` keeps a footer of what is running. The map's chains are grouped
under one heading, with a bar for the whole map, then each chain with its own bar and its
acceptance rate, and a count of the targets done, running and queued. The second recording
is the same build with `progress = :lines`, as outside a terminal:

:::tabs

== Live footer

```@raw html
<AsciinemaPlayer src="/casts/chains-footer.cast" />
```

== progress = :lines

```@raw html
<AsciinemaPlayer src="/casts/chains-lines.cast" />
```

:::

A moment of the live footer:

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
make_targets(pipeline = :progress_macros, jobs = 3, force = true)
```

## Things to try

| Call or change | Gives |
| --- | --- |
| `read_target(:posterior_mean; pipeline = :progress_macros)` | the estimate of the mean, near 1 |
| `make_targets(pipeline = :progress_macros, jobs = 3, force = true, progress = :lines)` | plain lines instead of the footer (as outside a terminal), with a line every tenth of each chain |
| remove `progress = progress_reporter(iterations)` | nothing rebuilds: code that only shows progress is not part of a target's hash |
| `@map_targets(1:5)` (or `map_targets(1:5)`) | `draws_5` and `posterior_mean` only: the other chains are kept (see [Adding chains](#Adding-chains)) |
| change `burnin` to `200` | `burnin` and `posterior_mean` |
| change `iterations` to `1000` | `iterations`, every chain, then `posterior_mean` |
| `make_targets(pipeline = :progress_macros, names = [:draws])` | the template name selects every chain |
| `poll_targets(pipeline = :progress_macros)` | in another session while a build runs: a summary every few seconds |

## Adding chains

Going from `@map_targets(1:4)` to `@map_targets(1:5)` runs only the new chain, `draws_5`, and then
`posterior_mean`. The four existing chains keep their stored draws, because nothing they
depend on has changed:

- **Their names.** A chain's suffix is its value, so `draws_1` is still `draws_1`.
- **Their seeds.** A chain's seed is derived from the pipeline's `seed` and the chain's name,
  not from its position or from how many chains there are.
- **Their code.** Each chain's code mentions only its own `chain`, not the list of chains.

So the existing chains are rerun by anything that changes one of these:

- **Renaming the chains**, such as `@map_targets((a = 1, b = 2, c = 3, d = 4))`: `draws_a` is a new
  target, with a new seed. So are chains named by position, which happens when the values
  are not symbols, strings, integers or tuples of those: inserting one at the front shifts
  the names of all the others (see [Static branching](../guide/pipelines.md#Static-branching)).
- **Passing the number of chains to each chain**, as in `run_chain(data, chain, nchains)`:
  the code of every chain changes when it does.
- **A new pipeline `seed`**, which changes every chain's seed.

To tie a chain's random numbers to its number alone, pin its seed with the target's `seed`
option, which may use the map's value:

::: code-group

```julia [Macros]
@map_targets(1:4) do chain
    @target draws = run_chain(
        data,
        chain;
        iterations,
        delay = 0.004 * chain,
        progress = progress_reporter(iterations),
    ) seed = 1000 + chain
end
```

```julia [Functions]
chains = map_targets(1:4) do chain
    target(
        :draws,
        (data, iterations) -> run_chain(
            data,
            chain;
            iterations,
            delay = 0.004 * chain,
            progress = progress_reporter(iterations),
        );
        seed = 1000 + chain,
    )
end
```

:::

- Pinning a seed changes it, so every chain reruns once, with new draws.
- From then on, chain 2's draws are the same whatever it is called and whatever the
  pipeline's `seed`. Renamed chains are still new targets, so they run, but they reproduce
  the draws they had before.
- Give every chain a different seed: two chains with the same seed and starting point give
  the same draws.

## Your own sampler

- **A different callback.** If your sampler's callback receives events of another shape,
  map them for `progress_reporter` with a function: `progress_reporter(e -> (iteration = e.step,), n)`.
  Samplers that report through MCMCProgress.jl take `backend = mcmc_progress_reporter()`
  instead: see [MCMC samplers with MCMCProgress.jl](mcmc_samplers.md).
- **One target per chain, or one for all?** One target per chain, as here, lets the build
  run the chains alongside other targets, store each on its own, and rerun only the chains
  that need it, after an interrupted build, say. A sampler that runs its chains on threads
  itself needs one target for all of them: give that target `slots` for the threads it
  uses (see [Slots](../guide/parallel.md#Slots)), and add a `chain` field to its progress
  events, so the footer shows a line per chain under the target.
- **Keep progress flags out of the code.** A plain `progress = false` passed to a sampler is
  part of the target's code, so changing it reruns the chains (see [Showing progress
  rebuilds nothing](../guide/builds.md#Showing-progress-rebuilds-nothing)).
