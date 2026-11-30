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
