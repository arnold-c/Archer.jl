----------------------------- MODULE StoreCommit -----------------------------
(* The commit protocol for a target U and its consumer D. The job writes    *)
(* U's object (write_object in src/store.jl: the file in U's format, then   *)
(* any file in another format is removed), then the scheduler writes the     *)
(* record (commit! in src/make.jl), the commit marker. After an interrupt    *)
(* (abandon! in src/dispatch.jl) nothing more is committed. The next build   *)
(* decides what is current (outdated_reason in src/outdated.jl) and reads    *)
(* stored values (find_object in src/store.jl). Fixed = TRUE models src/ as  *)
(* it is now; Fixed = FALSE commit 5bc8f49, where bugs 3 and 5 were found.   *)
(*                                                                           *)
(* Values are numbered versions. Formats are 1 and 2, and U's file in        *)
(* format 1 sorts first by name (as .jld2 before .jls). A record's object    *)
(* signature (size, mtime, inode) caches the comparison of the object with   *)
(* the record's value hash: an unchanged signature means an unchanged file,  *)
(* and a changed one is checked by hash, so copying a store, and the         *)
(* refreshed signatures a build then writes, never change what is accepted.  *)
(* The model compares values directly. Failed targets are left out (the     *)
(* :errored cue rebuilds them), as are branching targets (the property test  *)
(* found the parent's record is rewritten from its branches' records).       *)
EXTENDS Naturals

CONSTANTS MaxRuns,       \* tar_make calls to explore
          MaxEdits,      \* edits to U's code
          MaxDeletes,    \* times U's object files are deleted by hand
          MaxReformats,  \* changes to U's storage format
          AllowForce,    \* whether a run may use force = true
          NonDet,        \* whether rebuilding U can give a different value
          Fixed          \* FALSE: commit 5bc8f49; TRUE: src/ as it is now

Formats  == {1, 2}
Other(f) == 3 - f
NoRecord == [has |-> FALSE, val |-> 0, code |-> 0, fmt |-> 0, dep |-> 0]

VARIABLES
    code,      \* version of U's code
    fmt,       \* U's storage format in the pipeline
    fileU,     \* format -> U's object file in that format: a value version (0 = none)
    objD,      \* D's object: the U value it was computed from (0 = no file)
    metaU,     \* U's record
    metaD,     \* D's record
    pc,        \* where the current tar_make is
    forced,    \* this run uses force = true
    uHash,     \* U's value hash as this run passes it to D
    clean,     \* the last run finished, and nothing touched the store since
    fresh,     \* last value version handed out (NonDet only)
    runs, edits, deletes, reformats

vars == <<code, fmt, fileU, objD, metaU, metaD, pc, forced, uHash, clean,
          fresh, runs, edits, deletes, reformats>>

Init ==
    /\ code = 1 /\ fmt \in Formats
    /\ fileU = [f \in Formats |-> 0] /\ objD = 0
    /\ metaU = NoRecord /\ metaD = NoRecord
    /\ pc = "idle" /\ forced = FALSE /\ uHash = 0 /\ clean = TRUE
    /\ fresh = 0 /\ runs = 0 /\ edits = 0 /\ deletes = 0 /\ reformats = 0

HasU    == fileU[1] # 0 \/ fileU[2] # 0             \* has_object
\* find_object: now the file in the recorded format; before, the first by name
FindFmt == IF Fixed /\ metaU.has /\ fileU[metaU.fmt] # 0
             THEN metaU.fmt
             ELSE IF fileU[1] # 0 THEN 1 ELSE 2
FindU   == fileU[FindFmt]
\* read_object reads that file (object_format): before, in the recorded format;
\* now, in the recorded format only if the file is in it, else in its own
ReadFmt == IF metaU.has /\ ~Fixed THEN metaU.fmt ELSE FindFmt

\* outdated_reason finds nothing to rebuild; now, a record must also
\* describe the object (:object_changed otherwise)
CurrentU == /\ metaU.has /\ HasU
            /\ metaU.code = code /\ metaU.fmt = fmt
            /\ Fixed => metaU.val = FindU
CurrentD == /\ metaD.has /\ objD # 0 /\ metaD.dep = uHash
            /\ Fixed => metaD.val = objD

StartRun ==
    /\ pc = "idle" /\ runs < MaxRuns
    /\ \E f \in (IF AllowForce THEN BOOLEAN ELSE {FALSE}) : forced' = f
    /\ pc' = "planU" /\ runs' = runs + 1 /\ clean' = FALSE
    /\ UNCHANGED <<code, fmt, fileU, objD, metaU, metaD, uHash, fresh, edits,
                   deletes, reformats>>

PlanU ==
    /\ pc = "planU"
    /\ IF forced \/ ~CurrentU
         THEN pc' = "buildU" /\ uHash' = uHash
         ELSE pc' = "planD" /\ uHash' = metaU.val     \* stored_value_hash
    /\ UNCHANGED <<code, fmt, fileU, objD, metaU, metaD, forced, clean, fresh,
                   runs, edits, deletes, reformats>>

BuildU ==                    \* execute + persist_value: the job writes the object
    /\ pc = "buildU"
    /\ fresh' = IF NonDet THEN fresh + 1 ELSE fresh
    /\ fileU' = [fileU EXCEPT ![fmt] = IF NonDet THEN fresh + 1 ELSE code]
    /\ pc'    = IF fileU[Other(fmt)] # 0 THEN "formatsU" ELSE "writtenU"
    /\ UNCHANGED <<code, fmt, objD, metaU, metaD, forced, uHash, clean, runs,
                   edits, deletes, reformats>>

RemoveOther ==               \* write_object removes U's file in the other format
    /\ pc = "formatsU"
    /\ fileU' = [fileU EXCEPT ![Other(fmt)] = 0]
    /\ pc' = "writtenU"
    /\ UNCHANGED <<code, fmt, objD, metaU, metaD, forced, uHash, clean, fresh,
                   runs, edits, deletes, reformats>>

CommitU ==                   \* commit!: write_meta, the commit marker
    /\ pc = "writtenU"
    /\ metaU' = [has |-> TRUE, val |-> fileU[fmt], code |-> code, fmt |-> fmt, dep |-> 0]
    /\ uHash' = fileU[fmt]
    /\ pc' = "planD"
    /\ UNCHANGED <<code, fmt, fileU, objD, metaD, forced, clean, fresh, runs,
                   edits, deletes, reformats>>

PlanD ==
    /\ pc = "planD"
    /\ IF forced \/ ~CurrentD
         THEN pc' = "buildD" /\ clean' = clean
         ELSE pc' = "idle" /\ clean' = TRUE
    /\ UNCHANGED <<code, fmt, fileU, objD, metaU, metaD, forced, uHash, fresh,
                   runs, edits, deletes, reformats>>

BuildD ==                    \* D gets U's value, in memory or read from the store
    /\ pc = "buildD"
    /\ objD' = FindU
    /\ pc' = "writtenD"
    /\ UNCHANGED <<code, fmt, fileU, metaU, metaD, forced, uHash, clean, fresh,
                   runs, edits, deletes, reformats>>

CommitD ==
    /\ pc = "writtenD"
    /\ metaD' = [has |-> TRUE, val |-> objD, code |-> 0, fmt |-> 0, dep |-> uHash]
    /\ pc' = "idle" /\ clean' = TRUE
    /\ UNCHANGED <<code, fmt, fileU, objD, metaU, forced, uHash, fresh, runs,
                   edits, deletes, reformats>>

Interrupt ==                 \* abandon!: files already written stay, nothing commits
    /\ pc # "idle"
    /\ pc' = "idle" /\ clean' = FALSE
    /\ UNCHANGED <<code, fmt, fileU, objD, metaU, metaD, forced, uHash, fresh,
                   runs, edits, deletes, reformats>>

Edit ==
    /\ pc = "idle" /\ edits < MaxEdits
    /\ code' = code + 1 /\ edits' = edits + 1 /\ clean' = FALSE
    /\ UNCHANGED <<fmt, fileU, objD, metaU, metaD, pc, forced, uHash, fresh,
                   runs, deletes, reformats>>

Reformat ==                  \* U's `format` option changes in the pipeline
    /\ pc = "idle" /\ reformats < MaxReformats
    /\ fmt' = Other(fmt) /\ reformats' = reformats + 1 /\ clean' = FALSE
    /\ UNCHANGED <<code, fileU, objD, metaU, metaD, pc, forced, uHash, fresh,
                   runs, edits, deletes>>

DeleteObject ==              \* rm of U's object files (tar_delete also drops the record)
    /\ pc = "idle" /\ HasU /\ deletes < MaxDeletes
    /\ fileU' = [f \in Formats |-> 0] /\ deletes' = deletes + 1 /\ clean' = FALSE
    /\ UNCHANGED <<code, fmt, objD, metaU, metaD, pc, forced, uHash, fresh,
                   runs, edits, reformats>>

Done == pc = "idle" /\ runs = MaxRuns /\ UNCHANGED vars

Next == \/ StartRun \/ PlanU \/ BuildU \/ RemoveOther \/ CommitU
        \/ PlanD \/ BuildD \/ CommitD
        \/ Interrupt \/ Edit \/ Reformat \/ DeleteObject \/ Done

Spec == Init /\ [][Next]_vars

\* After a run that finished, with nothing touching the store since: U's record
\* describes the U object a read returns, and D was computed from it (bug 3).
StoreConsistent ==
    (pc = "idle" /\ clean) =>
        /\ metaU.has => metaU.val = FindU
        /\ objD # 0 => objD = FindU

\* Outside write_object's own window, when U's record names a format whose
\* file exists, a read takes that file: reading the other file in the
\* recorded format fails (bug 5).
ReadsRecordedFormat ==
    (pc # "formatsU" /\ metaU.has /\ fileU[metaU.fmt] # 0) => FindFmt = metaU.fmt

\* Between builds, a read of U uses the format of the file it reads. Stronger
\* than ReadsRecordedFormat: it also covers an interrupt after write_object
\* removed the old file but before the record was written, when only the
\* new file exists and the record names the old format (bug 6: tar_read
\* failed until the next build rebuilt U).
ReadsInFileFormat ==
    (pc = "idle" /\ HasU) => ReadFmt = FindFmt
===============================================================================
