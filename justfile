# Run the Supposition properties that check the fixes (test items tagged :verification)
properties *args:
    juliati --filter ':verification in tags' --timeout 900 {{ args }}

# Serve the docs with live reload (see docs/src/developers/docs.md)
docs port="8000":
    julia docs/serve.jl {{ port }}

# Record the terminal recordings the docs play, or those named (needs asciinema 3)
casts *names:
    julia docs/casts.jl {{ names }}

# Run the scheduler's test items on `threads` threads (CI runs them on 1 and 4)
concurrency threads="4" *args:
    juliati --filter ':concurrency in tags || :verification in tags' --threads {{ threads }} --timeout 900 {{ args }}
