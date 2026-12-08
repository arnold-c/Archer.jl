## Showing a build in the terminal
##
## `make_targets` reports through a `BuildDisplay`: the scheduler tells it when jobs
## are queued, start and finish, and when a target is done, and hands it the log
## lines to show. A `PlainDisplay` prints one line per event. In a terminal, a
## `LiveDisplay` keeps a footer under the log instead: a spinner line per running
## job and a counter, redrawn by a ticker task. Log lines are printed above the
## footer, so a job shows up once, as its `✔` or `✖` line, when it finishes. The
## footer clears only its own lines, so progress bars drawn by targets survive it.
## Code running in a job can show lines of its own, indented under the job's
## line (`set_nested!`), such as the progress of an MCMC run.

"""
    BuildDisplay

Abstract base type for displaying and observing a [`make_targets`](@ref) build.
Pass a custom `BuildDisplay` via `make_targets(...; progress = my_display)` and
implement any subset of:

- `Archer.showing(f, d)` (default `f()`): wrap the build execution
- `Archer.show_line(d, line)` (default no-op): display a log line
- `Archer.queued!(d, n)` (default no-op): `n` jobs were queued
- `Archer.started!(d, job)` (default no-op): `job` started running
- `Archer.finished!(d, job)` (default no-op): `job` finished running
- `Archer.target_done!(d, target)` (default no-op): `target` settled
- `Archer.on_event!(d, event::BuildEvent)` (default no-op): typed lifecycle event
"""
abstract type BuildDisplay end

"""
    BuildEvent

A typed build lifecycle event emitted during [`make_targets`](@ref) for each status
transition (`:run_started`, `:queued`, `:started`, `:built`, `:restored`,
`:skipped`, `:errored`, `:blocked`, `:run_finished`) and forwarded to
`Archer.on_event!(display, event)`.
"""
struct BuildEvent
    run_id::String
    time::Dates.DateTime
    key::String
    status::Symbol
    seconds::Float64
    worker::String
end

"""
    ProgressReporter

Abstract base type for objects attached to a running job in a [`LiveDisplay`](@ref)
via `Archer.attach_reporter!(display, key, reporter)` (and optionally detached via
`Archer.detach_reporter!`).

Implement:
- `Archer.report_lines(r, now::UInt64) -> Vector{Pair}`: `label => text` entries
  shown on the job's line (when single) or indented underneath it.
- `Archer.report_progress(r, now::UInt64)`: optional
  `(; fraction::Float64, left::Union{Nothing, Float64})` or `nothing` used to
  aggregate map-expansion headings.
"""
abstract type ProgressReporter end

report_lines(::ProgressReporter, ::UInt64) = Pair{Any, Any}[]
report_progress(::ProgressReporter, ::UInt64) = nothing
function report_progress_samples(r::ProgressReporter, now::UInt64)
    p = report_progress(r, now)
    return p === nothing ?
        @NamedTuple{fraction::Float64, left::Union{Nothing, Float64}}[] :
        [(; fraction = Float64(p.fraction), left = p.left === nothing ? nothing : Float64(p.left))]
end

const PROGRESS_MODES = (:auto, :live, :lines)

check_progress(progress::BuildDisplay) = progress
function check_progress(progress::Symbol)
    progress in PROGRESS_MODES ||
        throw(ArgumentError(
            "progress must be one of $(join(repr.(PROGRESS_MODES), ", ")) or a BuildDisplay, got `$(repr(progress))`",
        ))
    return progress
end

is_terminal(io::IO) = io isa Base.TTY && get(ENV, "TERM", "") != "dumb"

"""
    open_display(progress, io, targets) -> BuildDisplay

The display for a build of `targets`: a custom `BuildDisplay` as given; live
with `progress = :live`, or with `:auto` when `io` is a terminal; plain lines
otherwise.
"""
open_display(d::BuildDisplay, ::IO, targets) = d
function open_display(progress::Symbol, io::IO, targets)
    check_progress(progress)
    live = progress === :live || (progress === :auto && is_terminal(io))
    return live ?
        LiveDisplay(io, length(targets); sizes = expansion_sizes(targets)) :
        PlainDisplay(io)
end

"How many of `targets` each map expansion has."
function expansion_sizes(targets)
    sizes = Dict{Symbol, Int}()
    for t in targets
        t.expansion === nothing || (sizes[t.expansion] = get(sizes, t.expansion, 0) + 1)
    end
    return sizes
end

## Log lines

start_line(job::Job) = "▶ $(job.key) ($(job.reason))"

"The log line of a finished job: green when it was built, red when it failed."
done_line(r::JobResult) = failed(r) ?
    error_line(r.job.key, error_message(r.exception)) :
    styled"{success:✔ $(r.job.key) $(round(r.seconds; digits = 2))s ($(r.job.reason))}"

"The log line of a failure of target or branch `key`, in red."
error_line(key, message::AbstractString) = styled"{error:✖ $key: $(first(message, 200))}"

## The display interface, and plain lines

"""
Prints every log line as it comes, including a line when a job starts. Lines
from several tasks (the scheduler, and targets reporting their progress) are
printed whole, one at a time, under `lock`.
"""
struct PlainDisplay <: BuildDisplay
    io::IO
    lock::ReentrantLock
end
PlainDisplay(io::IO) = PlainDisplay(io, ReentrantLock())

"Show a log line."
show_line(::BuildDisplay, ::AbstractString) = nothing
show_line(d::PlainDisplay, line::AbstractString) = lock(() -> println(d.io, line), d.lock)

"`n` jobs were queued."
queued!(::BuildDisplay, n::Int) = nothing

"`job` started running."
started!(::BuildDisplay, ::Job) = nothing
started!(d::PlainDisplay, job::Job) = show_line(d, start_line(job))

"`job` finished running (its outcome is logged when it is committed)."
finished!(::BuildDisplay, ::Job) = nothing

"Target `t` is done: built, up to date, errored or blocked."
target_done!(::BuildDisplay, ::Target) = nothing

"Receive a typed [`BuildEvent`](@ref)."
on_event!(::BuildDisplay, ::BuildEvent) = nothing

"Run `f` while `d` is showing the build."
showing(f, ::BuildDisplay) = f()

## The live footer

const SPINNER = ('⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏')
const TICK_SECONDS = 0.1

const RunningJob = @NamedTuple{key::String, reason::Symbol, started::Float64}

"""
Keeps a footer of running jobs and a counter under the log, redrawn every
`TICK_SECONDS` by a ticker task. Everything is drawn under `lock`, by the
scheduler (log lines, jobs starting) and by the ticker (the spinner).
"""
mutable struct LiveDisplay <: BuildDisplay
    const io::IO
    const total::Int
    const started::Float64
    const lock::ReentrantLock
    const running::Vector{RunningJob}
    const nested::Dict{String, Vector{AbstractString}} # lines under a running job
    const statuses::Dict{String, AbstractString} # text on a running job's line
    const reporters::Dict{String, Vector{Any}} # what a running job reports (progress_reporter)
    const expansions::Dict{String, Symbol} # the map expansion of a running job, if any
    const expansion_sizes::Dict{Symbol, Int} # the targets of an expansion in this build
    const expansion_done::Dict{Symbol, Int} # its targets done: built, up to date or failed
    const expansion_started::Dict{Symbol, Float64} # when its first job started
    queued::Int
    done::Int
    drawn::Int # footer lines on screen
    closed::Bool
    timer::Union{Nothing, Timer}
    ticker::Union{Nothing, Task}
end
LiveDisplay(
    io::IO,
    total::Int;
    now::Float64 = time(),
    sizes::Dict{Symbol, Int} = Dict{Symbol, Int}(),
) = LiveDisplay(
    io,
    total,
    now,
    ReentrantLock(),
    RunningJob[],
    Dict{String, Vector{AbstractString}}(),
    Dict{String, AbstractString}(),
    Dict{String, Vector{Any}}(),
    Dict{String, Symbol}(),
    sizes,
    Dict{Symbol, Int}(),
    Dict{Symbol, Float64}(),
    0,
    0,
    0,
    false,
    nothing,
    nothing,
)

show_line(d::LiveDisplay, line::AbstractString) = lock(() -> redraw!(d, line), d.lock)

queued!(d::LiveDisplay, n::Int) = lock(() -> (d.queued += n; nothing), d.lock)

function started!(d::LiveDisplay, job::Job)
    lock(d.lock) do
        d.queued = max(d.queued - 1, 0)
        push!(d.running, (key = job.key, reason = job.reason, started = time()))
        expansion = job.target.expansion
        if expansion !== nothing
            d.expansions[job.key] = expansion
            get!(d.expansion_started, expansion, last(d.running).started)
        end
        redraw!(d)
    end
end

finished!(d::LiveDisplay, job::Job) = lock(d.lock) do
    filter!(j -> j.key != job.key, d.running)
    delete!(d.nested, job.key)
    delete!(d.statuses, job.key)
    delete!(d.reporters, job.key)
    delete!(d.expansions, job.key)
    return nothing
end

function target_done!(d::LiveDisplay, t::Target)
    lock(d.lock) do
        d.done += 1
        e = t.expansion
        e === nothing || (d.expansion_done[e] = get(d.expansion_done, e, 0) + 1)
    end
    return nothing
end

function showing(f, d::LiveDisplay)
    print(d.io, "\e[?25l") # hide the cursor while the footer is drawn
    timer = Timer(TICK_SECONDS; interval = TICK_SECONDS)
    lock(d.lock) do
        d.timer = timer
        d.ticker = Threads.@spawn :interactive tick!(d, timer)
    end
    try
        return with(() -> with_display_logger(f, d), LIVE_DISPLAY => d)
    finally
        close!(d)
    end
end

"Redraw `d` until it is closed, so its spinners turn and its times count up."
function tick!(d::LiveDisplay, timer::Timer)
    try
        while true
            wait(timer)
            closed = lock(d.lock) do
                d.closed || redraw!(d)
                d.closed
            end
            closed && return nothing
        end
    catch e
        e isa EOFError || rethrow()
    end
    return nothing
end

"Remove the footer for good: later lines print as plain lines."
function close!(d::LiveDisplay)
    timer, task = lock(d.lock) do
        d.closed = true
        redraw!(d)
        print(d.io, "\e[?25h")
        t, k = d.timer, d.ticker
        d.timer = nothing
        d.ticker = nothing
        t, k
    end
    timer === nothing || close(timer)
    task === nothing || wait(task)
    return nothing
end

## Lines nested under a job

const NESTED_INDENT = "    "

"The live display of the build running in this task, else `nothing`."
const LIVE_DISPLAY = ScopedValue{Union{Nothing, LiveDisplay}}(nothing)

"""
    running_place() -> Union{Nothing, Tuple{LiveDisplay, String}}

The live display of the build and the key of the job running in this task (or in
a task it started), for showing lines under the job with [`set_nested!`](@ref);
`nothing` outside a job, or when the build has no live display.
"""
function running_place()
    d, key = LIVE_DISPLAY[], CURRENT_JOB[]
    return d === nothing || key === nothing ? nothing : (d, key)
end

"""
    set_nested!(d, key, lines)

Show `lines` indented under running job `key` in the footer, from its next
redraw until the job finishes, or until `lines` is `nothing`. Lines for a job
that is not running are dropped. Safe to call from any task.
"""
function set_nested!(d::LiveDisplay, key::AbstractString, lines)
    lock(d.lock) do
        if lines === nothing || !any(j -> j.key == key, d.running)
            delete!(d.nested, key)
        else
            d.nested[key] = collect(AbstractString, lines)
        end
    end
    return nothing
end

"""
    set_status!(d, key, text)

Show `text` on running job `key`'s line in the footer, as for one run reported
with [`progress_reporter`](@ref), until the job finishes or `text` is `nothing`.
Ignored for a job that is not running. Safe to call from any task.
"""
function set_status!(d::LiveDisplay, key::AbstractString, text)
    lock(d.lock) do
        if text === nothing || !any(j -> j.key == key, d.running)
            delete!(d.statuses, key)
        else
            d.statuses[key] = text
        end
    end
    return nothing
end

"""
    attach_reporter!(d, key, reporter)

Show what `reporter` (a [`ProgressReporter`](@ref), see [`progress_reporter`](@ref))
has recorded on running job `key`'s line in the footer, until the job finishes
or `detach_reporter!` is called. Ignored for a job that is not running.
"""
function attach_reporter!(d::LiveDisplay, key::AbstractString, reporter)
    lock(d.lock) do
        any(j -> j.key == key, d.running) && push!(get!(d.reporters, key, Any[]), reporter)
    end
    return nothing
end

"""
    detach_reporter!(d, key, reporter)

Stop showing `reporter` on running job `key` in the footer.
"""
function detach_reporter!(d::LiveDisplay, key::AbstractString, reporter)
    lock(d.lock) do
        rs = get(d.reporters, key, nothing)
        rs === nothing && return nothing
        filter!(r -> r !== reporter, rs)
        isempty(rs) && delete!(d.reporters, key)
    end
    return nothing
end

"""
    redraw!(d, above = nothing; now = time())

Clear the footer, print the log line `above` (if any) where it was, and draw the
footer again below it, in one write. Call with `d.lock` held.

Only the footer's own lines are cleared, never the rest of the screen, so output
below it is left alone: a progress bar drawn by a target, on the cursor's line or
pinned to the bottom of the terminal (as Term.jl and TerminalLoggers.jl do), is
not erased on every tick.
"""
function redraw!(d::LiveDisplay, above = nothing; now::Float64 = time())
    buffer = IOBuffer()
    io = IOContext(buffer, :color => get(d.io, :color, false))
    erase_lines(io, d.drawn)
    # a line written while the footer is live may land on a line another
    # progress bar was using, so clear it first
    clear = d.closed ? "" : "\e[2K"
    above === nothing || println(io, clear, above)
    lines = d.closed ? String[] : footer_lines(d, now)
    foreach(line -> println(io, clear, line), lines)
    write(d.io, take!(buffer))
    flush(d.io)
    d.drawn = length(lines)
    return nothing
end

"Blank the `n` lines above the cursor's, leaving the cursor at the start of the first."
erase_lines(io::IO, n::Int) = print(io, n > 0 ? "\r" * "\e[A\e[2K"^n : "")

"""
    footer_lines(d, now)

A spinner line per running job with its reason and time so far, each followed by
the job's nested lines, then a counter. A job that reports one run (through
[`progress_reporter`](@ref)) shows it on its own line, and several runs as nested
lines. When two or more jobs of one map expansion run, they are shown under one
heading with their count. Lines are cut to the terminal's width, so none wraps.
When they do not all fit its height, only the first line of each job or heading
is shown, and those that still do not fit are counted instead.
"""
function footer_lines(d::LiveDisplay, now::Float64)
    rows, cols = displaysize(d.io)
    spinner = SPINNER[mod1(round(Int, now / TICK_SECONDS), length(SPINNER))]
    room = max(rows - 2, 1)
    n = length(d.running)
    blocks = footer_blocks(d, spinner, now)
    shown, lines = if sum(b -> length(b.lines), blocks; init = 0) <= room
        n, reduce(vcat, (b.lines for b in blocks); init = AbstractString[])
    else
        k = length(blocks) <= room ? length(blocks) : room - 1
        sum(b -> b.jobs, blocks[1:k]; init = 0),
            AbstractString[first(b.lines) for b in blocks[1:k]]
    end
    n > shown && push!(lines, "  … and $(n - shown) more running")
    push!(
        lines,
        "$(d.done)/$(d.total) targets done · $n running · $(d.queued) queued · " *
            format_seconds(now - d.started),
    )
    return [fit_width(line, cols - 1) for line in lines]
end

"""
    footer_blocks(d, spinner, now) -> Vector{@NamedTuple{lines, jobs}}

The footer's blocks, in the order their first job started, with the number of
jobs each shows: a job's block, or for a map expansion with two or more targets
in the build (or two or more running jobs), a heading ([`map_heading`](@ref))
then each of its running jobs' blocks under it.
"""
function footer_blocks(d::LiveDisplay, spinner::Char, now::Float64)
    elapsed(j) = format_seconds(now - j.started)
    expansion(j) = get(d.expansions, j.key, nothing)
    blocks = @NamedTuple{lines::Vector{AbstractString}, jobs::Int}[]
    headed = Set{Symbol}()
    alone(j) = (
        lines = job_block(d, j, "$spinner $(j.key) ($(j.reason)) $(elapsed(j))"),
        jobs = 1,
    )
    for j in d.running
        e = expansion(j)
        e === nothing && (push!(blocks, alone(j)); continue)
        e in headed && continue
        members = filter(m -> expansion(m) === e, d.running)
        if length(members) < 2 && get(d.expansion_sizes, e, 0) < 2
            push!(blocks, alone(j))
        else
            push!(headed, e)
            head = map_heading(d, e, members, spinner, now)
            under = [l for m in members for l in job_block(d, m, "$(m.key) $(elapsed(m))")]
            push!(
                blocks,
                (
                    lines = AbstractString[head; NESTED_INDENT .* under],
                    jobs = length(members),
                ),
            )
        end
    end
    return blocks
end

"""
    map_heading(d, e, members, spinner, now)

The heading of map expansion `e`, whose running jobs are `members`: how many
run; when the build knows how many targets the map has, a bar of how much of it
is done (each target done counts whole, each running one by how far its
reporters say it has got), its targets done out of all of them, and, once all
the rest are running, the time left of the slowest; then the time since its
first target started in this build.
"""
function map_heading(d::LiveDisplay, e::Symbol, members, spinner::Char, now::Float64)
    started = get(d.expansion_started, e, minimum(m.started for m in members))
    head = "$spinner $e · $(length(members)) running"
    elapsed = format_seconds(now - started)
    size = get(d.expansion_sizes, e, 0)
    size == 0 && return head * " · $elapsed"
    done = get(d.expansion_done, e, 0)
    progress = [report_progress(get(d.reporters, m.key, ()), time_ns()) for m in members]
    running = sum(p -> p === nothing ? 0.0 : p.fraction, progress; init = 0.0)
    fraction = min((done + running) / size, 1.0)
    # nothing can be said of targets not started yet
    lefts = [p === nothing ? nothing : p.left for p in progress]
    left = done + length(members) == size && !any(isnothing, lefts) ?
        "  ~$(format_seconds(maximum(lefts))) left" :
        ""
    return head *
        "  " *
        format_progress(fraction, done, size, left; suffix = " done") *
        "  $elapsed"
end

"""
Running job `j`'s `line`, then its nested lines." What the job reports (its
status and reporters) goes on its line when it is one run, else on nested lines
before the others.
"""
function job_block(d::LiveDisplay, j::RunningJob, line::AbstractString)
    reports = Pair{Any, Any}[report_lines(get(d.reporters, j.key, ()), time_ns())...]
    status = get(d.statuses, j.key, nothing)
    status === nothing || pushfirst!(reports, nothing => status)
    under = AbstractString[]
    if length(reports) == 1
        line = line * "  " * last(only(reports))
    else
        append!(
            under,
            [something(label, "progress") * "  " * text for (label, text) in reports],
        )
    end
    append!(under, get(d.nested, j.key, ()))
    return AbstractString[line; [NESTED_INDENT * l for l in under]]
end

function fit_width(s::AbstractString, n::Int)
    n <= 0 && return ""
    textwidth(s) <= n && return s
    limit = n - 1
    width = 0
    cut = 0
    for idx in eachindex(s)
        cw = textwidth(s[idx])
        width + cw > limit && break
        width += cw
        cut = idx
    end
    return (cut == 0 ? "" : s[firstindex(s):cut]) * "…"
end

function format_seconds(s::Real)
    s < 60 && return "$(round(s; digits = 1))s"
    minutes, seconds = divrem(round(Int, s), 60)
    minutes < 60 && return "$(minutes)m $(lpad(seconds, 2, '0'))s"
    hours, minutes = divrem(minutes, 60)
    return "$(hours)h $(lpad(minutes, 2, '0'))m"
end

## Pieces of progress lines, for code that reports how far it has got

const BAR_WIDTH = 20

function format_progress(
    fraction::Real,
    position::Integer,
    total::Integer,
    left::AbstractString;
    suffix::AbstractString = "",
)
    count = lpad("$position/$total", 2 * ndigits(total) + 1)
    percent = lpad("$(round(Int, 100 * fraction))%", 4)
    return progress_bar(fraction) * "  $count$suffix  $percent" * left
end

"""
    progress_text(position, total, seconds)

A bar, `position/total`, the percentage, and the time left at the rate of the
`seconds` taken so far.
"""
function progress_text(position::Integer, total::Integer, seconds::Real)
    fraction = total == 0 ? 1.0 : position / total
    return format_progress(fraction, position, total, time_left(fraction, seconds))
end

"A bar `fraction` full, readable without colour too."
function progress_bar(fraction::Real)
    filled = clamp(round(Int, fraction * BAR_WIDTH), 0, BAR_WIDTH)
    done, rest = "━"^filled, "─"^(BAR_WIDTH - filled)
    return styled"{success:$done}{shadow:$rest}"
end

"The time left at the rate so far, or `\"\"` before the first step and after the last."
time_left(fraction::Real, seconds::Real) = 0 < fraction < 1 ?
    "  ~$(format_seconds(seconds * (1 - fraction) / fraction)) left" :
    ""

"The fields of `row` as `name=value` pairs on one line, with numbers shortened."
function pairs_text(row)
    text = join(("$name=$(short_value(value))" for (name, value) in pairs(row)), ", ")
    return replace(text, r"\s" => " ")
end

short_value(x::AbstractFloat) = round(x; sigdigits = 3)
short_value(x) = x

## Log messages from targets, printed above the footer

"""
Formats log records like the console logger it replaces, and prints them
through a live display, so they appear above its footer instead of through it.
"""
struct LiveLogger <: Logging.AbstractLogger
    display::LiveDisplay
    console::Logging.ConsoleLogger # writes into `buffer`
    buffer::IOBuffer
end
function LiveLogger(d::LiveDisplay, parent::Logging.ConsoleLogger)
    buffer = IOBuffer()
    io = IOContext(
        buffer,
        :color => get(d.io, :color, false),
        :displaysize => displaysize(d.io),
    )
    console = Logging.ConsoleLogger(
        io,
        parent.min_level;
        meta_formatter = parent.meta_formatter,
        show_limited = parent.show_limited,
        right_justify = parent.right_justify,
    )
    return LiveLogger(d, console, buffer)
end

Logging.min_enabled_level(l::LiveLogger) = Logging.min_enabled_level(l.console)
Logging.shouldlog(l::LiveLogger, args...) = Logging.shouldlog(l.console, args...)
Logging.catch_exceptions(l::LiveLogger) = Logging.catch_exceptions(l.console)
function Logging.handle_message(l::LiveLogger, args...; kwargs...)
    lock(l.display.lock) do
        Logging.handle_message(l.console, args...; kwargs...)
        text = String(take!(l.buffer))
        isempty(text) || redraw!(l.display, chomp(text))
    end
    return nothing
end

"Run `f` with console log messages routed through `d` (other loggers are left alone)."
function with_display_logger(f, d::LiveDisplay)
    parent = ScopedValues.current_logger()
    parent isa Logging.ConsoleLogger || return f()
    return ScopedValues.with_logger(f, LiveLogger(d, parent))
end

@testitem "a live footer lists running jobs and counts the rest" begin
    using Archer: LiveDisplay, footer_lines, format_seconds
    d = LiveDisplay(IOBuffer(), 3; now = 100.0)
    push!(d.running, (key = "fit/a1", reason = :missing, started = 98.0))
    d.queued = 2
    d.done = 1
    lines = footer_lines(d, 104.0)
    @test endswith(lines[1], " fit/a1 (missing) 6.0s")
    @test lines[2] == "1/3 targets done · 1 running · 2 queued · 4.0s"
    # the spinner turns with time
    @test first(footer_lines(d, 104.0)[1]) != first(footer_lines(d, 104.1)[1])
    @test (format_seconds(75), format_seconds(3725)) == ("1m 15s", "1h 02m")
    # a small terminal: jobs that do not fit are counted, and no line wraps
    small = LiveDisplay(IOContext(IOBuffer(), :displaysize => (5, 30)), 9; now = 0.0)
    for i in 1:5
        push!(
            small.running,
            (key = "a_long_target_name_$i", reason = :missing, started = 0.0),
        )
    end
    lines = footer_lines(small, 1.0)
    @test length(lines) == 4
    @test lines[3] == "  … and 3 more running"
    @test all(l -> length(l) <= 29, lines)
end

@testitem "a job's nested lines show under it in the live footer" begin
    using Archer: LiveDisplay, footer_lines, set_nested!, running_place
    using Archer: LIVE_DISPLAY, CURRENT_JOB
    running(d, keys...) = foreach(
        k -> push!(d.running, (key = k, reason = :missing, started = 0.0)),
        keys,
    )
    d = LiveDisplay(IOContext(IOBuffer(), :displaysize => (10, 60)), 2; now = 0.0)
    running(d, "draws", "other")
    set_nested!(d, "draws", ["model A", "chain 1/2"])
    set_nested!(d, "gone", ["dropped"]) # not running
    @test !haskey(d.nested, "gone")
    lines = footer_lines(d, 1.0)
    @test endswith(lines[1], " draws (missing) 1.0s")
    @test lines[2:3] == ["    model A", "    chain 1/2"]
    @test endswith(lines[4], " other (missing) 1.0s")
    @test startswith(lines[5], "0/2 targets done")
    set_nested!(d, "draws", nothing)
    @test length(footer_lines(d, 1.0)) == 3
    # when they do not fit, nested lines are left out, not the jobs
    small = LiveDisplay(IOContext(IOBuffer(), :displaysize => (4, 60)), 2; now = 0.0)
    running(small, "draws", "other")
    set_nested!(small, "draws", ["model A", "chain 1/2"])
    lines = footer_lines(small, 1.0)
    @test length(lines) == 3 && !any(contains("model A"), lines)
    # the job running in a task, and in the tasks it starts
    @test running_place() === nothing
    Archer.with(LIVE_DISPLAY => d, CURRENT_JOB => "draws") do
        @test running_place() == (d, "draws")
        @test fetch(Threads.@spawn running_place()) == (d, "draws")
    end
    Archer.with(() -> (@test running_place() === nothing), CURRENT_JOB => "draws")
end

@testitem "the running jobs of a map expansion are grouped under a heading" begin
    using Archer: LiveDisplay, footer_lines, set_nested!
    function display(rows; sizes = Dict(:chain_a => 4))
        io = IOContext(IOBuffer(), :displaysize => (rows, 100))
        d = LiveDisplay(io, 6; now = 0.0, sizes)
        for (k, e) in (
                ("chain_1_a", :chain_a),
                ("tuning_b", :tuning),
                ("chain_2_a", :chain_a),
            )
            push!(d.running, (key = k, reason = :missing, started = 0.0))
            d.expansions[k] = e
        end
        d.expansion_done[:chain_a] = 1
        d.expansion_started[:chain_a] = -10.0 # an earlier job of the map started first
        set_nested!(d, "chain_2_a", ["model A"])
        return d
    end
    lines = footer_lines(display(20), 2.0)
    # 1 of 4 done, and the 2 running report nothing: a quarter. No time left, as
    # one target has not started. Then the time since the map's first target started.
    @test endswith(
        lines[1],
        " chain_a · 2 running  " * "━"^5 * "─"^15 * "  1/4 done   25%  12.0s",
    )
    @test lines[2:4] == ["    chain_1_a 2.0s", "    chain_2_a 2.0s", "        model A"]
    @test endswith(lines[5], " tuning_b (missing) 2.0s") # alone in its expansion
    @test startswith(lines[6], "0/6 targets done · 3 running")
    # without room for everything, a heading stands for its jobs
    lines = footer_lines(display(4), 2.0)
    @test length(lines) == 3
    @test endswith(lines[1], "  1/4 done   25%  12.0s")
    @test endswith(lines[2], " tuning_b (missing) 2.0s")
    # without the map's size, a plain heading
    lines = footer_lines(display(20; sizes = Dict{Symbol, Int}()), 2.0)
    @test endswith(lines[1], " chain_a · 2 running · 12.0s")
end

@testitem "a map's heading shows its progress, and the time left of its slowest target" begin
    using Archer: LiveDisplay, footer_lines, LIVE_DISPLAY, CURRENT_JOB
    function display(size)
        io = IOContext(IOBuffer(), :displaysize => (20, 120))
        d = LiveDisplay(io, 4; now = 0.0, sizes = Dict(:chain => size))
        for k in ("chain_1", "chain_2")
            push!(d.running, (key = k, reason = :missing, started = 0.0))
            d.expansions[k] = :chain
        end
        d.expansion_done[:chain] = 1
        reporter(k) = Archer.with(
            () -> progress_reporter(100),
            LIVE_DISPLAY => d,
            CURRENT_JOB => k,
        )
        fast, slow = reporter("chain_1"), reporter("chain_2")
        fast(1)
        slow(1)
        sleep(0.3) # a rate for each
        fast(50)
        slow(25)
        return d
    end
    heading(d) = String(first(footer_lines(d, 1.0)))
    # 1 done, then halfway and a quarter: (1 + 0.5 + 0.25) / 3 is 58%; all the
    # rest is running, so the time left is the slowest's: 3 times its time so far
    d = display(3)
    m = match(r"  1/3 done   58%  ~([0-9.]+)s left  [0-9.]+s$", heading(d))
    @test m !== nothing && 0.6 <= parse(Float64, only(m.captures)) < 5
    # a target not started yet: no time left
    @test endswith(heading(display(4)), "  1/4 done   44%  1.0s")
    # the last running target stays under its map's heading
    filter!(j -> j.key == "chain_2", d.running)
    d.expansion_done[:chain] = 2
    lines = String.(footer_lines(d, 1.0))
    @test occursin(" chain · 1 running  ", lines[1]) &&
        occursin("  2/3 done   75%  ~", lines[1])
    @test startswith(lines[2], "    chain_2 ")
end

@testitem "make_targets groups the running targets of a map" setup = [SourceFixtures] begin
    code = """
    p = @pipeline begin
        @map_targets(1:2) do k
            @target chain = (sleep(0.5); k)
        end
    end
    """
    mktempdir() do dir
        io = IOBuffer()
        build_source(code, dir; io, progress = :live, jobs = 2)
        out = String(take!(io))
        @test occursin(
            r" chain · 2 running  [━─]{20}  0/2 done +\d+%  [0-9.]+s\n\e\[2K    chain_1 [0-9.]+s\n\e\[2K    chain_2 ",
            out,
        )
    end
end

@testitem "progress lines: a bar, the count and the time left" begin
    using Archer: progress_text, pairs_text
    @test String(progress_text(50, 200, 2.0)) ==
        "━"^5 * "─"^15 * "   50/200   25%  ~6.0s left"
    @test endswith(String(progress_text(200, 200, 8.0)), "200/200  100%") # no time left
    @test pairs_text((acceptance = 0.81234, note = "a\nb")) == "acceptance=0.812, note=a b"
end

@testitem "a live display prints log lines above its footer" begin
    using Archer: LiveDisplay, redraw!, close!
    io = IOBuffer()
    d = LiveDisplay(io, 1; now = 0.0)
    push!(d.running, (key = "a", reason = :missing, started = 0.0))
    redraw!(d; now = 1.0)
    @test d.drawn == 2
    take!(io)
    # only the footer's lines are cleared, never the screen below them
    redraw!(d, "done"; now = 1.0)
    out = String(take!(io))
    @test startswith(out, "\r\e[A\e[2K\e[A\e[2K\e[2Kdone\n\e[2K")
    @test !occursin("\e[J", out)
    @test d.drawn == 2
    close!(d)
    @test String(take!(io)) == "\r\e[A\e[2K\e[A\e[2K\e[?25h"
    redraw!(d, "after") # a closed display prints plain lines
    @test String(take!(io)) == "after\n"
end

@testitem "make_targets shows a finished job once, with its reason" setup = [
    SourceFixtures,
] begin
    using Logging
    code = """
    p = assemble_pipeline(
        target(:a, () -> (@info "hello from a"; 1)),
        target(:b, a -> a + 1),
        target(:bad, () -> error("boom")),
    )
    """
    mktempdir() do dir
        io = IOBuffer()
        # log messages go through the footer instead of the console logger's stream
        with_logger(ConsoleLogger(devnull)) do
            build_source(code, dir; io, progress = :live, keep_going = true)
        end
        out = String(take!(io))
        @test occursin(r"✔ a [0-9.]+s \(missing\)", out)
        @test occursin("✖ bad: boom", out)
        @test occursin("hello from a", out)
        @test occursin("targets done", out) # the footer
        @test !occursin("▶", out)
        @test endswith(
            out,
            "\e[?25h" *
                "failures in this run:\n✖ bad: boom\n" *
                "summary: 2 built, 0 up to date, 1 errored, 0 blocked\n",
        )
        # the log file keeps every line
        log = read(joinpath(dir, "_targets", "log", "progress.log"), String)
        @test occursin("▶ a (missing)", log) && occursin(r"✔ a [0-9.]+s \(missing\)", log)
        # plain lines, in colour where the stream has it
        io = IOContext(IOBuffer(), :color => true)
        build_source(code, dir; io, progress = :lines, keep_going = true, force = true)
        out = String(take!(io.io))
        @test occursin("▶ a (forced)", out)
        @test occursin(r"\e\[32m✔ a [0-9.]+s \(forced\)\e\[39m", out)
        @test occursin(r"\e\[[0-9]+m✖ bad: boom", out)
        @test_throws "progress must be one of" build_source(code, dir; progress = :fancy)
    end
end

@testitem "custom BuildDisplay receives typed BuildEvents and lifecycle hooks" begin
    struct RecordingDisplay <: BuildDisplay
        events::Vector{BuildEvent}
        lines::Vector{String}
        started_keys::Vector{String}
        finished_keys::Vector{String}
        done_targets::Vector{Symbol}
        queued_total::Base.RefValue{Int}
        shown::Base.RefValue{Bool}
    end
    RecordingDisplay() = RecordingDisplay(
        BuildEvent[],
        String[],
        String[],
        String[],
        Symbol[],
        Ref(0),
        Ref(false),
    )
    Archer.showing(f, d::RecordingDisplay) = (d.shown[] = true; f())
    Archer.show_line(d::RecordingDisplay, line::AbstractString) = push!(d.lines, String(line))
    Archer.queued!(d::RecordingDisplay, n::Int) = (d.queued_total[] += n; nothing)
    Archer.started!(d::RecordingDisplay, job::Job) = push!(d.started_keys, job.key)
    Archer.finished!(d::RecordingDisplay, job::Job) = push!(d.finished_keys, job.key)
    Archer.target_done!(d::RecordingDisplay, t::Target) = push!(d.done_targets, t.name)
    Archer.on_event!(d::RecordingDisplay, ev::BuildEvent) = push!(d.events, ev)

    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = assemble_pipeline(target(:a, () -> 1), target(:b, a -> a + 1))
        d = RecordingDisplay()
        make_targets(p; store, root = dir, progress = d)
        @test d.shown[]
        @test d.queued_total[] == 2
        @test d.started_keys == ["a", "b"]
        @test d.finished_keys == ["a", "b"]
        @test d.done_targets == [:a, :b]
        statuses = [(e.key, e.status) for e in d.events]
        @test first(statuses) == ("", :run_started)
        @test last(statuses) == ("", :run_finished)
        @test ("a", :built) in statuses && ("b", :built) in statuses
        @test any(contains("summary: 2 built"), d.lines)
    end
end

@testitem "custom ProgressReporter and textwidth truncation in LiveDisplay" begin
    using Archer: LiveDisplay, attach_reporter!, detach_reporter!, footer_lines, fit_width, showing
    struct MockProgressReporter <: ProgressReporter
        frac::Float64
        left::Float64
        label::String
    end
    Archer.report_lines(r::MockProgressReporter, ::UInt64) = [r.label => "step $(round(Int, 100r.frac))%"]
    Archer.report_progress(r::MockProgressReporter, ::UInt64) = (; fraction = r.frac, left = r.left)

    io = IOContext(IOBuffer(), :displaysize => (20, 120))
    d = LiveDisplay(io, 2; now = 0.0, sizes = Dict(:m => 2))
    push!(d.running, (key = "m_1", reason = :missing, started = 0.0))
    push!(d.running, (key = "m_2", reason = :missing, started = 0.0))
    d.expansions["m_1"] = :m
    d.expansions["m_2"] = :m
    r1 = MockProgressReporter(0.5, 4.0, "opt")
    r2 = MockProgressReporter(0.25, 9.0, "opt")
    attach_reporter!(d, "m_1", r1)
    attach_reporter!(d, "m_2", r2)
    lines = String.(footer_lines(d, 1.0))
    @test occursin("38%", lines[1]) # (0.5 + 0.25) / 2 = 37.5% -> 38%
    @test occursin("~9.0s left", lines[1])
    @test occursin("step 50%", lines[2])
    detach_reporter!(d, "m_1", r1)
    lines2 = String.(footer_lines(d, 1.0))
    @test !occursin("step 50%", lines2[2])

    # fit_width respects display width (wide CJK characters have textwidth 2)
    wide = "漢字漢字漢字"
    cut = fit_width(wide, 6)
    @test textwidth(cut) <= 6 && endswith(cut, "…")
    @test textwidth(Archer.clip(collect(wide), 6) |> String) <= 6
    styled_line = Archer.@styled_str("{success:abcdefghi}")
    cut_styled = fit_width(styled_line, 5)
    @test textwidth(cut_styled) == 5 && endswith(String(cut_styled), "…")

    # showing cleanly stops and awaits the ticker task on close
    d2 = LiveDisplay(IOBuffer(), 1; now = 0.0)
    showing(d2) do
        @test d2.ticker !== nothing
        @test d2.timer !== nothing
    end
    @test d2.closed && d2.ticker === nothing && d2.timer === nothing
end
