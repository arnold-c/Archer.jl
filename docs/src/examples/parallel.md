# Parallel builds

Pipelines `parallel_macros` and `parallel_functions`, with helpers in
[`src/parallel.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/parallel.jl).

`squares` has 8 branches of half a second each, so how long it takes shows how many ran at
once. Per-target options decide how a target shares the build's jobs: `exclusive` takes all
of them (`slots = :all`), and `on_main` runs in the task that called `tar_make`
(`deployment = :main`).

## The pipeline

```@eval
Main.example_forms("parallel")
```

```@eval
Main.example_source("src/parallel.jl")
```

## Build it

Start Julia with threads (`julia --project=. -t 4`), then:

```julia
tar_use_globally!(:parallel_macros)
tar_make(jobs = 4)
```

| Call | Gives |
| --- | --- |
| `tar_make(jobs = 1, force = true)` | 8 branches of `squares` one at a time: about 4 s |
| `tar_make(jobs = 4, force = true)` | 4 at a time: about 1 s |
| `tar_read(:exclusive)` | `4` after `jobs = 4`: `slots = :all` took every job, so nothing ran alongside it |
| `tar_read(:noise)` | the same numbers whatever `jobs`: seeds do not depend on the order |
| `tar_make(jobs = 4, force = true, check_mutation = true)` | also checks that no target modifies its arguments |

## On worker processes

Each worker loads the current pipeline's script, so choose the pipeline first:

```julia
using Distributed
addprocs(2; exeflags = "--project=$(Base.active_project())")
tar_use_globally!(:parallel_macros)
tar_make(executor = DistributedExecutor(workers()), force = true)
```

[Parallel and distributed builds](../guide/parallel.md) explains jobs, threads, slots and
workers, and [Running on a Slurm cluster](../guide/slurm.md) how to run on a cluster.
