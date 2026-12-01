# Run the Supposition properties that check the fixes (test items tagged :verification)
properties *args:
    juliati --filter ':verification in tags' --timeout 900 {{ args }}

# Run the scheduler's test items on `threads` threads (CI runs them on 1 and 4)
concurrency threads="4" *args:
    juliati --filter ':concurrency in tags || :verification in tags' --threads {{ threads }} --timeout 900 {{ args }}
