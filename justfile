tla_configs := "slots_before slots_fixed crash_before crash_fixed store_before store_formats_before store_fixed store_reads_fixed"
repros := "slots dead_worker store_commit"

# Model-check the TLA+ specs in spec/ (all configs, or the ones named)
tla *configs:
    #!/usr/bin/env bash
    set -u
    cd spec
    for c in {{ if configs == "" { tla_configs } else { configs } }}; do
      case "$c" in
        store_*) module=StoreCommit.tla ;;
        *) module=MCWorkerPool.tla ;;
      esac
      everystate -config "$c.cfg" "$module"
      echo "$c exit $?"
    done

# Reproduce the bugs the specs find, in Julia (all, or the ones named); exit 1 = reproduced
repro *names:
    #!/usr/bin/env bash
    set -u
    for r in {{ if names == "" { repros } else { names } }}; do
      julia --project="{{ justfile_directory() }}" --startup-file=no "spec/repro/$r.jl"
      echo "$r exit $?"
    done

# Run the Supposition properties that check the fixes (test items tagged :verification)
properties *args:
    juliati --filter ':verification in tags' --timeout 900 {{ args }}

# Run the scheduler's test items on `threads` threads (CI runs them on 1 and 4)
concurrency threads="4" *args:
    juliati --filter ':concurrency in tags || :verification in tags' --threads {{ threads }} --timeout 900 {{ args }}
