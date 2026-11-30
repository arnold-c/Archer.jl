------------------------------ MODULE WorkerPool ------------------------------
(* Slot accounting and worker loss in a build on a DistributedExecutor.     *)
(* Fixed = TRUE models src/ as it is now: the WorkerSlots pool             *)
(* (src/slots.jl), dispatch! and run_jobs! (src/dispatch.jl) and            *)
(* distributed_submit! (ext/TargetsDistributedExt.jl). Fixed = FALSE models  *)
(* commit 5bc8f49, where bugs 1 and 2 were found. Jobs wait in queue order  *)
(* with no dependencies: those don't affect slot accounting.                *)
(*                                                                           *)
(* A worker can die at any moment. The scheduler learns of it in two ways:  *)
(* Distributed notices (procs() drops the pid; lost_workers prunes it before *)
(* each dispatch), or a job's result comes back as WorkerLost. Until then a *)
(* job can still be sent to it: such a job never starts there (it is never  *)
(* acknowledged), and is queued again.                                       *)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS NWorkers,    \* worker processes
          SPW,         \* slots_per_worker
          Need,        \* each job's `slots` option, in queue order
          MaxCrashes,  \* workers that may die during the build
          Fixed        \* FALSE: commit 5bc8f49; TRUE: src/ as it is now

Workers    == 1..NWorkers
Jobs       == 1..Len(Need)
Capacity   == NWorkers * SPW                   \* capacity(executor), fixed at start
Min(a, b)  == IF a < b THEN a ELSE b
Slots(j)   == Min(Need[j], Capacity)           \* job_slots(t, jobs)
Granted(s) == Min(s, SPW)                      \* what the worker really runs
Charge(s)  == IF Fixed THEN Granted(s) ELSE s  \* what a worker is charged

VARIABLES
    queue,       \* pending jobs, in order; a requeued job goes to the head
    status,      \* job -> "pending" | "running" | "done" | "failed" | "dropped"
    on,          \* job -> worker it was last sent to (0 = never)
    started,     \* job -> it reached its worker (the acknowledgement)
    used,        \* the build's slots in use (job_slots of running jobs)
    charged,     \* worker -> slots the scheduler charges it
    load,        \* worker -> slots of the jobs really running there
    alive,       \* worker -> its process is up
    noticed,     \* worker -> Distributed has noticed it died
    inPool,      \* worker -> no WorkerLost result has come back from it
    crashes,     \* workers lost so far
    lost,        \* jobs that had started on a worker when it died
    crashFailed, \* jobs failed because their worker died
    deadPicks,   \* jobs sent to a worker whose death had been noticed
    stopped      \* the build stopped because no worker was left

vars == <<queue, status, on, started, used, charged, load, alive, noticed,
          inPool, crashes, lost, crashFailed, deadPicks, stopped>>

Init ==
    /\ queue = [i \in 1..Len(Need) |-> i]
    /\ status = [j \in Jobs |-> "pending"]
    /\ on = [j \in Jobs |-> 0]
    /\ started = [j \in Jobs |-> FALSE]
    /\ used = 0
    /\ charged = [w \in Workers |-> 0]
    /\ load = [w \in Workers |-> 0]
    /\ alive = [w \in Workers |-> TRUE]
    /\ noticed = [w \in Workers |-> FALSE]
    /\ inPool = [w \in Workers |-> TRUE]
    /\ crashes = 0
    /\ lost = {}
    /\ crashFailed = {}
    /\ deadPicks = 0
    /\ stopped = FALSE

\* The pool's workers once dispatch! has pruned lost_workers (Fixed only)
Pool    == {w \in Workers : inPool[w] /\ ~noticed[w]}
\* The build's slots: a lost worker's leave with it (Fixed only)
LiveCap == IF Fixed THEN Cardinality(Pool) * SPW ELSE Capacity
Free(w) == SPW - charged[w]
\* argmax over pids: the first (lowest) worker with the most free slots
Best(S) == CHOOSE w \in S : \A v \in S : Free(w) > Free(v) \/ (Free(w) = Free(v) /\ w <= v)
Room(s) == {w \in Pool : Free(w) >= Granted(s)}

\* a job fits when the build has its slots free, or nothing runs; and, now,
\* when some worker in the pool has room for what it is granted
CanStart(s) == /\ used = 0 \/ used + s <= LiveCap
               /\ Fixed => Room(s) # {}
Pick(s)     == IF Fixed THEN Best(Room(s)) ELSE Best(Workers)

\* dispatch! + submit!: only the head of the queue may start
Dispatch ==
    /\ ~stopped
    /\ queue # <<>>
    /\ CanStart(Slots(Head(queue)))
    /\ LET j == Head(queue)
           s == Slots(j)
           w == Pick(s)
       IN /\ status'    = [status EXCEPT ![j] = "running"]
          /\ on'        = [on EXCEPT ![j] = w]
          /\ started'   = [started EXCEPT ![j] = alive[w]]
          /\ used'      = used + s
          /\ charged'   = [charged EXCEPT ![w] = @ + Charge(s)]
          /\ load'      = IF alive[w] THEN [load EXCEPT ![w] = @ + Granted(s)] ELSE load
          /\ deadPicks' = IF noticed[w] THEN deadPicks + 1 ELSE deadPicks
    /\ queue' = Tail(queue)
    /\ UNCHANGED <<alive, noticed, inPool, crashes, lost, crashFailed, stopped>>

\* take_result!: a result arrives. From a dead worker it is an error; now it
\* also removes the worker from the pool, and a job that never started there
\* is queued again (or dropped, if the build has stopped).
Finish(j) ==
    /\ status[j] = "running"
    /\ LET w       == on[j]
           s       == Slots(j)
           crashed == ~alive[w]
           requeue == Fixed /\ ~started[j]
       IN /\ \E ok \in BOOLEAN :
                /\ crashed => ~ok
                /\ status' = [status EXCEPT ![j] =
                       IF requeue THEN (IF stopped THEN "dropped" ELSE "pending")
                       ELSE IF ok THEN "done" ELSE "failed"]
          /\ queue'       = IF requeue /\ ~stopped THEN <<j>> \o queue ELSE queue
          /\ crashFailed' = IF crashed /\ ~requeue THEN crashFailed \cup {j} ELSE crashFailed
          /\ used'        = used - s
          /\ charged'     = [charged EXCEPT ![w] = @ - Charge(s)]
          /\ load'        = IF started[j] THEN [load EXCEPT ![w] = @ - Granted(s)] ELSE load
          /\ inPool'      = IF Fixed /\ crashed THEN [inPool EXCEPT ![w] = FALSE] ELSE inPool
    /\ UNCHANGED <<on, started, alive, noticed, crashes, lost, deadPicks, stopped>>

Crash(w) ==
    /\ alive[w]
    /\ crashes < MaxCrashes
    /\ alive'   = [alive EXCEPT ![w] = FALSE]
    /\ crashes' = crashes + 1
    /\ lost'    = lost \cup {j \in Jobs : status[j] = "running" /\ on[j] = w /\ started[j]}
    /\ UNCHANGED <<queue, status, on, started, used, charged, load, noticed,
                   inPool, crashFailed, deadPicks, stopped>>

\* Distributed notices a death, at any later moment
Notice(w) ==
    /\ ~alive[w]
    /\ ~noticed[w]
    /\ noticed' = [noticed EXCEPT ![w] = TRUE]
    /\ UNCHANGED <<queue, status, on, started, used, charged, load, alive,
                   inPool, crashes, lost, crashFailed, deadPicks, stopped>>

\* Now: with jobs pending and no worker left in the pool, the build stops
\* (NoWorkersLeft); pending jobs are never run
NoWorkersLeft ==
    /\ Fixed
    /\ ~stopped
    /\ queue # <<>>
    /\ Pool = {}
    /\ stopped' = TRUE
    /\ status'  = [j \in Jobs |-> IF status[j] = "pending" THEN "dropped" ELSE status[j]]
    /\ queue'   = <<>>
    /\ UNCHANGED <<on, started, used, charged, load, alive, noticed, inPool,
                   crashes, lost, crashFailed, deadPicks>>

Finished == \A j \in Jobs : status[j] \in {"done", "failed", "dropped"}
Done     == Finished /\ UNCHANGED vars       \* stopping here is not a deadlock

Next == \/ Dispatch
        \/ \E j \in Jobs : Finish(j)
        \/ \E w \in Workers : Crash(w) \/ Notice(w)
        \/ NoWorkersLeft
        \/ Done

Spec == Init /\ [][Next]_vars

\* No worker runs more than its slots (bug 1)
PerWorkerLoad           == \A w \in Workers : load[w] <= SPW
\* No job is sent to a worker known to be dead (bug 2)
NoDeadDispatch          == deadPicks = 0
\* A worker's death fails only the jobs that had started on it (bug 2)
CrashFailsOnlyItsJobs   == crashFailed \subseteq lost
\* The build gives up only once every worker is dead
StopsOnlyWithoutWorkers == stopped => \A w \in Workers : ~alive[w]
===============================================================================
