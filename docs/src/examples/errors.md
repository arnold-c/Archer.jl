# Errors

Pipelines `errors_macros` and `errors_functions`, with helpers in
[`src/errors.jl`](https://github.com/arnold-c/Archer.jl/blob/main/examples/src/errors.jl).

Some targets fail on purpose. With the default, `error = :stop`, a failure stops the build.
Each failing target here has an error mode that lets the build go on instead, and
`connection` succeeds when it is retried.

## The pipeline

```@eval
Main.example_forms("errors")
```

```@eval
Main.example_source("src/errors.jl")
```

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

| Call | Gives |
| --- | --- |
| `tar_read(:roots)` | `[2.0, 3.0]`: `:trim` left out the failed branch |
| `tar_read(:value_text)` | `"no value"`: with `:null`, consumers receive `nothing` |
| `tar_read(:connection)` | `"connected"`, on the second attempt (`retries = 2`) |
| `tar_errored()` | the failures: `roots` and its failed branch, `value`, `strict` |
| `tar_traceback(:strict)` | the failure's stack frames, from your code inward |
| `tar_workspace("roots/<id>")` | the arguments of the failed call: `(inputs = -1.0,)` |
| `tar_rerun(:strict)` | calls the target again in your session, with the same arguments and seed, to debug it |

The next `tar_make()` tries every failed target again. Fix the inputs (say, `-1.0` to
`1.0` and `"c"` to `"a"`) to see them recover, or remove `error = :continue` from `strict`
to see the default, which stops the build. See [Errors and
retries](../guide/builds.md#Errors-and-retries).
