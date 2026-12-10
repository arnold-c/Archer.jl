# Errors

Pipelines `errors_macros` and `errors_functions`, with helpers in
[`src/errors.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/errors.jl).

Some targets fail on purpose, each with a different `error` mode, so the build finishes
instead of stopping at the first failure. `connection` fails once and succeeds when it is
retried.

## The pipeline

```@eval
Main.example_forms("errors")
```

```@eval
Main.example_source("src/errors.jl")
```

- With `error = :null`, `value_text` still runs, and receives `nothing` for `value`, so
  `describe_lookup` must accept `nothing`. Use `:null` only when consumers can do something
  sensible without the value.
- `flaky_connection` counts its calls in a file, not a global variable. Archer counts the
  globals that a target's code reaches, and their values, as part of its code (see [What
  triggers a rebuild](../guide/rebuilds.md)), so a counter kept in a global would make
  `connection` outdated after every build.

## Build it

```julia
use_pipeline_globally!(:errors_macros)
make_targets()
```

```
✖ roots/9ce1146a: DomainError with -1.0: ...
✖ value: KeyError: key "c" not found
✖ strict: DomainError with -4.0: ...
⊘ after_strict skipped: upstream strict failed
✖ analysis: DomainError with -7.5: ...
✖ model_fit: ArgumentError: singular Gram matrix: ...
↻ connection attempt 1 failed, retrying: connection reset by peer ...
summary: 7 built, 0 up to date, 4 errored, 1 blocked
```

The summary does not count `roots` as errored: with `:trim`, it is built from the branches
that succeeded.

| Call | Gives |
| --- | --- |
| `read_target(:roots)` | `[2.0, 3.0]`: `:trim` left out the branch for `-1.0` |
| `read_target(:value_text)` | `"no value"` |
| `read_target(:connection)` | `"connected"`, on the second attempt |
| `errored_targets()` | the failures, with their errors: `analysis`, `model_fit`, `roots` and its failed branch, `value`, and `strict` |
| `target_traceback(:analysis)` | the deeply nested failure's stack frames (`checked_sqrt` → `compute_deviation` → `scale_element` → `normalize_window` → `refine_window` → … → `analyze_series`) |
| `pick_errors()` | interactively browse failed targets, inspect stacktraces (`Enter`/`Esc`/`q`), debug (`d`), step-debug (`s`), or rerun (`r`), and print or log them (`p`/`l`/`b`) |
| `target_workspace("roots/9ce1146a")` | the arguments of a failed branch: `(inputs = -1.0,)`; take the branch's name from `errored_targets()` |
| `rerun_target(:analysis)` | runs `analysis` again in your session, with the same arguments and seed, so you can debug it (e.g. with `@infiltrate`) |
| `debug_target(:analysis)` | with `using Debugger` (or `using Infiltrator`), replays `analysis` in `debug>` (trace-guided `break_on(:error)`) or `infil>` |
| `debug_target(:model_fit; stop = :failing_frame)` | pauses at entry to `check_invertible` *before* it throws so you can step line-by-line (`n`/`s`/`fr`/`bt`) through `diag_vals`, `min_diag`, `col_stds`, and `gram` |

## Interactive error picker & debugging

When several targets fail in one run, [`pick_errors`](@ref) opens a full-screen terminal
picker to inspect each failure's colour-coded stacktrace without flooding the console,
launch [`debug_target`](@ref) (`d` for `break_on(:error)` post-mortem inspection, or `s`
for `stop = :failing_frame` to pause at the entry of the failing function and step with
`n`/`s`/`c`), rerun the target (`r`), and print or log all stacktraces (to `.targets.log`
by default) on exit. Set `error_viewer = "picker"` in `LocalPreferences.toml` to open it
automatically after builds that finish with errors.

Try `analysis` with `d` (`using Debugger; debug_target(:analysis)`)—under the default
`debugger_compile = "trace_guided"`, `preprocess_series` runs compiled while
`break_on(:error)` traps right at the throw so you can move `up` through the 25-frame stack
to inspect `idx`, `val`, and `mean_val`. Then try `model_fit` with `s`
(`debug_target(:model_fit; stop = :failing_frame)`) to step through `check_invertible`
before it throws.

```@raw html
<AsciinemaPlayer src="/casts/errors-picker.cast" />
```

## Fix it

The next `make_targets()` tries every failed target again, whatever its mode:

- Change `-1.0` to `1.0` in `inputs`: one new branch of `roots`, which then has three
  values.
- Change `"c"` to `"a"`: `value` and `value_text` rebuild, and `value_text` is `"value 1"`.
- Remove `error = :continue` from `strict`: the default, `:stop`, stops the build at its
  failure, and `make_targets` throws the error. With `make_targets(keep_going = true)`, the rest of
  the build still finishes.
- `connection` succeeded, so it is not rebuilt. Rebuilt in a new Julia session
  (`make_targets(force = true)`), it fails once more and is retried.

See [Errors and retries](../guide/builds.md#Errors-and-retries) for the modes and the tools
for investigating a failure.
