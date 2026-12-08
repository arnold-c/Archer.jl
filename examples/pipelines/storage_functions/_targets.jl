# Storage formats and cues, with functions. The macro form is in
# ../storage_macros/_targets.jl.
#
#     make_targets(pipeline = :storage_functions)
#
# `format` is how a value is stored: JLD2 by default, `:jls` (Serialization),
# `:file` for paths, or, with their packages loaded, `:arrow`, `:parquet` and
# `:csv` for tables. `cue` changes when a target counts as outdated.

using Archer
using ArcherExamples
using Dates: Minute, now

assemble_pipeline(
    # Serialization: fast for any Julia value, but tied to the Julia version
    target(:table, () -> make_table(1000); format = :jls),
    target(
        :table_file,
        table -> write_csv(table, "output/storage_functions.csv");
        format = :file,
    ),
    # ignores edits to the code it calls (`expensive_total`): only a change to
    # its own expression or to `table` rebuilds it
    target(:total, table -> expensive_total(table); cue = Cue(code = false)),
    # rebuilt by any build more than a minute after its last
    target(:checked_at, () -> now(); cue = cue_age(Minute(1))),
    # rebuilt by every build
    target(:build_time, () -> time(); cue = :always),
)
