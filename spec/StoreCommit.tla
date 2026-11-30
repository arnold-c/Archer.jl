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
