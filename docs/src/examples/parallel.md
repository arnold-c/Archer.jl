# Parallel builds

Pipelines `parallel_macros` and `parallel_functions`, with helpers in
[`src/parallel.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/parallel.jl).

`squares` has 8 branches that each take half a second, so the time it takes shows how many
ran at once. `exclusive` and `on_main` show the options that decide how a target shares the
build with others, and `noise` that random results do not depend on how the build ran.

## The pipeline

```@eval
Main.example_forms("parallel")
```

```@eval
Main.example_source("src/parallel.jl")
```

`slow_square` sleeps rather than computes, so its branches overlap even without threads:
`jobs = 4` is about four times faster in a session started without `-t`. A target that keeps
a CPU busy only runs in parallel with Julia threads (see [Jobs and
threads](../guide/parallel.md#Jobs-and-threads)).

## Build it

Start Julia with threads (`julia --project=. -t 4`), then:

```julia
use_pipeline_globally!(:parallel_macros)
make_targets(jobs = 4)
```

| Call | Gives |
| --- | --- |
| `make_targets(jobs = 1, force = true)` | `squares` one branch at a time: about 4 s |
| `make_targets(jobs = 4, force = true)` | 4 branches at a time: about 1 s |
| `read_target(:exclusive)` | `4` after `jobs = 4`: `slots = :all` gave it every slot, so nothing ran alongside it |
| `read_target(:on_main)` | `"ran in the task that called make_targets"` |
| `read_target(:noise)` | the same 3 numbers whatever `jobs` |
| `make_targets(jobs = 4, force = true, check_mutation = true)` | also checks that no target modifies its arguments |

## On worker processes

```julia
using Distributed
addprocs(2; exeflags = "--project=$(Base.active_project())")
use_pipeline_globally!(:parallel_macros)
make_targets(executor = DistributedExecutor(workers()), force = true)
```

- Each worker loads the current pipeline's script itself, so make the pipeline current
  with `use_pipeline_globally!` before the build.
- `read_target(:exclusive)` is now `1`: a target runs on one worker, which has one slot by
  default. `slots = :all` still keeps the other worker idle while it runs.
- `on_main` still runs in your session, not on a worker.
- `noise` is the same again: seeds do not depend on where a target runs.
- After editing `src/`, start new workers (`rmprocs(workers())`, then `addprocs` again).
  Workers keep the code they loaded, and the build refuses to start when their code
  differs from your session's.

See [Worker processes](../guide/parallel.md#Worker-processes) for how the work is shared
out, and [Running on a Slurm cluster](../guide/slurm.md) for clusters.
