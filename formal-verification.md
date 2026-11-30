# Formal verification: Targets.jl × everystate

Nov 30, 2026 · @CA · implemented the same day; this document now describes what was built

## Status

Every phase has landed. The three suspected bugs were confirmed by everystate and in Julia, and are fixed, along with two more found on the way. One decision is still open (two builds sharing a store, under "Risks and open questions"), and the issues for the confirmed bugs are not filed yet.

| Command | What it runs | Expected |
| --- | --- | --- |
| `just tla [configs...]` | The everystate configs in `spec/` | Exit 12 (invariant violated) for `slots_today`, `crash_today` and `store_nondet`; 0 for the rest |
| `just repro [names...]` | One Julia script per bug in `spec/repro/` | Exit 0 for each ("not reproduced"); 1 means the bug is back |
| `just properties` | The test items tagged `:verification` | All pass |
| `just concurrency [threads]` | The test items tagged `:concurrency` or `:verification`, on `threads` threads (default 4) | All pass; CI runs them on 1 and 4 |

## Summary

The main work was a Julia refactor: let tests choose the order in which jobs finish, workers die and interrupts land, then check the build with Supposition. TLA+ isn't kept as a second test suite. It serves as a throwaway design tool, and served for one quick check of the design as it was, through two specs, to see whether it had the bugs suspected below.

The plan was based on commit `5bc8f49` (26 Nov 2026). The order of events came from Julia's scheduler and from timing. The existing property test, "builds respect dependencies, slots and failures at any jobs", drew random pipelines but only ever saw the orderings the runtime happened to produce. After the refactor, the order is an input Supposition draws and shrinks, and the real code runs under it, so nothing can drift.

Three behaviours from reading the code were worth confirming. All three reproduced, first as everystate traces, then in Julia, and are fixed:

1. **Per-worker oversubscription.** `dispatch!` checked free slots across all workers, then `pick_worker` picked the worker with the most free slots without checking the job fit there. Fixed by the slot pool (R1).
2. **Jobs sent to a dead worker.** A crashed pid stayed in `e.pids` with all its slots shown free, so `pick_worker` kept choosing it. Fixed by worker loss in the core (R2).
3. **Record and object out of step.** An interrupt after a job wrote its object but before its record was written left a record that `outdated_reason` still accepted, so a consumer could be up to date against a value no longer stored. Fixed by the object signature (phases 3–5 below).

Two more came up while working through the phases:

4. **Ctrl-C ignored in inline jobs.** A job run in the scheduler task (every job with `jobs = 1`, and `deployment = :main` jobs) turned an interrupt into a target failure, so with `keep_going = true`, or a target with `error = :continue` or `:null`, the build carried on. Inline jobs now rethrow the interrupt.
5. **Two object files after an interrupted format change.** `write_object` writes the new format before removing the old file; `find_object` took the first file by name, so `tar_read` could read the new file in the recorded old format. It now prefers the recorded format's file.

Order of work, as done: run the two everystate specs, reproduce each failure in Julia, add the slot pool, worker loss and fault points with a property test each, then the scripted-schedule properties and exhaustive small schedules.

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
- **A one-off check of an existing design**, as done below under "Quick everystate check".

## Code where the order of events matters

Eight files decide what happens when jobs finish in a different order, a worker dies, or an interrupt lands between two writes. The refactor made each controllable from tests.

| File | Functions | What a test needs to control | What controlled it at `5bc8f49` | What controls it in tests now |
| --- | --- | --- | --- | --- |
| `src/scheduler.jl` | `ReadyQueue`, `finish!`, `push_ready!` | Order in which dependencies finish | Job timing | `ScriptedExecutor`'s choices |
| `src/dispatch.jl` | `run_jobs!`, `settle_ready!`, `plan_ready!`, `dispatch!`, `handle_result!`, `abandon!` | Completion order, failures, an interrupt at any step | Timing; `sleep` in tests | Choices, `interrupt_at`; `SCHEDULER_STEP` watches |
| `src/executors.jl`, `src/slots.jl` | `TaskExecutor`, `DistributedExecutor`, `SlotPool`, `take_result!` | Which job finishes next; which worker gets a job | `Channel` order, `Threads.@spawn` | Choices; the pool is tested directly |
| `ext/TargetsDistributedExt.jl` | `distributed_submit!` | A worker dying at any moment | Real processes; hard to stage | `kill_at`, `victim`, `silent` (the core policy); `spec/repro/` (the extension) |
| `src/jobs.jl` | `execute`, `attempt`, `persist_value` | A crash after the object is written but before commit | Nothing | `:object_written` |
| `src/make.jl`, `src/branching.jl` | `commit!`, `record_failure!`, `commit_branch!`, `finish_branching!` | A crash between branch records and the parent record | Nothing | `:before_record`, `:before_parent_record` |
| `src/store.jl` | `atomic_write`, `write_object`, `write_meta`, `find_object` | A crash between writing a new-format object and removing the old one | Nothing | `:formats_pending` |
| `src/outdated.jl` | `outdated_reason`, `stored_value_hash` | What the next run decides after any of the above | Follows from the store state | Follows from the store state |

Slot accounting used to be kept twice: `run_jobs!` tracked `state.used` over all workers, and `DistributedExecutor` tracked `e.used` per worker. The two could disagree, which is how bug 1 arose. The refactor merged them into one place (R1).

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

## Refactor: job handling controllable from tests

Five changes, smallest first. R0 lives in a test module; the others moved decisions made in the extension, or spread across two places, into the core, where a test can drive them. With the defaults, production behaviour is unchanged except for the fixes.

### R0. `ScriptedExecutor` (`Schedules` test module, `src/testing.jl`)

It runs each job when it is submitted, in the calling task, and hands results back in an order the test picks (`choose(n)` returns an index into the `n` finished jobs). A deadlock (the scheduler waiting with nothing running) throws `Stuck` instead of hanging, and overfilling a place is an error. Its options:

- `per_worker`: slots, shared in this process (`workers = 0`, like `jobs = per_worker`) or on each of `workers` workers.
- `kill_at`, `victim`: at that take, the worker dies. Jobs still running on it come back as `WorkerLost` and are listed in `lost`. Jobs later sent to it are listed in `sent_to_dead`, unless the death is `silent`: then `lost_workers` doesn't report it, and a job sent there comes back as `WorkerLost` without having started.
- `interrupt_at`: that take raises an interrupt, as does the take after a fault point inside a job sets `crashed`. Results taken afterwards, as `abandon!` drains the running jobs, are listed in `drained`.

`chooser(choices)` replays a vector Supposition draws, then always takes the first job. Such a vector shrinks well: Supposition shortens it and lowers its entries, so a failing schedule shrinks towards "first job first". `explore_schedules(f)` enumerates every sequence of choices instead (see "Exhaustive small schedules").

### R1. One `SlotPool` owns slot accounting (`src/slots.jl`)

`state.used` in `run_jobs!`, and `used`/`assigned` in `DistributedExecutor`, are gone. The scheduler task owns one pool, `slot_pool(executor)`; the executor only moves jobs and results, and `submit!(executor, job, slots, place)` tells it where.

```julia
abstract type SlotPool end
# fits(pool, slots)::Bool           can a job needing `slots` start now?
# acquire!(pool, key, slots)        reserve; returns (; place, slots) (worker pid or 0; slots granted there)
# release!(pool, key)               give the job's slots back
# lose!(pool, place)                a worker died: stop offering it, and drop its slots
# live(pool)::Bool                  is there anywhere left to run?
```

`SharedSlots(capacity)` keeps the task executor's rule: a job fits when its slots are free, or when nothing runs. `WorkerSlots(pids, per_worker)` grants a job `min(slots, per_worker)` and places it on the live worker with the most free slots among those with room for that. It also counts the build's slots as a whole with a `SharedSlots`, so a `slots = :all` job still waits for every worker, then runs alone; an idle live worker always has room, so something can always start. A lost worker's slots leave the build (decided below). `dispatch!` calls `fits`, `acquire!` and `submit!`; the result path calls `release!`. If `live(pool)` is false with jobs pending, the build stops with `NoWorkersLeft`.

### R2. Worker loss decided in the core

The extension reports `WorkerLost(pid, started)` when `remotecall_fetch` raises `ProcessExitedException`. On a worker, each job first acknowledges its arrival through a `RemoteChannel`, so `started` says whether it got there. The core applies one policy:

- `lose!(pool, pid)`, so no further job goes there. `lost_workers(executor)` (the extension: workers no longer in `procs()`) is also checked before each dispatch, so a death Distributed has noticed is acted on before a job is lost to it.
- A job that had started fails ("worker N died while running this job"). Retrying it is not worth it: a job that kills its worker would kill the next one.
- A job that had not started is put back at the head of `pending` and runs on another worker. Each such loss also removes a worker, so this can't cycle.

### R3. Scheduler step hook (`src/dispatch.jl`)

`SCHEDULER_STEP`, a `ScopedValue` that tests set, is called with a snapshot `(; running, pending, ready, failed, finished)` at the start of each turn of the loop in `run_jobs!`, and once more (`finished = true`) when it ends. The schedule properties count turns and throw past 10 × jobs + 10, so a livelock fails instead of hanging, and require that the loop ends with nothing running and, unless it failed, nothing pending or ready.

### R4. Fault points for crash consistency (`src/store.jl`)

`fault_point(point, key)` calls the function in the `FAULT` scoped value, if a test set one; otherwise it costs one read.

| Point | Where | Runs in |
| --- | --- | --- |
| `:object_written` | `persist_value`, after `write_object` | Job |
| `:formats_pending` | `write_object`, between `atomic_write` and removing objects in other formats | Job |
| `:before_record` | `commit!` and `commit_branch!`, before `write_meta` | Scheduler |
| `:before_parent_record` | `finish_branching!`, before the parent's `write_meta` | Scheduler |

A spawned job can't raise an interrupt: `execute_granted` returns everything it throws as the job's result, so that the job always reports back. So at a job point, the test's `FAULT` function sets the scripted executor's `crashed` flag and throws, which ends the job early, and the next `take_result!` raises the interrupt in the scheduler task. At a scheduler point it throws `InterruptException` directly. Either way, the store is left exactly as a real crash at that point would leave it. (A job run inline, in the scheduler task, does rethrow an interrupt: that is bug 4's fix.)

## Property tests

Six properties in the `@testitem` and `Properties` style, tagged `:verification` (`just properties`), plus the exhaustive schedules. Each was checked by mutation: reverting its fix, or breaking the code it guards, makes it fail with a shrunk counterexample.

| Property | Test item (file) | Draws | Fails when |
| --- | --- | --- | --- |
| **Schedules** | "builds respect dependencies, slots and failures at any jobs" (`dispatch.jl`) | Pipeline, `jobs`, `keep_going`, `:tasks` or `:scripted`, a choice vector | Outcomes, values or summary differ from `model(spec)`; the scripted executor reports overfilled slots; `Stuck` (deadlock) |
| **No livelock** | Same item, through `SCHEDULER_STEP` | Same | More than 10 × jobs + 10 turns, or the loop ends with work left and no failure |
| **Interrupts** | Same item, second check | Pipeline, `jobs`, a choice vector, `interrupt_at` | A result taken after the interrupt is committed; after one clean `tar_make`, an outcome or value differs from `model(spec)` |
| **Slot pool** | "the slot pool never overfills a worker or uses a lost one" (`slots.jl`) | Sequences of `acquire!`, `release!`, `lose!` on a `WorkerSlots` | A worker holds more than `per_worker`; a job goes to a lost worker or is granted the wrong slots; a job is admitted beyond the live capacity while others run; with nothing running, something doesn't fit |
| **Worker loss** | "a lost worker fails only the jobs that were on it" (`dispatch.jl`) | Pipeline, workers, slots per worker, the take and worker that dies, whether silently | A job is sent to a known-dead worker; the failed jobs aren't exactly those running on it; the build stops while a worker is left; built values differ from the model |
| **Crash consistency** | "a build interrupted between object and record is repaired by the next" (`outdated.jl`) | Pipeline with noisy targets, optionally a noisy branching target, `force`, the formats of the two builds, a fault point and which occurrence fires | Right after the interrupt, a key with two object files doesn't read the one its record describes; after one clean `tar_make`, a record's `value_hash` differs from its object's hash, a key has two object files, a consumer disagrees with its upstream's stored value, or a temporary file remains; or some fault point never fired |
| **Exhaustive schedules** | "every schedule of a small pipeline builds the same store" (`dispatch.jl`) | — (enumerated) | Some schedule builds a different store than a one-job build |

**Schedules** extends the existing property rather than adding one. Its `ran_well` slot check reads the log of entries and exits, which is trivially satisfied when jobs run at submission, so under the scripted executor the slot check is the executor's own error instead.

**Crash consistency** needs a value that changes between builds, which is what exposed bug 3. Targets seeds every target, so `rand` won't do; the targets read the clock (`noisy() = Int(time_ns() % 1_000_003)`). Not a global counter: code discovery may hash globals a target reaches, which would make the target outdated on every run and hide the bug.

**Exhaustive small schedules.** `explore_schedules(f; limit)` calls `f(choose)` once for every sequence of choices, depth first, which gives TLA+-style exhaustiveness on the real code: the scripted executor makes each run deterministic given its choices. The test item explores four pipelines (a diamond, a `slots = :all` target between independent ones, two `:main` targets next to two spawned ones, three branches), each with two shared slots and with two 1-slot workers.

The scheduler's test items are tagged `:concurrency` or `:verification`. Setting `TARGETS_TEST_TAGS` (comma-separated tags) in `test/runtests.jl` runs only those, and the CI job "Concurrency tests" runs them under one thread and four; `just concurrency [threads]` does the same locally.

## Quick everystate check

Two specs, one for each suspected bug class: `WorkerPool.tla` for slot accounting and worker loss, `StoreCommit.tla` for the commit protocol. Each has a `Fixed` switch, so the same spec also checks the proposed fix. Nothing goes into CI. The files are in `spec/`, and are listed below as they are there.

The specs were run with everystate 0.4.4 on Nov 30, 2026, and parsed as written. Every config gave the expected result, with the shortest traces predicted below. They model the design at `5bc8f49` and its proposed fix, not today's code: the fix as built goes further in places (it requeues jobs that never reached a dead worker, and shrinks the build's capacity), which the specs don't model.

### Setup

```bash
npm install -g everystate        # or: cargo install everystate / brew install mattzcarey/tap/everystate
just tla                         # runs every config in spec/, from anywhere in the repo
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

Two configs in full. `slots_fixed.cfg` and `crash_fixed.cfg` are copies of these with `Fixed = TRUE`.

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

everystate 0.4.4 accepts `Need <- MCNeed`. If another version rejects it, define `Need == <<1, 1, 2>>` in `WorkerPool.tla` instead and drop `Need` from `CONSTANTS`.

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

`just tla` runs every config (or `just tla slots_today crash_fixed` the ones named) from `spec/`, against `MCWorkerPool.tla` or, for the `store_*` configs, `StoreCommit.tla`, and prints each exit code. The results on Nov 30, 2026 were exactly as expected:

| Config | Expected | Shortest trace if it fails | If the result differs |
| --- | --- | --- | --- |
| `slots_today` | `PerWorkerLoad` fails | Dispatch a → w1, b → w2, c (2 slots) → w1: load 3 on a 2-slot worker | My reading of `pick_worker` is wrong; no bug |
| `slots_fixed` | Passes | — | The trace shows what R1 still misses |
| `crash_today` | `NoDeadDispatch` fails | Crash w1, then dispatch a → w1 | Dead workers aren't preferred; check the crash-only-its-jobs result instead |
| `crash_fixed` | Passes | — | The trace shows what R2 still misses |
| `store_det` | Passes | — | A real bug that needs no nondeterminism: take the trace seriously |
| `store_nondet` | `StoreConsistent` fails | Run 1 builds U = 1 and D; run 2 is forced, writes U = 2, then is interrupted; run 3 finds U's old record current, so tar\_read(U) = 2 but D was built from 1 | My reading of `outdated_reason` is wrong; no bug |
| `store_fixed` | Passes | — | The trace shows what the object signature check misses |

The model checker exits 12 when an invariant fails and prints the trace as a numbered list of states. Read only the variables that change from one state to the next.

### Confirming a failure in Julia

Each expected failure has a short Julia reproduction in `spec/repro/`, so you don't need to trust the spec. `just repro` runs them (or `just repro slots` the ones named); each exits 1 while its bug reproduces and 0 once it doesn't, so it doubles as a regression check. All three reproduced before the fixes and none does now.

- **Store** (`store_commit.jl`). Builds `U = noisy()` and `D = U + 1`, then `write_object(open_store(store), :U, 999)`, which leaves the store as an interrupt after U's object write would, and builds again. Before the fix, U and D were reported up to date with `tar_read(:U) == 999` and `tar_read(:D)` from the earlier U.
- **Dead worker** (`dead_worker.jl`). Two workers, `keep_going = true`, one target `() -> exit()` and six independent targets. Before the fix, four of the six failed with `ProcessExitedException`; now only `crash` fails.
- **Slots** (`slots.jl`). Two workers with two slots each, and jobs of 1, 1 and 2 slots that wait at a gate until all three have started (or 10 s pass), returning `(myid(), tar_slots())`. Before the fix all three met, with the 2-slot job on a worker already running one; now the 2-slot job waits for a worker with room, so the run takes about 10 s.

Killing a worker makes Distributed print an `EOFError` trace from its message loop; it is harmless.

## Implementation phases

All done, each fix with a test that fails without it. The revisions, oldest first (titles, as change ids can change):

1. **Quick everystate check.** All seven configs gave the expected results; each failure reproduced in Julia. Revisions "spec: reproduce the three suspected bugs in Julia" and "spec: format the reproductions with fatou". *Left to do: open an issue per confirmed bug, with its trace attached.*
2. **Slot pool, worker loss, crash consistency (phases 3–5, first pass).** Revision "scheduler: fix worker slots, worker loss and stale object records": `SlotPool`, `SharedSlots` and `WorkerSlots` (R1) replace `state.used`, `e.used` and `e.assigned`; `WorkerLost` and the fail policy (R2); fault points `:object_written` and `:before_record` (R4); `object_signature` on `Record` and the `:object_changed` reason; the first `ScriptedExecutor` (R0); the slot-pool, worker-loss and crash-consistency properties. Fixes bugs 1–3.
   - `object_signature` holds size, modification time and inode: every write replaces the file, so a new inode shows a rewrite even within the clock's resolution. A changed signature alone doesn't mean `:object_changed` (copying a store changes it): the object's hash must also differ from the recorded value hash. An empty signature on an old record means "accept", and `Record(d)` ignores missing fields, so no store-format bump was needed. Hashing the object on every check instead would be exact, but would make every no-op run read every object.
3. **Inline interrupts (bug 4).** Revision "dispatch: let an interrupt in an inline job stop the build".
4. **Scripted schedules (phase 2).** Revision "dispatch: scripted schedules, livelock and interrupt properties": the step hook (R3), the scripted executor in the schedule property, and the no-livelock and interrupt properties. No behaviour change in `src/`.
5. **Jobs that never reached a dead worker.** Revision "dispatch: run a job elsewhere if its worker died before it started": `WorkerLost(pid, started)`, the acknowledgement on the worker, the requeue, and silent deaths in the scripted executor and the worker-loss property.
6. **Capacity after a worker dies.** Revision "slots: shrink the build's capacity when a worker is lost".
7. **Two object files (bug 5) and branching commits.** Revision "store: read the recorded object while two formats coexist": `find_object` prefers the recorded format's file, and the fault points `:formats_pending` and `:before_parent_record`. The crash-consistency property now also changes formats and has a branching target. The parent-record point found no bug: the next build rewrites the parent's record from its branches' records.
8. **Copied stores.** Revision "outdated: keep an object's new signature once its hash is verified": a build rewrites a record whose object has a new signature but the same contents, so a copied store is hashed once, not on every build.
9. **Exhaustive small schedules (phase 6).** Revision "tests: explore every schedule of small pipelines, on 1 and 4 threads": `explore_schedules`, the four pipelines, tags, and the CI job.
10. **Documentation.** This document, and the guarantees in the parallel-builds guide.

## Risks and open questions

The main risk now is a scripted executor that doesn't behave like the real ones, so tests pass on schedules production never produces, or miss ones it does. Keep the real `TaskExecutor` in the schedule property alongside the scripted one, and keep the existing Distributed test item.

| Risk | Effect | Mitigation |
| --- | --- | --- |
| Scripted executor differs from real ones | It runs jobs at submission, in the calling task, so races inside job code aren't exercised | Keep `TaskExecutor` runs in the same property; `check_mutation` covers shared inputs |
| Fault hooks left in production | A `ScopedValue` read on each commit | Negligible next to file I/O; default `nothing` |
| Specs drift | The specs model the design at `5bc8f49` and its first fix, not later changes (requeue, shrinking capacity) | They are design tools, not tests: extend one only to settle a new design question |
| Shared filesystems | Tests use local temp dirs, where rename is atomic and visible at once; NFS or Lustre scratch may not be | If Slurm builds matter, add a visibility delay to `StoreCommit.tla` as a one-off design check |

**Decisions:**

- [x] Fail or requeue a job lost to a worker crash. **Fail, if it had started; requeue, if it had not.** A job that kills its worker would kill the next one too, and `retries` runs inside `execute` on the worker, so a crash is never retried. A job that never reached its worker is safe to run elsewhere.
- [x] Whether capacity shrinks when a worker dies. **Yes.** Each worker's slots leave with it, and the build-wide count drops by `slots_per_worker`; a job needing more than what is left runs alone, as a job larger than the build always has.
- [ ] Whether two `tar_make` processes may share one store. Nothing prevents it. If yes, add a lock file, and settle its stale-lock rule with a short TLA+ spec first. **Still open.**
- [x] Whether `tar_slots()` reports the slots a job was charged or the slots it was granted on its worker. **Granted**, as it already did: a 3-slot job on 2-slot workers is charged 3 in the build-wide count and granted 2 on its worker, and `tar_slots()` returns 2.
