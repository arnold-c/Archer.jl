## Reporting progress from a target
##
## `progress_reporter(total)` returns a callback for code that reports how far it has
## got through one, such as a sampler's `progress` keyword. A call records the
## position (and acceptance count) of the run, or of the chain the event names,
## in atomic integers: no lock and no allocation, so it can be called on every
## iteration. The live footer reads them on its own clock and shows them on the
## target's line. Without a live footer, a line is logged every tenth of the
## run instead: as the build logs its own lines when there is one (`BUILD_LOG`),
## else with `@info`.

const NO_COUNT = -1

"What one run, or one chain of a run, has reported so far."
mutable struct ReportSlot
    const chain::Union{Nothing, Int} # the events' `chain`, if they have one
    const started::UInt64            # `time_ns()` of the first event
    @atomic position::Int
    @atomic accepted::Int   # `NO_COUNT` until an event has `accepted_count`
    @atomic logged::Int     # tenths of the run logged so far
    @atomic extra::Any      # other fields of a recent event, or `nothing`
    @atomic next_extra::Int # the position from which the next event's fields are kept
end
ReportSlot(chain, started::UInt64) = ReportSlot(chain, started, 0, NO_COUNT, 0, nothing, 0)

"""
The callback [`progress_reporter`](@ref) returns. It is called with an event, maps
it with `map`, and records it in the slot of the event's chain.
"""
mutable struct TargetReporter{F} <: ProgressReporter
    const total::Union{Nothing, Int}
    const map::F
    const label::Union{Nothing, String}
    const key::Union{Nothing, String} # the job it reports for, if any
    const footer::Bool # whether a live footer shows it (else it logs)
    const log::Union{Nothing, Function} # how the build logs a line, or `nothing`
    const lock::ReentrantLock # held while a slot is added
    @atomic slots::Vector{ReportSlot} # replaced, never changed, when a chain first reports
    @atomic failed::Bool
end

"""
    progress_reporter(total = nothing; label = nothing)
    progress_reporter(f, total = nothing; label = nothing)

A callback for code that reports its progress through one, such as an MCMC
sampler's `progress` keyword, that shows that progress on the running target's
line in `make_targets`'s live footer: a bar, the position out of `total`, the
percentage, the time left at the rate so far, and diagnostics:

```julia
@target chain = run_chain(problem, priors, k; iterations, progress = progress_reporter(iterations))
```

```
⠹ chain_1 (missing) 12.3s  ━━━━━───────────────  1200/5000   24%  ~38s left  acceptance=0.231
```

The callback takes a position, or a `NamedTuple` event with these fields:

- `iteration` or `position`: how far the run has got (required);
- `accepted_count`: accepted proposals so far, shown as `acceptance`, the rate;
- `chain`: the chain the event is about, so that a run of several chains shows
  a line per chain under the target;
- anything else is shown as `name=value`, from an event kept every 0.5% of the
  run (every 100 events without a `total`).

To report events of another shape, pass `f`, which maps an event to one of
these, or to `nothing` to skip it. Without `total`, the position and time so
far are shown instead of a bar.

A keyword argument whose value is a `progress_reporter` call (as `progress` above)
is left out of the target's hash, like other code that only shows progress, so
adding or removing it rebuilds nothing; only a target it makes depend on another
target for the first time rebuilds.

Recording an event takes no lock and allocates nothing unless it has extra
fields, so the callback can be called on every iteration. Without a live footer,
a line is logged every tenth of a run with a `total` instead: in a build with
`progress = :lines` or outside a terminal, among the build's own lines (to its
`io` and its `log/progress.log`); on another process or outside a build, with
`@info`. If
reporting ever fails, the error is logged once and the callback does nothing
from then on: it never throws into the code it is called from.
"""
function progress_reporter(f, total::Union{Nothing, Integer} = nothing; label = nothing)
    place = running_place()
    key = place === nothing ? CURRENT_JOB[] : last(place)
    r = TargetReporter(
        total === nothing ? nothing : Int(total),
        f,
        label === nothing ? nothing : string(label),
        key,
        place !== nothing,
        BUILD_LOG[],
        ReentrantLock(),
        ReportSlot[],
        false,
    )
    place === nothing || attach_reporter!(first(place), last(place), r)
    return r
end
progress_reporter(total::Union{Nothing, Integer} = nothing; label = nothing) = progress_reporter(
    identity,
    total;
    label,
)

function (r::TargetReporter)(event)
    (@atomic :monotonic r.failed) && return nothing
    mapped = map_event(r, event)
    mapped === nothing || record!(r, mapped)
    return nothing
end

map_event(::TargetReporter{typeof(identity)}, event) = event
function map_event(r::TargetReporter, event)
    try
        return r.map(event)
    catch exception
        return fail!(r, exception, catch_backtrace())
    end
end

"Record `event` in its chain's slot; it says how far the run has got, and maybe more."
function record!(r::TargetReporter, event)
    position = event_position(event)
    position === nothing &&
        return fail!(
            r,
            ArgumentError(
                "an event must be a position or have a field `iteration` or `position`, " *
                    "got `$(repr(event))`",
            ),
        )
    slot = slot_for(r, event_chain(event))
    @atomic :monotonic slot.position = position
    accepted = event_accepted(event)
    accepted === nothing || (@atomic :monotonic slot.accepted = accepted)
    keep_extra!(r, slot, event_extra(event), position)
    r.footer || log_progress!(r, slot, position)
    return nothing
end

const EVENT_FIELDS = (:iteration, :position, :chain, :accepted_count)

event_position(position::Integer) = Int(position)
event_position(event::NamedTuple) = hasproperty(event, :iteration) ?
    Int(event.iteration) :
    hasproperty(event, :position) ? Int(event.position) : nothing
event_position(event) = nothing

event_chain(event::NamedTuple) = hasproperty(event, :chain) ? Int(event.chain) : nothing
event_chain(event) = nothing

event_accepted(event::NamedTuple) = hasproperty(event, :accepted_count) ?
    Int(event.accepted_count) :
    nothing
event_accepted(event) = nothing

event_extra(event::NamedTuple) = Base.structdiff(event, NamedTuple{EVENT_FIELDS})
event_extra(event) = (;)

"Keep the event's other fields, from one event in every 0.5% of the run."
keep_extra!(::TargetReporter, ::ReportSlot, ::@NamedTuple{}, ::Int) = nothing
function keep_extra!(r::TargetReporter, slot::ReportSlot, extra::NamedTuple, position::Int)
    position < (@atomic :monotonic slot.next_extra) && return nothing
    @atomic :monotonic slot.extra = extra
    step = r.total === nothing ? 100 : max(cld(r.total, 200), 1)
    @atomic :monotonic slot.next_extra = position + step
    return nothing
end

"The slot of `chain`, added the first time the chain reports."
function slot_for(r::TargetReporter, chain::Union{Nothing, Int})
    for slot in @atomic :acquire r.slots
        slot.chain == chain && return slot
    end
    return lock(r.lock) do
        slots = @atomic :acquire r.slots
        i = findfirst(s -> s.chain == chain, slots)
        i === nothing || return slots[i]
        slot = ReportSlot(chain, time_ns())
        @atomic :release r.slots = [slots; slot]
        return slot
    end
end

"""
Log a line when a run with a `total` reaches another tenth of it: among the
build's own lines if there is a build, else with `@info`.
"""
function log_progress!(r::TargetReporter, slot::ReportSlot, position::Int)
    r.total === nothing && return nothing
    tenths = r.total == 0 ? 10 : clamp(10 * position ÷ r.total, 0, 10)
    logged = @atomic :monotonic slot.logged
    tenths > logged || return nothing
    (@atomicreplace slot.logged logged => tenths).success || return nothing
    who = join(filter(!isnothing, (r.key, r.label, chain_label(slot))), " ")
    line = "$(isempty(who) ? "progress" : who): " * String(slot_text(r, slot, time_ns()))
    r.log === nothing && (@info line; return nothing)
    try
        r.log(line)
    catch exception
        fail!(r, exception, catch_backtrace())
    end
    return nothing
end

function fail!(r::TargetReporter, exception, backtrace = nothing)
    (@atomicswap r.failed = true) && return nothing
    @error "Reporting progress failed; the run continues without it." exception = (
        exception,
        something(backtrace, Base.backtrace()),
    )
    return nothing
end

## What the footer shows

chain_label(slot::ReportSlot) = slot.chain === nothing ? nothing : "chain $(slot.chain)"

"""
    report_lines(r::TargetReporter, now) -> Vector{Pair}

`label => text` for each run or chain `r` has reported, for the footer.
`now` is a `time_ns()` reading.
"""
report_lines(r::TargetReporter, now::UInt64) = Pair{Any, Any}[
    something(r.label, chain_label(slot), Some(nothing)) => slot_text(r, slot, now)
    for slot in @atomic(:acquire, r.slots)
]

function report_progress_samples(r::TargetReporter, now::UInt64)
    samples = @NamedTuple{fraction::Float64, left::Union{Nothing, Float64}}[]
    r.total === nothing && return samples
    for slot in @atomic(:acquire, r.slots)
        position = @atomic :monotonic slot.position
        fraction = r.total == 0 ? 1.0 : clamp(position / r.total, 0.0, 1.0)
        seconds = (max(now, slot.started) - slot.started) / 1.0e9
        push!(samples, (; fraction, left = fraction <= 0 ? nothing : seconds * (1 - fraction) / fraction))
    end
    return samples
end

function report_progress(r::TargetReporter, now::UInt64)
    return combine_progress_samples(report_progress_samples(r, now))
end

function combine_progress_samples(samples)
    isempty(samples) && return nothing
    fraction = sum(s -> s.fraction, samples; init = 0.0) / length(samples)
    left = any(s -> s.left === nothing, samples) ?
        nothing :
        maximum(s -> s.left::Float64, samples)
    return (; fraction, left)
end

"""
    report_lines(reporters, now) -> Vector{Pair}

`label => text` for each run or chain the `reporters` of a job have reported,
for the footer. `now` is a `time_ns()` reading.
"""
function report_lines(reporters, now::UInt64)
    out = Pair{Any, Any}[]
    for r in reporters
        append!(out, report_lines(r, now))
    end
    return out
end

"""
    report_progress(reporters, now) -> Union{Nothing, @NamedTuple{fraction, left}}

How far a job has got, from its `reporters`: the mean fraction done of the runs
or chains that report progress, and the seconds left of the slowest (`nothing`
while one has not reported a step), or `nothing` if none reports progress.
`now` is a `time_ns()` reading.
"""
function report_progress(reporters, now::UInt64)
    samples = @NamedTuple{fraction::Float64, left::Union{Nothing, Float64}}[]
    for r in reporters
        append!(samples, report_progress_samples(r, now))
    end
    return combine_progress_samples(samples)
end

"The progress of `slot`: a bar, or the position and time so far, then its diagnostics."
function slot_text(r::TargetReporter, slot::ReportSlot, now::UInt64)
    position = @atomic :monotonic slot.position
    seconds = (max(now, slot.started) - slot.started) / 1.0e9
    text = r.total === nothing ?
        "$position  $(format_seconds(seconds))" :
        progress_text(position, r.total, seconds)
    diagnostics = pairs_text(slot_diagnostics(slot, position))
    return isempty(diagnostics) ? text : text * "  " * diagnostics
end

function slot_diagnostics(slot::ReportSlot, position::Int)
    accepted = @atomic :monotonic slot.accepted
    rate = accepted == NO_COUNT || position <= 0 ?
        (;) :
        (; acceptance = accepted / position)
    extra = @atomic :monotonic slot.extra
    return extra === nothing ? rate : merge(rate, extra)
end

@testitem "progress_reporter shows a run on its target's line, and chains under it" begin
    using Archer: LiveDisplay, footer_lines, LIVE_DISPLAY, CURRENT_JOB
    d = LiveDisplay(IOContext(IOBuffer(), :displaysize => (20, 200)), 2; now = 0.0)
    foreach(
        k -> push!(d.running, (key = k, reason = :missing, started = 0.0)),
        ("chain_1", "tuning"),
    )
    one, pilot = Archer.with(LIVE_DISPLAY => d, CURRENT_JOB => "chain_1") do
        progress_reporter(200), Archer.with(() -> progress_reporter(100), CURRENT_JOB => "tuning")
    end
    for i in 1:50
        one((; iteration = i, accepted_count = i ÷ 4, chain = 1))
    end
    for c in 1:2, i in 1:(10c)
        pilot((; iteration = i, chain = c, step_size = 0.123456))
    end
    lines = String.(footer_lines(d, 1.0))
    # one run: on the target's own line
    @test occursin(
        r"chain_1 \(missing\) 1\.0s  ━{5}─{15}   50/200   25%  ~.+ left  acceptance=0.24$",
        lines[1],
    )
    # several chains: a line each under the target, with their other fields
    @test endswith(lines[2], "tuning (missing) 1.0s")
    @test startswith(lines[3], "    chain 1  ━━─") && endswith(lines[3], "step_size=0.123")
    @test occursin("20/100   20%", lines[4])
    @test startswith(lines[5], "0/2 targets done")
    # nothing shown once the job finishes, and a job that is not running is ignored
    delete!(d.reporters, "chain_1")
    @test !any(contains("50/200"), String.(footer_lines(d, 1.0)))
    Archer.with(() -> progress_reporter(10), LIVE_DISPLAY => d, CURRENT_JOB => "other")
    @test !haskey(d.reporters, "other")
end

@testitem "progress_reporter records an event without allocating" begin
    using Archer: LiveDisplay, LIVE_DISPLAY, CURRENT_JOB
    d = LiveDisplay(IOBuffer(), 1; now = 0.0)
    push!(d.running, (key = "chain_1", reason = :missing, started = 0.0))
    r = Archer.with(() -> progress_reporter(10^6), LIVE_DISPLAY => d, CURRENT_JOB => "chain_1")
    event(r, i) = r((; iteration = i, accepted_count = i ÷ 2, chain = 1))
    position(r, i) = r(i)
    allocations(f, r, i) = @allocated f(r, i)
    event(r, 1) # the first event of a chain adds its slot
    position(r, 1)
    @test allocations(event, r, 2) == 0
    @test allocations(position, r, 2) == 0
end

@testitem "progress_reporter logs every tenth of a run without a live footer" begin
    using Archer: CURRENT_JOB
    using Test: TestLogger
    logger = TestLogger()
    Archer.ScopedValues.with_logger(logger) do
        Archer.with(CURRENT_JOB => "chain_1") do
            r = progress_reporter(1000)
            foreach(i -> r((; iteration = i, chain = 1)), 1:1000)
        end
    end
    messages = [String(l.message) for l in logger.logs]
    @test length(messages) == 10
    @test startswith(messages[1], "chain_1 chain 1: ") &&
        occursin("100/1000   10%", messages[1])
    @test occursin("1000/1000  100%", messages[10])
end

@testitem "progress_reporter logs among the build's lines when there is a build" begin
    using Archer: CURRENT_JOB, BUILD_LOG
    lines = String[]
    report_all(r) = foreach(i -> r((; iteration = i)), 1:100)
    # with a build, its lines go where the build logs its own, never to @info
    @test_logs Archer.with(CURRENT_JOB => "chain_1", BUILD_LOG => (l -> push!(lines, l))) do
        report_all(progress_reporter(100))
    end
    @test length(lines) == 10 && startswith(lines[1], "chain_1: ")
    # a build that cannot take the line does not stop the run
    failing(l) = error("the log is closed")
    @test_logs (:error, r"Reporting progress failed") Archer.with(BUILD_LOG => failing) do
        report_all(progress_reporter(100))
    end
end

@testitem "make_targets with plain lines logs a target's progress with them" setup = [
    SourceFixtures,
] begin
    using Test: TestLogger
    code = """
    function sample(progress)
        foreach(i -> progress((; iteration = i, accepted_count = i ÷ 2)), 1:20)
        return 20
    end
    p = assemble_pipeline(target(:draws, () -> sample(progress_reporter(20))))
    """
    mktempdir() do dir
        io = IOBuffer()
        logger = TestLogger()
        Archer.ScopedValues.with_logger(logger) do
            build_source(code, dir; io, progress = :lines)
        end
        out = String(take!(io))
        @test occursin(r"▶ draws \(missing\)\ndraws: [━─]{20} +2/20 +10%", out)
        @test occursin(r"draws: [━─]{20} +20/20  100%  acceptance=0.5\n✔ draws", out)
        log = read(joinpath(dir, "_targets", "log", "progress.log"), String)
        @test count("draws: ", log) == 10
        @test !any(l -> startswith(string(l.message), "draws: "), logger.logs)
        # with the build's output sent nowhere, so are they
        build_source(code, dir; io = devnull, progress = :lines, force = true)
        @test !any(l -> startswith(string(l.message), "draws: "), logger.logs)
    end
end

@testitem "progress_reporter never throws into the code that calls it" begin
    bad_event = progress_reporter(10)
    @test_logs (:error, r"Reporting progress failed") bad_event((; foo = 1))
    @test_logs bad_event((; iteration = 1)) # quiet from then on
    bad_map = progress_reporter(e -> error("boom"), 10)
    @test_logs (:error, r"Reporting progress failed") bad_map(1)
    # a map can skip events, or reshape them
    skipping = progress_reporter(e -> nothing, 10)
    @test_logs skipping(1)
    @test isempty(@atomic skipping.slots)
    reshaped = progress_reporter(e -> (; position = e.step), 10)
    reshaped((; step = 3))
    slot = only(@atomic reshaped.slots)
    @test (@atomic slot.position) == 3
end

@testitem "make_targets shows what a target reports on its line" setup = [SourceFixtures] begin
    code = """
    function sample(progress)
        for i in 1:20
            sleep(0.03)
            progress((; iteration = i, accepted_count = i ÷ 2))
        end
        return 20
    end
    p = assemble_pipeline(target(:draws, () -> sample(progress_reporter(20))))
    """
    mktempdir() do dir
        io = IOContext(IOBuffer(), :displaysize => (24, 120))
        build_source(code, dir; io, progress = :live)
        @test occursin(
            r"draws \(missing\) [0-9.]+s  [━─]{20} +\d+/20 .+acceptance=",
            String(take!(io.io)),
        )
    end
end
