tla_configs := "slots_today slots_fixed crash_today crash_fixed store_det store_nondet store_fixed"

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
