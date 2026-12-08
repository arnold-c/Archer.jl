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
tar_use_globally!(:errors_macros)
tar_make()
```

```
✖ roots/9ce1146a: DomainError with -1.0: ...
✖ value: KeyError: key "c" not found
✖ strict: DomainError with -4.0: ...
⊘ after_strict skipped: upstream strict failed
↻ connection attempt 1 failed, retrying: connection reset by peer ...
summary: 4 built, 0 up to date, 2 errored, 1 blocked
```

The summary does not count `roots` as errored: with `:trim`, it is built from the branches
that succeeded.

| Call | Gives |
| --- | --- |
| `tar_read(:roots)` | `[2.0, 3.0]`: `:trim` left out the branch for `-1.0` |
| `tar_read(:value_text)` | `"no value"` |
| `tar_read(:connection)` | `"connected"`, on the second attempt |
| `tar_errored()` | the failures, with their errors: `roots` and its failed branch, `value` and `strict` |
| `tar_traceback(:strict)` | the failure's stack frames, from `checked_sqrt` inward |
| `tar_workspace("roots/9ce1146a")` | the arguments of a failed branch: `(inputs = -1.0,)`; take the branch's name from `tar_errored()` |
| `tar_rerun(:strict)` | runs `strict` again in your session, with the same arguments and seed, so you can debug it, e.g. with Debugger.jl or Infiltrator.jl |

## Fix it

The next `tar_make()` tries every failed target again, whatever its mode:

- Change `-1.0` to `1.0` in `inputs`: one new branch of `roots`, which then has three
  values.
- Change `"c"` to `"a"`: `value` and `value_text` rebuild, and `value_text` is `"value 1"`.
- Remove `error = :continue` from `strict`: the default, `:stop`, stops the build at its
  failure, and `tar_make` throws the error. With `tar_make(keep_going = true)`, the rest of
  the build still finishes.
- `connection` succeeded, so it is not rebuilt. Rebuilt in a new Julia session
  (`tar_make(force = true)`), it fails once more and is retried.

See [Errors and retries](../guide/builds.md#Errors-and-retries) for the modes and the tools
for investigating a failure.
