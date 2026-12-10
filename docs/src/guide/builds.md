# Running builds

[`make_targets`](@ref) loads `_targets.jl` and builds the targets that are outdated, in
dependency order:

```julia
make_targets()                          # everything that is outdated
make_targets(names = [:model])          # model and everything it depends on
make_targets(force = true)              # rebuild the selection whatever its status
make_targets(keep_going = true)         # carry on with independent targets after a failure
make_targets(fresh = true)              # build in a new Julia process
make_targets(notify = :auto)            # emit a terminal notification when the build ends
```

- `names` takes target names; a [`map_targets`](@ref) template name stands for all of its
  targets.
- `fresh = true` builds in a new Julia process, so nothing from your session can affect
  the results (see [Fresh builds](#Fresh-builds)). Use it for final and CI runs.
- To see what a build would do without building, call [`outdated_targets`](@ref) with the same
  `names`.

`make_targets` returns a [`BuildSummary`](@ref) listing what was built, restored from the
historical cache (see [Restoring earlier results](cache.md)), skipped, errored or blocked. It logs one line per finished target to the terminal and to
`_targets/default/log/progress.log`: `✔ target 1.2s (reason)` in green, `✖ target: error` in red.
In a terminal, the targets still running stay pinned below the log with a spinner;
`progress = :lines` prints a `▶ target (reason)` line at each start instead. Running
targets made by one `@map_targets` (or [`map_targets`](@ref)) are grouped under a heading, with nested
maps per branch of the outer map (`chain_bundle_a`):

```
⠧ chain_a · 3 running  ━━━━━━━━━━━━────────  1/4 done   58%  ~4.9s left  12.3s
    chain_2_a 5.5s  ━━━━━━━━━━──────────  1560/3000   52%  ~4.9s left  acceptance=0.202
    …
```

The bar counts each of the map's targets that is done (built, up to date or failed) as
whole, and each running one by how far it has got, if it reports that with
[`progress_reporter`](@ref). Once all of the map's remaining targets are running, the time left
is that of the slowest; until then nothing can be said of those not started. The last
time is since the map's first target started in this build.

!!! warning "Targets made in a loop or comprehension are not grouped"
    Only targets made by `@map_targets` or [`map_targets`](@ref) record which expansion they belong to.
    Targets generated any other way, such as
    `[target(Symbol(:chain_, k), () -> run_chain(k)) for k in 1:4]`, each show on their own
    line in the footer, and `names = [:chain]` cannot select them together either. Make
    them with `map_targets(k -> target(:chain, () -> run_chain(k)), 1:4)` instead: the targets
    get the same names, `chain_1` to `chain_4`.

Values are held in memory only while a later target in the run still needs them, so memory
use follows the width of the pipeline rather than its length.

!!! warning "Editing code without Revise"
    If you edit a source file without Revise and without restarting, the session still runs
    the old code while the files on disk have changed. `make_targets` then stops with an
    explanation rather than record the wrong hashes. Load Revise, restart, or use
    `fresh = true`.

## Fresh builds

`make_targets()` already loads `_targets.jl` into a new module on every call, so variables
left over from an earlier load of the script cannot leak in. Everything else in your
session is shared with the build, though, and some of it can change results without
changing anything on disk:

- **Packages are loaded once per session.** `using MyAnalysis` in `_targets.jl` reuses the
  copy your session already loaded. Without Revise, edits made since then are not running.
  `make_targets` notices edited files that its targets' code reaches, and stops (see the
  warning above), but not every way session code can differ from the files.
- **Session state.** Global variables you changed at the REPL
  (`MyAnalysis.SETTINGS[:n] = 10`), methods you defined or overwrote there, the working
  directory, `ENV` and settings such as `BLAS.set_num_threads` all affect the targets that
  use them, but are not part of any hash.
- **Packages the script does not load.** A package loaded in your session, but not by
  `_targets.jl`, can still change what targets do, by adding methods or enabling a package
  extension. The build then works in your session but not anywhere else.

`make_targets(fresh = true)` avoids all three. It starts a new Julia process with the same
project and the same number of default threads, without your `startup.jl` file, and runs
`make_targets` there with the same options. The new process loads everything from the files on
disk, so the results depend only on the project. Its log is printed as usual, and the
[`BuildSummary`](@ref) is returned to your session. Values go to the same store, so
`read_target` in your session sees them.

The price is starting Julia and loading and compiling your packages on every call, from
seconds to minutes, so use it for final and CI runs rather than while iterating. It also
needs the pipeline to come from a script (not an `Archer.Pipeline` value), and it cannot be
combined with `executor`, since workers belong to the session that started them.

## Parallel builds

```julia
make_targets(jobs = 4)                  # up to 4 targets and branches at once, as Julia tasks
make_targets(jobs = :auto)              # one job per thread of the default threadpool
make_targets(executor = DistributedExecutor(workers()))   # on worker processes
```

`jobs` counts tasks, not threads: CPU-bound targets only run in parallel when Julia has
threads (`julia -t 8`). A target's `slots` option says how much of the build's capacity it
occupies, and `deployment = :main` keeps a target in your session's task. [Parallel and
distributed builds](parallel.md) explains how jobs, tasks, threads, slots and workers relate,
and what targets must avoid when they run concurrently. The [parallel builds
example](../examples/parallel.md) shows the difference `jobs` makes.

## Errors and retries

By default an error stops the build: nothing new starts, jobs that are already running
finish and are recorded, and then a [`TargetError`](@ref) is thrown containing the failed
target's name, the original exception, and its trimmed stacktrace (`user_frames`). With
`keep_going = true`, targets that do not depend on a failed one are still built, the failed
targets' descendants are blocked, and nothing is rethrown. The [`BuildSummary`](@ref) then
reports every failure: `errored` names the failed targets, and `errors` maps each failed
target or branch (`"name/id"`) to its error message; the log ends with the same list. To
make that the default for a project, set the `on_error` preference in its
`LocalPreferences.toml` (an explicit `keep_going` still wins):

```toml
[Archer]
on_error = "continue"   # or "stop" (the default)
```

Interrupting a build (Ctrl-C) stops it whatever `keep_going` and `error` say, and results
arriving after the interrupt are not recorded. Running jobs cannot be killed, so interrupt
again to stop waiting for them. An interrupt can land between writing a target's value and
its record; the next build notices and rebuilds that target, so the store never keeps a
record that disagrees with its value. A target's `error` option changes what its failure
does:

| `error` | A failure |
| --- | --- |
| `:stop` (default) | stops the build, unless `make_targets(keep_going = true)` |
| `:continue` | never stops the build, but blocks the target's descendants |
| `:null` | gives consumers `nothing`, so they still run |
| `:trim` | (branching targets) leaves the failed branches out of the target's value |

In every mode the failed target is retried on the next build. `retries = n` reruns a
failing target up to `n` more times within one build, waiting `retry_delay` seconds between
attempts, for flaky I/O.

To investigate a failure:

```julia
errored_targets()               # what failed, with the error and when
target_traceback(:model)       # the stack frames of its last failure, from its own code inward
pick_errors()                  # interactive terminal viewer for browsing all failed targets
target_workspace(:model)       # the arguments it failed with, as a NamedTuple
@target_workspace model        # the same, assigned to variables named after them
rerun_target(:model)           # call its current function on those arguments, in this session
debug_target(:model)           # replay under Debugger.jl or Infiltrator.jl (via extension)
```

When multiple targets fail (for example under `keep_going = true` or `error = :continue`),
[`pick_errors`](@ref) lets you fuzzy-filter the failed targets and inspect their
stacktraces one at a time. Press `Enter` on a target to view its full stacktrace, `Esc` to
return to the list, `Ctrl-U`/`Ctrl-D` to jump half-pages, `Ctrl-E`/`Ctrl-Y` to scroll line
by line, `d` to jump into [`debug_target`](@ref) (default `break_on(:error)`), `s` to
step-debug from entry to the failing function (`stop = :failing_frame`), `r` to call
[`rerun_target`](@ref), and `q` to exit. Pass `layout = :horizontal` or
`layout = :vertical` (with `split` between `0.1` and `0.9`) if you prefer a live split
preview. On exit you can print all stacktraces to `stdout` (`p`), write them as plain text
to `./.targets.log` (`l`), do both (`b`), or just quit (`q`/`Enter`).

### Interactive debugging (`Debugger.jl` and `Infiltrator.jl`)

[`debug_target`](@ref) replays a failed target on its saved workspace arguments, seed, and
project root via optional package extensions (zero cost unless loaded):

- **`using Debugger`**: activates `ArcherDebuggerExt` and enters the target directly without
  editing source code. By default `debugger_compile = "trace_guided"` compiles every loaded
  module except the target's script module and the specific user methods recorded in
  [`target_traceback`](@ref), so unrelated helpers and packages run at native speed while
  the failing call chain is interpreted. Other compilation modes are `"user_only"`,
  `"all_interpreted"`, and `"all_compiled"`.
  Because `break_on(:error)` pauses *after* an uncaught throw (allowing inspection via `bt`,
  `up`/`down`, `fr`, and `` ` ``, but not stepping forward), pass `stop = :failing_frame`
  (or press `s` in [`pick_errors`](@ref)) to set a temporary breakpoint at the entry of the
  innermost failing user function so you can step with `n`/`s`/`u`/`c`, or `stop = :entry`
  to pause at the start of the target.
- **`using Infiltrator`**: activates `ArcherInfiltratorExt` and drops into `infil>` at
  native speed with the saved workspace arguments, seed, error, traceback, and `_rerun()`
  bound as locals. You can also place `@infiltrate` (or `@bp`) directly in your functions
  and press `r` in [`pick_errors`](@ref) (or call [`rerun_target`](@ref)); by default
  `@infiltrate`, `@exfiltrate`, and `@bp` are ignored when hashing target code so adding or
  removing them does not trigger rebuilds.

To configure the error viewer, debugger, and debug-macro hashing in
`LocalPreferences.toml`:

```toml
[Archer]
on_error = "continue"
error_viewer = "picker"              # "none" (default), "picker", "print", "log", or "both"
error_viewer_layout = "fullscreen"   # "fullscreen" (default), "horizontal", or "vertical"
error_viewer_split = 0.4             # list proportion in split layouts (0.1 to 0.9)
error_viewer_on_exit = "ask"         # "ask" (default), "none", "print", "log", or "both"
error_log = ".targets.log"           # log file path (relative to project root if not absolute)
debugger = "auto"                    # "auto" (default), "debugger", or "infiltrator"
debugger_compile = "trace_guided"    # "trace_guided" (default), "user_only", "all_interpreted", "all_compiled"
debugger_stop = "error"              # "error" (default), "failing_frame", or "entry"
hash_debug_macros = false            # false (default) ignores @infiltrate/@exfiltrate/@bp in hashes
```

The [errors example](../examples/errors.md) fails in each mode, retries, and debugs a
failure.

## Random seeds

Every target runs with its own seed, derived from the pipeline seed and the target's name,
so results are the same whatever the order or parallelism of the build. Set the pipeline
seed with `@pipeline seed = 2026 begin ... end` or `assemble_pipeline(...; seed = 2026)`;
changing it rebuilds every seeded target. A target's `seed` option pins its seed to an
integer, or `nothing` leaves the session's random number generator alone.
[`target_seed`](@ref) returns the running target's seed, for creating your own random stream
(e.g. `StableRNG(target_seed())`). The [replication example](../examples/replication.md) and
[MCMC chains with progress](../examples/mcmc_chains.md) rely on these seeds.

## Progress of a target

Code that reports how far it has got through a callback, such as a sampler's `progress`
keyword, can show that on its target's line in the live footer. Give it
[`progress_reporter`](@ref)`(total)`:

```julia
@target chain = run_chain(problem, priors, k; iterations, progress = progress_reporter(iterations))
```

```
⠹ chain_1 (missing) 12.3s  ━━━━━───────────────  1200/5000   24%  ~38s left  acceptance=0.231
```

The callback takes a position, or a `NamedTuple` with `iteration` (or `position`), and
optionally `accepted_count` (shown as the acceptance rate), `chain` (a line per chain under
the target) and other fields (shown as `name=value`). `progress_reporter(f, total)` maps events
of another shape with `f` first. Adding `progress = progress_reporter(...)` to a target rebuilds
nothing (see [Showing progress rebuilds nothing](#Showing-progress-rebuilds-nothing)).
Recording an event takes no lock and allocates nothing, so it can be called on every
iteration. Without a live footer (with `progress = :lines`, or outside a terminal), it logs
a line every tenth of the run instead, among the build's own lines: to its `io` and to
`log/progress.log`. On worker processes, such as Slurm jobs, or outside a build, it logs
them with `@info`.

[MCMC chains with progress](../examples/mcmc_chains.md) runs four chains of a sampler that
reports through `progress_reporter`, as the targets of a map.

## Progress of MCMC samplers

A target that samples with a sampler reporting through
[MCMCProgress.jl](https://github.com/JuliaBayes/MCMCProgress.jl) can show the run under
itself in the live footer. Give the sampler [`mcmc_progress_reporter`](@ref)`()` as its backend
(with `using MCMCProgress`):

```julia
progress(; label = "model A", nchains = 4, backend = mcmc_progress_reporter()) do run
    # ... open_phase!, advance!, close_phase! for each chain
end
```

```
⠹ draws (missing) 2.1s
    model A
    chain 1/2  Sampling  ━━━━━━━━━━━━────────  124/200   62%  ~1.2s left
    chain 2/2  Warmup    ━━━━━━━━━───────────   90/200   45%  ~2.0s left
      acceptance=0.81, divergences=0
1/3 targets done · 1 running · 1 queued · 3.0s
```

Each chain shows its phase, its position and an estimate of the time left in the phase,
then its diagnostics if the run reports any. A run of one chain, as when each chain is its
own target, goes on the target's own line instead. When the footer has no room for every run,
only the targets are shown. Outside the live footer (with `progress = :lines`, outside a
terminal, on another process, or outside a build), the run is shown by another
MCMCProgress backend instead: plain text by default. Choose it, or turn the footer off,
in `LocalPreferences.toml`:

```toml
[Archer]
mcmc_reporter = "term"         # "plain" (default), "term", "logging" or "none"
mcmc_reporter_footer = true    # false: always use `mcmc_reporter`
```

`"term"` needs `using Term`, and `"logging"` needs `using ProgressLogging, TerminalLoggers`.
[MCMC samplers with MCMCProgress.jl](../examples/mcmc_samplers.md) runs two such samplers
alongside targets that log and print, with each of these backends.

## Showing progress rebuilds nothing

Code that only shows progress is left out of what Archer hashes, both in a target's own
code and in the functions it calls, so adding, removing or changing it rebuilds nothing:

- a keyword argument whose value makes a progress display: `progress = progress_reporter(n)`,
  `backend = mcmc_progress_reporter()`, or one of MCMCProgress.jl's backends
  (`TermBackend(...)`, `PlainTextBackend(...)`, `ProgressLoggingBackend()`), alone or in a
  tuple;
- a progress macro, hashed as the code it wraps: ProgressMeter.jl's `@showprogress`,
  ProgressLogging.jl's `@progress` and `@withprogress`, and its `@logprogress` statements.

Only these forms are recognised. A backend passed positionally
(`sample(model, TermBackend())`) or made beforehand and passed by name
(`b = TermBackend(); sample(model; backend = b)`) still counts, as do ProgressMeter's
`Progress` and `next!` calls. So does everything in code hashed from lowered code, which
happens only when its source file cannot be found.

!!! warning "Progress flags still rebuild"
    A plain value that switches progress on or off, such as Turing.jl's
    `sample(model, NUTS(), 1000; progress = false)`, is part of the hash, so changing it
    rebuilds the target. Archer can tell that `progress_reporter(n)` or `TermBackend()` only makes
    a display, but not what a `true`, `false` or `:auto` does once it is passed to someone
    else's function: in another function, a keyword called `progress` may well change the
    result, and ignoring it there would keep a stale result without warning. Set such flags
    outside target code instead, where Archer does not hash them (for Turing,
    `Turing.setprogress!(false)` in the pipeline script), or accept one rebuild.

### Naming your own progress code

Archer only recognises the functions and macros above. For others, such as a helper in your
own package that builds a progress meter, or another package's progress macro, name them in
the `display_only` preference of Archer, in `LocalPreferences.toml`:

```toml
[Archer]
display_only = ["lab_progress", "Progress", "@lab_showprogress"]
```

A call to a named function passed as a keyword argument is then left out of hashes like
`progress_reporter` (`meter = lab_progress(n)`, `meter = ProgressMeter.Progress(n)`), and a named
macro (starting with `@`) is hashed as the code it wraps, like `@showprogress`. Names match
qualified calls too (`MyLab.lab_progress`), and every function or macro with that name, in
any module.

!!! warning "Only name code that never changes a result"
    Archer takes your word for it: once a name is listed, its calls are not hashed at all.
    If a listed function or macro ever does more than show progress (it changes a
    computation, a seed or a file), editing its arguments, or adding or removing it, does
    not rebuild the targets that use it, and they keep their old results without warning.
    A name also covers every function or macro called that in any module, including ones
    you did not mean. Prefer specific names (`lab_progress` over `progress`), and when in
    doubt, leave it out and accept a rebuild. Adding or removing a name changes the hashes
    of the targets whose code uses it, so they rebuild once.

## Following a build from another session

```julia
target_progress()      # the latest status of every target and branch of the latest run
poll_targets()          # print a one-line summary every few seconds until the run finishes
```

## Build notifications

[`make_targets`](@ref) can emit a terminal notification (OSC 9, OSC 777, OSC 99, or BEL) when
a build finishes or fails. Because OSC sequences travel in-band over the TTY, notifications
also work over SSH from a remote server back to your local terminal.

Notifications are off by default. Enable them per machine in `LocalPreferences.toml`:

```toml
[Archer]
notify = "auto"          # false / "off" (default), true / "auto", "osc9", "osc777", "osc99", or "bell"
notify_min_seconds = 10  # optional: skip notifications for builds shorter than 10s (default 0)
```

An explicit `notify` keyword on `make_targets` overrides the preference for that call (e.g.
`make_targets(notify = :osc777)` or `make_targets(notify = false)`). With `fresh = true`, the
chosen mode is forwarded to the child process so a single notification is emitted.

| `notify` | Protocol | Typical terminals |
| --- | --- | --- |
| `false` / `:off` (default) | Disabled | — |
| `true` / `:auto` | Detected from `TERM` / `TERM_PROGRAM` | Picks one of the protocols below (falls back to `:osc9`) |
| `:osc777` | OSC 777 (`title` + `body`) | Ghostty / libghostty terminals (e.g. Rex), WezTerm, Foot, Warp, VTE, urxvt |
| `:osc9` | OSC 9 (`body`) | iTerm2, Ghostty / Rex, WezTerm, Windows Terminal, ConEmu |
| `:osc99` | OSC 99 (Kitty notification protocol) | Kitty, WezTerm, Foot |
| `:bell` | BEL (`\a`) | Universal fallback (e.g. macOS Terminal.app) |

Notifications include the project (and non-default pipeline) name, the [`BuildSummary`](@ref)
counts (or error message on failure), and elapsed time.

- **Terminals only:** nothing is emitted when `io` is not a terminal (pipes, log files,
  `devnull`, or tests), and Ctrl-C interrupts never notify.
- **Multiplexers:** inside `tmux` or GNU `screen`, OSC payloads are wrapped in DCS
  passthrough automatically (`tmux` requires `set -g allow-passthrough on` in `~/.tmux.conf`).
- **Focus & SSH:** most terminals suppress OSC notifications while their window is focused.
  Over SSH, `TERM_PROGRAM` is usually not forwarded; if your remote `TERM` is generic (such
  as `xterm-256color`), `:auto` falls back to `:osc9`, or you can pin `"osc777"` / `"osc9"`
  in the remote machine's `LocalPreferences.toml`.

## One build per store

A store holds one build at a time. While `make_targets` runs, a second `make_targets` on the same
store, from any session or machine, stops at once with an error naming the build that holds
it (its process, host and start time). So do [`delete_targets`](@ref), [`invalidate_targets`](@ref),
[`prune_targets`](@ref) and [`destroy_target_store`](@ref), which would otherwise remove what the build
is using. Reading never waits: `read_target`, `target_progress` and `poll_targets` work during a
build.

The build marks the store as its own with a `lock` directory, made when it starts and
removed when it ends, however it ends. Targets never touch it, so it costs nothing while
they compute. If a build is killed before it can remove the lock, the next build takes it
over: at once if the killed build ran on the same machine, since its process no longer
exists; after ten minutes if it ran on another machine, as a Slurm job does, since the
lock's heartbeat stops. To take it over sooner, delete `_targets/default/lock` (the error names the
path), once you are sure the other build has stopped.
