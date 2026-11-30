# Formal verification plan: Targets.jl × everystate

Nov 30, 2026 · @CA

## Summary

The main work is a Julia refactor: let tests choose the order in which jobs finish, workers die and interrupts land, then check the build with Supposition. TLA+ isn't kept as a second test suite. Use it as a throwaway design tool, plus one quick check now, through two specs you can run today, to see whether the current design has the bugs suspected below.

The plan is based on commit `5bc8f49` (26 Nov 2026). Today the order of events comes from Julia's scheduler and from timing. The existing property test, "builds respect dependencies, slots and failures at any jobs", draws random pipelines but only ever sees the orderings the runtime happens to produce. After the refactor, the order becomes an input Supposition draws and shrinks, and the real code runs under it, so nothing can drift.

Three behaviours from reading the code are worth confirming. None has been reproduced yet:

1. **Per-worker oversubscription.** `dispatch!` checks free slots across all workers, then `pick_worker` picks the worker with the most free slots without checking the job fits there.
2. **Jobs sent to a dead worker.** A crashed pid stays in `e.pids` with all its slots shown free, so `pick_worker` keeps choosing it.
3. **Record and object out of step.** An interrupt after a job writes its object but before its record is written can leave a record that `outdated_reason` still accepts. This needs a target whose value can change between rebuilds.

Order of work: run the two everystate specs (an afternoon), add a scripted executor that needs no changes to `src/`, then refactor slot accounting, worker loss and fault points, adding property tests as each lands.

## How TLA+ works, and when to use it here

TLA+ checks a design, not code: you describe the system as a state machine, and a model checker such as everystate visits every state it can reach. That makes it exhaustive for small instances. It also means the spec drifts from the code unless someone keeps it up to date.

A spec has four parts:

- **Variables** hold the state, e.g. each job's status and the slots in use on each worker.
- **`Init`** gives the starting states.
- **`Next`** lists every step the system may take, as named actions (`Dispatch`, `Finish(j)`, `Crash(w)`). Several actions can be enabled at once, and the spec doesn't say which happens next; the checker tries them all.
- **Properties.** Invariants must hold in every reachable state ("no worker runs more than its slots"). Temporal properties are about whole runs ("every build terminates").

You pick small constants in a `.cfg` file (2 workers, 3 jobs). The checker runs a breadth-first search from `Init` through every `Next` step, storing a hash of each state so it is visited only once. If an invariant fails, it prints the shortest sequence of steps leading to the failure. If none fails, the property holds for every ordering at that size. A state with no possible next step counts as a deadlock unless the spec allows it to stop there.

**Compared with Supposition.** Supposition varies inputs and runs your code. In a concurrent build, what matters is the order of events, which Julia's scheduler decides, not the test. Once the refactor below makes that order an input, Supposition covers the same ground on the real code. TLA+ keeps two advantages: it is exhaustive, and it is cheap before any code exists.

**Use TLA+ in this project for:**

- **Settling an open design question** before writing code: whether a job lost to a worker crash is requeued, whether capacity shrinks when a worker dies, or a lock so two builds can share a store. Write a spec of 50–100 lines, check the alternatives, implement the winner, cover it with Julia tests, and archive the spec. It never goes into CI.
- **A one-off check of the current design**, described below under "Quick everystate check now".

## Code where the order of events matters

Eight files decide what happens when jobs finish in a different order, a worker dies, or an interrupt lands between two writes. These are what the refactor makes controllable from tests.

| File | Functions | What a test needs to control | What controls it today |
| --- | --- | --- | --- |
| `src/scheduler.jl` | `ReadyQueue`, `finish!`, `push_ready!` | Order in which dependencies finish | Job timing |
| `src/dispatch.jl` | `run_jobs!`, `settle_ready!`, `plan_ready!`, `dispatch!`, `handle_result!`, `abandon!` | Completion order, failures, an interrupt at any step | Timing; `sleep` in tests |
| `src/executors.jl` | `TaskExecutor`, `DistributedExecutor`, `pick_worker`, `take_result!` | Which job finishes next; which worker gets a job | `Channel` order, `Threads.@spawn` |
| `ext/TargetsDistributedExt.jl` | `distributed_submit!` | A worker dying at any moment | Real processes; hard to stage |
| `src/jobs.jl` | `execute`, `attempt`, `persist_value` | A crash after the object is written but before commit | Nothing |
| `src/make.jl`, `src/branching.jl` | `commit!`, `record_failure!`, `commit_branch!`, `finish_branching!` | A crash between branch records and the parent record | Nothing |
| `src/store.jl` | `atomic_write`, `write_object`, `write_meta`, `find_object` | A crash between writing a new-format object and removing the old one | Nothing |
| `src/outdated.jl` | `outdated_reason`, `stored_value_hash` | What the next run decides after any of the above | Follows from the store state |

Slot accounting is currently kept twice: `run_jobs!` tracks `state.used` over all workers, and `DistributedExecutor` tracks `e.used` per worker. The two can disagree, which is how suspected bug 1 arises. The refactor merges them into one place.

## Code where the order doesn't matter

Most of the package, by line count, is deterministic. Given the same inputs it does the same thing, with no interleaving to explore. A TLA+ model of it would just re-describe the Julia code, and it would miss the real bugs, which live in details the model leaves out. Supposition property tests run the actual code, and the test suite already uses them (the `Properties` test module).

| Area | Files | Why TLA+ doesn't fit | Use instead |
| --- | --- | --- | --- |
| Code and value hashing | `hashing.jl`, `canonical.jl`, `codedeps.jl`, `source.jl` | Pure functions over parsed source and values; the bugs are in Julia-specific details | Properties: hashes ignore whitespace and comments, are stable across sessions, and change on any semantic edit |
| Declarations and DAG | `macros.jl`, `declarations.jl`, `static.jl`, `pipeline.jl`, `graph.jl` | Parsing and graph construction, no concurrency | Unit tests and fixtures; properties: the result is acyclic and every dependency resolves |
| Branching and seeds | `patterns.jl`, `replicate.jl`, `seeds.jl` | Combinatorics on element lists | Properties: branch ids stay stable when patterns are reordered or extended; seeds are the same under any `jobs` |
| Staleness rules | `cues.jl`, the decision order in `outdated.jl` | A decision table | Table-driven tests; the existing `outdated.jl` test items |
| Formats, files and URLs | `formats.jl`, `files.jl`, `urls.jl`, the Arrow, CSV and Parquet2 extensions | Serialization round trips | The existing round-trip and byte-stability tests |
| Quarto | `quarto.jl` | Static analysis of documents | Fixture documents |
| Interface | `display.jl`, `picker.jl`, `fuzzy.jl`, `list.jl`, `status.jl`, `api.jl`, `errors.jl` | Presentation | Unit tests |

Incremental-build correctness ("after any edits, the store matches a fresh build") is the core property of a build system. It still belongs on the Julia side: a differential property test exercises the real hashing, which a TLA+ model would have to abstract away. The staleness *decision* is out of scope, but what it decides after a crash is in scope, as part of the crash-consistency property.

## Refactor: make job handling controllable from tests

Five changes, smallest first. The first needs no changes to `src/`, because `tar_make(; executor)` already accepts any `Executor`. The others move decisions now made in the extension or spread across two places into the core, where a test can drive them. With the defaults, production behaviour is unchanged except for the fixes.

### R0. `ScriptedExecutor` (test module only)

It runs each job when it is submitted, in the calling task, and returns results in an order the test picks. A deadlock (the scheduler waiting with nothing running) becomes an exception instead of a hang.

```julia
@testmodule Schedules begin
    using Targets
    using Targets: Executor, Job, JobResult, execute_granted
    export ScriptedExecutor, Stuck, chooser

    "The scheduler waited for a result while nothing was running: a deadlock."
    struct Stuck <: Exception end

    mutable struct ScriptedExecutor <: Executor
        const slots::Int
        const choose::Function                 # n -> index in 1:n of the job that finishes next
        const interrupt_at::Int                # raise an interrupt on this take (0 = never)
        const done::Vector{Tuple{JobResult, Int}}
        takes::Int
        in_use::Int
        crashed::Bool                          # set by a fault point inside a job (R4)
    end
    ScriptedExecutor(slots, choose; interrupt_at = 0) =
        ScriptedExecutor(slots, choose, interrupt_at, Tuple{JobResult, Int}[], 0, 0, false)

    Targets.capacity(e::ScriptedExecutor) = e.slots

    function Targets.submit!(e::ScriptedExecutor, job::Job, slots::Int)
        before = e.in_use
        e.in_use += slots
        before == 0 || e.in_use <= e.slots ||
            error("scheduler overfilled its slots: $(e.in_use) > $(e.slots)")
        push!(e.done, (execute_granted(job, slots), slots))
        return nothing
    end

    function Targets.take_result!(e::ScriptedExecutor)
        isempty(e.done) && throw(Stuck())
        e.takes += 1
        if e.crashed || e.takes == e.interrupt_at
            e.crashed = false                  # interrupt once; abandon!'s takes then drain normally
            throw(InterruptException())
        end
        r, slots = popat!(e.done, e.choose(length(e.done)))
        e.in_use -= slots
        return r
    end

    "Replay `choices` drawn by Supposition, then always take the first job."
    chooser(choices) = (c = copy(choices); n -> isempty(c) ? 1 : mod1(popfirst!(c), n))
end
```

A drawn vector of integers shrinks well: Supposition shortens it and lowers its entries, so a failing schedule shrinks towards "first job first". The interrupt is raised once. `abandon!` then calls `take_result!` once per running job, and those calls drain `done` without committing anything, as a real Ctrl-C does.

### R1. One `SlotPool` owns slot accounting

Replace `state.used` in `run_jobs!`, and `used`/`assigned` in `DistributedExecutor`, with one object the scheduler task owns. The executor only moves jobs and results.

```julia
abstract type SlotPool end
# fits(pool, slots)::Bool             can a job needing `slots` start now?
# acquire!(pool, key, slots)::Int     reserve; returns the place (worker pid, or 0 = this process)
# release!(pool, key)                 give the job's slots back
# lose!(pool, place)::Vector{String}  a worker died: stop offering it; returns keys held there
# live(pool)::Bool                    is there anywhere left to run?

mutable struct SharedSlots <: SlotPool      # TaskExecutor: today's rule
    const capacity::Int
    const held::Dict{String, Int}
    used::Int
end
fits(p::SharedSlots, s) = p.used == 0 || p.used + s <= p.capacity

struct WorkerSlots <: SlotPool             # DistributedExecutor
    per_worker::Int
    used::Dict{Int, Int}                   # live workers only
    held::Dict{String, Tuple{Int, Int}}    # key => (pid, slots charged)
end
granted(p::WorkerSlots, s) = min(s, p.per_worker)
fits(p::WorkerSlots, s) = any(u -> p.per_worker - u >= granted(p, s), values(p.used))
```

`dispatch!` calls `fits`, then `acquire!`, then `submit!(executor, job, slots, place)`. The result path calls `release!`. `WorkerSlots` charges `granted` (what the worker really runs), picks only among live workers with room, and keeps today's "anything fits when nothing runs" rule implicitly: an idle live worker always has room for `min(s, per_worker)`. If `live(pool)` is false, `run_jobs!` fails the build with "no workers left" instead of waiting.

### R2. Worker loss decided in the core

Today `distributed_submit!` turns every error, including a dead worker, into an ordinary target failure. Instead, the extension reports `WorkerLost(pid)` when `remotecall_fetch` raises `ProcessExitedException`. `handle_result!` then calls `lose!(pool, pid)` and applies one policy: fail the job, or requeue it once at the head of `pending`. The policy lives in `src/`, so a scripted multi-worker executor can inject `WorkerLost` at any step without starting a process.

### R3. Scheduler step hook

```julia
"Called at each turn of the scheduler loop with a snapshot (tests only)."
const SCHEDULER_STEP = ScopedValue{Union{Nothing, Function}}(nothing)

# first line inside `while true` in run_jobs!:
hook = SCHEDULER_STEP[]
hook === nothing || hook((; running = state.running[], pending = length(state.pending),
                            ready = length(queue.ready), failed = failure[] !== nothing))
```

Tests count turns and fail past a bound (livelock, e.g. more than 10 × jobs + 10 turns). They also check snapshot invariants, such as "nothing running and nothing pending means nothing ready" at exit.

### R4. Fault points for crash consistency

```julia
"Names a point where a test may inject a crash (no-op unless a test sets FAULT)."
const FAULT = ScopedValue{Union{Nothing, Function}}(nothing)
fault_point(name::Symbol, key) = (f = FAULT[]; f === nothing || f(name, key); nothing)
```

| Point | Where | Runs in |
| --- | --- | --- |
| `:object_written` | `persist_value`, after `write_object` | Job |
| `:formats_pending` | `write_object`, between `atomic_write` and removing objects in other formats | Job |
| `:before_record` | `commit!` and `commit_branch!`, before `write_meta` | Scheduler |
| `:before_parent_record` | `finish_branching!`, before the parent's `write_meta` | Scheduler |

Job code can't raise an interrupt: `execute_granted` catches everything, including `InterruptException`. So at a job point, the test's `FAULT` function sets the executor's `crashed` flag and throws, which ends the job early. The next `take_result!` then raises the interrupt in the scheduler task. At a scheduler point it throws `InterruptException` directly. Either way, the store is left exactly as a real crash at that point would leave it.

## Property tests

Six properties, all in the existing `@testitem` and `Properties` style. Most reuse the reference `model(spec)` from "builds respect dependencies, slots and failures at any jobs", which already works out each target's expected outcome and value from the pipeline alone.

| Property | Draws | Fails when | Needs |
| --- | --- | --- | --- |
| **Schedules** | Pipeline, `jobs`, `keep_going`, a choice vector | Outcomes, values or summary differ from `model(spec)`; the executor reports overfilled slots; `Stuck` is raised (deadlock) | R0 |
| **No livelock** | Same | The scheduler takes more than 10 × jobs + 10 turns | R0, R3 |
| **Interrupts** | Same, plus `interrupt_at` | After the interrupt and one clean `tar_make`, any value differs from `model(spec)`, or an event shows a target committed after the interrupt | R0 |
| **Slot pool** | Random sequences of `acquire!`, `release!`, `lose!` on a `WorkerSlots` | A worker holds more than `per_worker`; a job is placed on a lost worker; `fits` is true but `acquire!` finds no room | R1 |
| **Worker loss** | Pipeline, workers, slots per worker, the step and worker that dies | Jobs failed by `WorkerLost` were not on that worker; with requeue on, outcomes differ from `model(spec)` | R1, R2 |
| **Crash consistency** | Pipeline with one nondeterministic target, `force`, a fault point and which occurrence fires | After one clean `tar_make`: a record's `value_hash` differs from `hash_file` of its object; a consumer's value differs from what its upstream's stored value gives; temporary files remain | R0, R4 |

**Schedules.** Extend the existing property instead of writing a new one. Draw `executor = Data.SampledFrom([:tasks, :scripted])` and `choices = Data.Vectors(Data.Integers(1, 8); max_size = 40)`, and pass `ScriptedExecutor(jobs, chooser(choices))` when scripted. The checks on outcomes, values and the summary stay as they are. Its `ran_well` slot check reads the `LOG` of entries and exits, which is trivially satisfied when jobs run at submission, so under the scripted executor the slot check is the executor's own error instead.

**Crash consistency.** A nondeterministic value is what exposes suspected bug 3. Targets seeds every target, so `rand` won't do; read the clock instead:

```julia
# A different value on every build, like a threaded floating-point reduction. The clock,
# not a global counter: code discovery may hash globals a target reaches, which would
# make the target outdated on every run and hide the bug.
noisy() = Int(time_ns() % 1_000_003)

function store_consistent(store, names)
    s = open_store(store)
    for n in names
        r = read_meta(s, n)
        path = find_object(s, n)
        (r === nothing || path === nothing) && continue
        r.value_hash == hash_file(path) || return false
    end
    return isempty(filter(contains(".tmp-"), readdir(joinpath(store, "objects"))))
end
```

The property: build once, then build again with the drawn `force` and the drawn fault firing (the build throws `InterruptException`), then build once cleanly. Finally require `store_consistent` and that each consumer equals its function applied to `tar_read` of its upstream. Before the fix in phase 4, this should fail with a shrunk example of the form: noisy target, `force = true`, fault `:object_written`.

**Exhaustive small schedules.** For pipelines of 3–4 targets, enumerate every schedule instead of sampling. This gives TLA+-style exhaustiveness on the real code:

```julia
"Call `f(choose)` once for every sequence of choices `choose(n)` can make."
function explore_schedules(f; limit = 50_000)
    todo = [Int[]]                         # choice prefixes not yet tried
    runs = 0
    while !isempty(todo) && runs < limit
        prefix = pop!(todo)
        taken = Int[]
        choose = function (n)
            k = length(taken) + 1
            if k > length(prefix)              # a new decision: try 1 now, queue 2:n
                foreach(i -> push!(todo, [taken; i]), 2:n)
                push!(taken, 1)
            else
                push!(taken, prefix[k])
            end
            return last(taken)
        end
        f(choose)
        runs += 1
    end
    return runs                            # == limit means not everything was explored
end
```

Use it with `f = choose -> check(tar_make(p; executor = ScriptedExecutor(2, choose), …))` on a fixed set of small pipelines: a diamond, a chain with one `slots = :all` target, two `:main` targets, and a branching target with 3 branches. This works because the scripted executor makes each run deterministic given its choices.

Run all of these with `julia -t 1` and `-t 4`, as `plan.md` already asks for concurrency tests.

## Quick everystate check now

Two specs are worth running today, one for each suspected bug class: `WorkerPool.tla` for slot accounting and worker loss, `StoreCommit.tla` for the commit protocol. Each has a `Fixed` switch, so the same spec also checks the proposed fix. Expect about an afternoon including setup. Nothing goes into CI; keep the files in a `spec/` folder or a gist.

**These specs have not been run yet.** I couldn't build everystate in my environment, so they are written to the TLC dialect but unchecked. If everystate reports a parse error, the message names the line, and it's likely an alignment slip in a `/\` list.

### Setup

```bash
npm install -g everystate        # or: cargo install everystate / brew install mattzcarey/tap/everystate
mkdir spec && cd spec            # save the files below here
```

### `WorkerPool.tla`

```tla
------------------------------ MODULE WorkerPool ------------------------------
(* Slot accounting of DistributedExecutor as dispatch! (src/dispatch.jl),    *)
(* pick_worker and take_result! (src/executors.jl) and distributed_submit!   *)
(* (ext/TargetsDistributedExt.jl) do it at commit 5bc8f49. Jobs wait in      *)
(* queue order with no dependencies: those don't affect slot accounting.     *)
(* Fixed = TRUE switches to the design proposed in R1 and R2.                *)
EXTENDS Naturals, Sequences

CONSTANTS NWorkers,    \* worker processes
          SPW,         \* slots_per_worker
          Need,        \* each job's `slots` option, in queue order
          MaxCrashes,  \* workers that may die during the build
          Fixed        \* FALSE: today's code; TRUE: the proposed fix

Workers    == 1..NWorkers
Jobs       == 1..Len(Need)
Capacity   == NWorkers * SPW                   \* capacity(::DistributedExecutor)
Min(a, b)  == IF a < b THEN a ELSE b
Slots(j)   == Min(Need[j], Capacity)           \* job_slots(t, jobs)
Granted(s) == Min(s, SPW)                      \* what the worker really runs
Charge(s)  == IF Fixed THEN Granted(s) ELSE s  \* what e.used is charged

VARIABLES
    nextJob,     \* the head of the pending queue
    status,      \* job -> "pending" | "running" | "done" | "failed"
    on,          \* job -> worker it was sent to (0 = not yet)
    used,        \* state.used in run_jobs!: slots in use over all workers
    eused,       \* e.used: slots charged to each worker
    load,        \* slots really running on each worker
    alive,       \* worker -> BOOLEAN
    crashes,     \* workers lost so far
    lost,        \* jobs running on a worker at the moment it died
    crashFailed, \* jobs whose result was an error because their worker was dead
    deadPicks    \* jobs sent to a worker that was already dead

vars == <<nextJob, status, on, used, eused, load, alive, crashes, lost,
          crashFailed, deadPicks>>

Init ==
    /\ nextJob = 1
    /\ status = [j \in Jobs |-> "pending"]
    /\ on = [j \in Jobs |-> 0]
    /\ used = 0
    /\ eused = [w \in Workers |-> 0]
    /\ load = [w \in Workers |-> 0]
    /\ alive = [w \in Workers |-> TRUE]
    /\ crashes = 0
    /\ lost = {}
    /\ crashFailed = {}
    /\ deadPicks = 0

Free(w) == SPW - eused[w]
\* argmax over pids: the first (lowest) worker with the most free slots
Best(S) == CHOOSE w \in S : \A v \in S : Free(w) > Free(v) \/ (Free(w) = Free(v) /\ w <= v)
Fit(s)  == {w \in Workers : alive[w] /\ Free(w) >= Granted(s)}

CanStart(s) == IF Fixed THEN Fit(s) # {}
                        ELSE used = 0 \/ used + s <= Capacity
Pick(s)     == IF Fixed THEN Best(Fit(s)) ELSE Best(Workers)

\* dispatch! + submit!: only the head of the queue may start
Dispatch ==
    /\ nextJob <= Len(Need)
    /\ CanStart(Slots(nextJob))
    /\ LET j == nextJob
           s == Slots(j)
           w == Pick(s)
       IN /\ status'    = [status EXCEPT ![j] = "running"]
          /\ on'        = [on EXCEPT ![j] = w]
          /\ used'      = used + s
          /\ eused'     = [eused EXCEPT ![w] = @ + Charge(s)]
          /\ load'      = [load EXCEPT ![w] = @ + Granted(s)]
          /\ deadPicks' = IF alive[w] THEN deadPicks ELSE deadPicks + 1
    /\ nextJob' = nextJob + 1
    /\ UNCHANGED <<alive, crashes, lost, crashFailed>>

\* take_result!: a result arrives; from a dead worker it can only be an error
Finish(j) ==
    /\ status[j] = "running"
    /\ LET w == on[j]
           s == Slots(j)
       IN /\ \E ok \in BOOLEAN :
                /\ alive[w] \/ ~ok
                /\ status' = [status EXCEPT ![j] = IF ok THEN "done" ELSE "failed"]
          /\ crashFailed' = IF alive[w] THEN crashFailed ELSE crashFailed \cup {j}
          /\ used'  = used - s
          /\ eused' = [eused EXCEPT ![w] = @ - Charge(s)]
          /\ load'  = [load EXCEPT ![w] = @ - Granted(s)]
    /\ UNCHANGED <<nextJob, on, alive, crashes, lost, deadPicks>>

Crash(w) ==
    /\ alive[w]
    /\ crashes < MaxCrashes
    /\ alive'   = [alive EXCEPT ![w] = FALSE]
    /\ crashes' = crashes + 1
    /\ lost'    = lost \cup {j \in Jobs : status[j] = "running" /\ on[j] = w}
    /\ UNCHANGED <<nextJob, status, on, used, eused, load, crashFailed, deadPicks>>

\* Proposed fix only: with no live workers left, the rest of the build fails
NoWorkersLeft ==
    /\ Fixed
    /\ nextJob <= Len(Need)
    /\ \A w \in Workers : ~alive[w]
    /\ status'  = [j \in Jobs |-> IF status[j] = "pending" THEN "failed" ELSE status[j]]
    /\ nextJob' = Len(Need) + 1
    /\ UNCHANGED <<on, used, eused, load, alive, crashes, lost, crashFailed, deadPicks>>

Finished == \A j \in Jobs : status[j] \in {"done", "failed"}
Done     == Finished /\ UNCHANGED vars       \* stopping here is not a deadlock

Next == \/ Dispatch
        \/ \E j \in Jobs : Finish(j)
        \/ \E w \in Workers : Crash(w)
        \/ NoWorkersLeft
        \/ Done

Spec == Init /\ [][Next]_vars

PerWorkerLoad         == \A w \in Workers : load[w] <= SPW
NoDeadDispatch        == deadPicks = 0
CrashFailsOnlyItsJobs == crashFailed \subseteq lost
===============================================================================
```

`MCWorkerPool.tla` supplies the job list, since a `.cfg` file can't hold a sequence:

```tla
---------------------------- MODULE MCWorkerPool ----------------------------
EXTENDS WorkerPool
MCNeed == <<1, 1, 2>>
=============================================================================
```

Two configs to write out in full. `slots_fixed.cfg` and `crash_fixed.cfg` are copies of these with `Fixed = TRUE`.

```text
\* slots_today.cfg
CONSTANTS
    NWorkers = 2
    SPW = 2
    Need <- MCNeed
    MaxCrashes = 0
    Fixed = FALSE
SPECIFICATION Spec
INVARIANT PerWorkerLoad
```

```text
\* crash_today.cfg
CONSTANTS
    NWorkers = 2
    SPW = 1
    Need <- MCNeed
    MaxCrashes = 1
    Fixed = FALSE
SPECIFICATION Spec
INVARIANTS
    NoDeadDispatch
    CrashFailsOnlyItsJobs
```

If your everystate version rejects `Need <- MCNeed`, define `Need == <<1, 1, 2>>` in `WorkerPool.tla` instead and drop `Need` from `CONSTANTS`.

### `StoreCommit.tla`

```tla
----------------------------- MODULE StoreCommit -----------------------------
(* The commit protocol for a target U and its consumer D, as persist_value  *)
(* (src/jobs.jl), commit! (src/make.jl), abandon! (src/dispatch.jl) and     *)
(* outdated_reason (src/outdated.jl) behave at commit 5bc8f49: the job      *)
(* writes the object, the scheduler then writes the record (the commit      *)
(* marker), and after an interrupt nothing more is committed. Values are    *)
(* numbered versions. Failed targets are left out: the :errored cue already *)
(* rebuilds them. Fixed = TRUE adds the phase 4 check that a record only    *)
(* counts if it matches the object on disk.                                  *)
EXTENDS Naturals

CONSTANTS MaxRuns,     \* tar_make calls to explore
          MaxEdits,    \* edits to U's code
          MaxDeletes,  \* times U's object file is deleted by hand
          AllowForce,  \* whether a run may use force = true
          NonDet,      \* whether rebuilding U can give a different value
          Fixed        \* FALSE: today's code; TRUE: the proposed fix

NoRecord == [has |-> FALSE, val |-> 0, code |-> 0, dep |-> 0]

VARIABLES
    code,     \* version of U's code
    objU,     \* U's object on disk: a value version (0 = no file)
    objD,     \* D's object: the U value it was computed from (0 = no file)
    metaU,    \* U's record
    metaD,    \* D's record
    pc,       \* where the current tar_make is
    forced,   \* this run uses force = true
    uHash,    \* U's value hash as this run passes it to D
    clean,    \* the last run finished, and nothing touched the store since
    fresh,    \* last value version handed out (NonDet only)
    runs, edits, deletes

vars == <<code, objU, objD, metaU, metaD, pc, forced, uHash, clean, fresh,
          runs, edits, deletes>>

Init ==
    /\ code = 1 /\ objU = 0 /\ objD = 0
    /\ metaU = NoRecord /\ metaD = NoRecord
    /\ pc = "idle" /\ forced = FALSE /\ uHash = 0 /\ clean = TRUE
    /\ fresh = 0 /\ runs = 0 /\ edits = 0 /\ deletes = 0

\* outdated_reason finds nothing to rebuild
CurrentU == /\ metaU.has /\ objU # 0 /\ metaU.code = code
            /\ Fixed => metaU.val = objU
CurrentD == /\ metaD.has /\ objD # 0 /\ metaD.dep = uHash
            /\ Fixed => metaD.val = objD

StartRun ==
    /\ pc = "idle" /\ runs < MaxRuns
    /\ \E f \in (IF AllowForce THEN BOOLEAN ELSE {FALSE}) : forced' = f
    /\ pc' = "planU" /\ runs' = runs + 1 /\ clean' = FALSE
    /\ UNCHANGED <<code, objU, objD, metaU, metaD, uHash, fresh, edits, deletes>>

PlanU ==
    /\ pc = "planU"
    /\ IF forced \/ ~CurrentU
         THEN pc' = "buildU" /\ uHash' = uHash
         ELSE pc' = "planD" /\ uHash' = metaU.val     \* stored_value_hash
    /\ UNCHANGED <<code, objU, objD, metaU, metaD, forced, clean, fresh,
                   runs, edits, deletes>>

BuildU ==                    \* execute + persist_value: the job writes the object
    /\ pc = "buildU"
    /\ fresh' = IF NonDet THEN fresh + 1 ELSE fresh
    /\ objU'  = IF NonDet THEN fresh + 1 ELSE code
    /\ pc' = "writtenU"
    /\ UNCHANGED <<code, objD, metaU, metaD, forced, uHash, clean, runs,
                   edits, deletes>>

CommitU ==                   \* commit!: write_meta, the commit marker
    /\ pc = "writtenU"
    /\ metaU' = [has |-> TRUE, val |-> objU, code |-> code, dep |-> 0]
    /\ uHash' = objU
    /\ pc' = "planD"
    /\ UNCHANGED <<code, objU, objD, metaD, forced, clean, fresh, runs,
                   edits, deletes>>

PlanD ==
    /\ pc = "planD"
    /\ IF forced \/ ~CurrentD
         THEN pc' = "buildD" /\ clean' = clean
         ELSE pc' = "idle" /\ clean' = TRUE
    /\ UNCHANGED <<code, objU, objD, metaU, metaD, forced, uHash, fresh,
                   runs, edits, deletes>>

BuildD ==                    \* D gets U's value, in memory or from U's object
    /\ pc = "buildD"
    /\ objD' = objU
    /\ pc' = "writtenD"
    /\ UNCHANGED <<code, objU, metaU, metaD, forced, uHash, clean, fresh,
                   runs, edits, deletes>>

CommitD ==
    /\ pc = "writtenD"
    /\ metaD' = [has |-> TRUE, val |-> objD, code |-> 0, dep |-> uHash]
    /\ pc' = "idle" /\ clean' = TRUE
    /\ UNCHANGED <<code, objU, objD, metaU, forced, uHash, fresh, runs,
                   edits, deletes>>

Interrupt ==                 \* abandon!: objects already written stay, nothing commits
    /\ pc # "idle"
    /\ pc' = "idle" /\ clean' = FALSE
    /\ UNCHANGED <<code, objU, objD, metaU, metaD, forced, uHash, fresh,
                   runs, edits, deletes>>

Edit ==
    /\ pc = "idle" /\ edits < MaxEdits
    /\ code' = code + 1 /\ edits' = edits + 1 /\ clean' = FALSE
    /\ UNCHANGED <<objU, objD, metaU, metaD, pc, forced, uHash, fresh, runs, deletes>>

DeleteObject ==              \* rm of U's object file (tar_delete also drops the record)
    /\ pc = "idle" /\ objU # 0 /\ deletes < MaxDeletes
    /\ objU' = 0 /\ deletes' = deletes + 1 /\ clean' = FALSE
    /\ UNCHANGED <<code, objD, metaU, metaD, pc, forced, uHash, fresh, runs, edits>>

Done == pc = "idle" /\ runs = MaxRuns /\ UNCHANGED vars

Next == \/ StartRun \/ PlanU \/ BuildU \/ CommitU \/ PlanD \/ BuildD \/ CommitD
        \/ Interrupt \/ Edit \/ DeleteObject \/ Done

Spec == Init /\ [][Next]_vars

\* After a run that finished, with nothing touching the store since: U's record
\* describes U's object, and D was computed from the U value on disk.
StoreConsistent ==
    (pc = "idle" /\ clean) =>
        /\ metaU.has => metaU.val = objU
        /\ objD # 0 => objD = objU
===============================================================================
```

One config in full. `store_det.cfg` is the same with `NonDet = FALSE`, and `store_fixed.cfg` the same with `Fixed = TRUE`.

```text
\* store_nondet.cfg
CONSTANTS
    MaxRuns = 3
    MaxEdits = 1
    MaxDeletes = 1
    AllowForce = TRUE
    NonDet = TRUE
    Fixed = FALSE
SPECIFICATION Spec
INVARIANT StoreConsistent
```

### Run and read the results

```bash
for c in slots_today slots_fixed crash_today crash_fixed; do
  everystate -config $c.cfg MCWorkerPool.tla; echo "$c exit $?"
done
for c in store_det store_nondet store_fixed; do
  everystate -config $c.cfg StoreCommit.tla; echo "$c exit $?"
done
```

| Config | Expected | Shortest trace if it fails | If the result differs |
| --- | --- | --- | --- |
| `slots_today` | `PerWorkerLoad` fails | Dispatch a → w1, b → w2, c (2 slots) → w1: load 3 on a 2-slot worker | My reading of `pick_worker` is wrong; no bug |
| `slots_fixed` | Passes | — | The trace shows what R1 still misses |
| `crash_today` | `NoDeadDispatch` fails | Crash w1, then dispatch a → w1 | Dead workers aren't preferred; check the crash-only-its-jobs result instead |
| `crash_fixed` | Passes | — | The trace shows what R2 still misses |
| `store_det` | Passes | — | A real bug that needs no nondeterminism: take the trace seriously |
| `store_nondet` | `StoreConsistent` fails | Run 1 builds U = 1 and D; run 2 is forced, writes U = 2, then is interrupted; run 3 finds U's old record current, so tar\_read(U) = 2 but D was built from 1 | My reading of `outdated_reason` is wrong; no bug |
| `store_fixed` | Passes | — | The trace shows what the object signature check misses |

The model checker exits non-zero when a property fails and prints the trace as a numbered list of states. Read only the variables that change from one state to the next.

### Confirming a failure in Julia

Each expected failure has a short Julia reproduction, so you don't need to trust the spec. Two need no refactor:

- **Store.** Build a pipeline with `U = noisy()` and `D = U + 1`. Then `write_object(open_store(store), :U, 999)`, which leaves the store as an interrupt after U's object write would. Run `tar_make` again. If U and D are reported up to date while `tar_read(:U) == 999` and `tar_read(:D) != 1000`, bug 3 is confirmed.
- **Dead worker.** `addprocs(2)`, `DistributedExecutor(pids)`, `keep_going = true`, one target `() -> exit()` and six independent short targets. Count failures whose message mentions `ProcessExitedException`: more than one confirms bug 2.

The slots trace needs two workers holding jobs at the same time, so reproduce it with targets that block on a file in the shared store directory until all three have started, and log `(myid(), tar_slots())` on entry.

## Implementation phases

Six phases, each one mergeable on its own. Each fix starts with a failing test. The sizes are rough.

1. **Quick everystate check (half a day to a day).** Run the seven configs above. For each expected failure, run its Julia reproduction. Open an issue per confirmed bug, with the trace attached.
2. **Scripted schedules (1–2 days).** Add the `Schedules` test module (R0) and the step hook (R3; about 10 lines in `run_jobs!`). Extend the existing schedule property with the scripted executor, and add the no-livelock and interrupt properties. No behaviour changes in `src/`.
3. **Slot pool (about 2 days).** Introduce `SlotPool`, `SharedSlots` and `WorkerSlots` (R1), and route `dispatch!` and the result path through them. Remove `state.used`, `e.used` and `e.assigned`. Add the slot-pool property. This fixes bug 1.
4. **Worker loss (1–2 days).** Add `WorkerLost` and the core policy (R2), and decide between failing and requeuing once. If that choice isn't obvious, extend `WorkerPool.tla` with a `Requeue` constant and compare the two before coding it, which is the design-tool use of TLA+. Add the worker-loss property. This fixes bug 2.
5. **Crash consistency (2–3 days).**
   - Add the fault points (R4) and the crash-consistency property. It should fail first.
   - Add an `object_signature` field to `Record` (size and mtime of the object file, as `file_signatures` already records for file targets). `outdated_reason` returns a new reason, `:object_changed`, when it differs. An empty signature on an old record means "accept", so existing stores don't rebuild, and `Record(d)` already ignores missing fields, so no store-format bump is needed.
   - Make `find_object` prefer the file whose extension matches the recorded format, which covers the moment in `write_object` when two object files exist.
   - This fixes bug 3. The alternative, hashing the object on every check, is exact but makes every no-op run read every object.
6. **Exhaustive small schedules (half a day).** Add `explore_schedules` with the four fixed pipelines as one test item, with a `limit` that keeps it under a minute. Run the concurrency test items under `julia -t 1` and `-t 4` in CI.

After phase 6, update the parallel-builds guide to state the guarantees the tests now check, e.g. "an interrupted build never leaves a record that disagrees with its object" and "a lost worker fails only the jobs that were on it".

## Risks and open questions

The main risk now is a scripted executor that doesn't behave like the real ones, so tests pass on schedules production never produces, or miss ones it does. Keep the real `TaskExecutor` in the schedule property alongside the scripted one, and keep the existing Distributed test item.

| Risk | Effect | Mitigation |
| --- | --- | --- |
| Scripted executor differs from real ones | It runs jobs at submission, in the calling task, so races inside job code aren't exercised | Keep `TaskExecutor` runs in the same property; `check_mutation` covers shared inputs |
| Fault hooks left in production | A `ScopedValue` read on each commit | Negligible next to file I/O; default `nothing` |
| Specs unchecked | The quick-check specs may need small syntax fixes | Parse errors name the line; the Julia reproductions don't depend on the specs |
| Shared filesystems | Tests use local temp dirs, where rename is atomic and visible at once; NFS or Lustre scratch may not be | If Slurm builds matter, add a visibility delay to `StoreCommit.tla` as a one-off design check |

**Decisions to make:**

- [ ] Fail or requeue a job lost to a worker crash. Today `retries` runs inside `execute` on the worker, so a crash is never retried.
- [ ] Whether capacity shrinks when a worker dies (`jobs` is fixed when `run_jobs!` starts). With `WorkerSlots`, it shrinks automatically.
- [ ] Whether two `tar_make` processes may share one store. Nothing prevents it today. If yes, add a lock file, and settle its stale-lock rule with a short TLA+ spec first.
- [ ] Whether `tar_slots()` reports the slots a job was charged or the slots it was granted on its worker. Today a 3-slot job on a 2-slot worker is charged 3 and granted 2; R1 charges what is granted.
