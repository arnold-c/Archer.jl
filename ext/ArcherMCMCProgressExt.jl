module ArcherMCMCProgressExt

# A backend for MCMCProgress.jl that draws a run under the target that started
# it, in `make_targets`'s live footer, built only on MCMCProgress's documented
# backend interface. MCMCProgress calls `setup` in the task that starts the run
# (a target's), and `refresh` and `teardown` from its own refresh task, which
# only hands finished lines to the footer: Archer's ticker draws them.

using Archer: Archer, LiveDisplay, format_seconds, running_place, set_nested!, set_status!
using MCMCProgress:
    MCMCProgress,
    AbstractBackend,
    Binary,
    Counting,
    Determinate,
    PlainTextBackend,
    ProgressLoggingBackend,
    TermBackend
import MCMCProgress: backend_package, is_loaded, refresh, setup, teardown
using StyledStrings: @styled_str

"""
    FooterBackend(fallback)

Draws a run under the target that started it in `make_targets`'s live footer.
Anywhere else, `fallback` (a backend, or `nothing` for no display) shows it.
"""
struct FooterBackend{B <: Union{Nothing, AbstractBackend}} <: AbstractBackend
    fallback::B
end

# Before a run, MCMCProgress checks that a backend's package is loaded. Only
# the fallback can need one.
backend_package(b::FooterBackend) = b.fallback === nothing ?
    nothing :
    backend_package(b.fallback)
is_loaded(b::FooterBackend) = b.fallback === nothing || is_loaded(b.fallback)

"The backend `mcmc_progress_reporter` returns."
function reporter_backend(footer::Bool, fallback)
    b = fallback_backend(fallback)
    b === nothing ||
        is_loaded(b) ||
        throw(ArgumentError(
            "MCMC progress shown by $(repr(fallback)) needs `using $(backend_package(b))` first",
        ))
    footer && return FooterBackend(b)
    return b === nothing ? () : b
end

fallback_backend(b::Union{Nothing, AbstractBackend}) = b
function fallback_backend(name::AbstractString)
    name == "plain" && return PlainTextBackend()
    name == "term" && return TermBackend()
    name == "logging" && return ProgressLoggingBackend()
    name == "none" && return nothing
    throw(ArgumentError(
        "fallback must be a backend or one of " *
            "$(join(repr.(Archer.MCMC_REPORTER_FALLBACKS), ", ")), got `$(repr(name))`",
    ))
end

## The handles `setup` returns

"""
A run drawn under job `key` of a live display, until drawing it fails.
MCMCProgress calls a handle from one task at a time, so `failed` needs no lock.
"""
mutable struct FooterRun
    const display::LiveDisplay
    const key::String
    failed::Bool
end
FooterRun(display::LiveDisplay, key::String) = FooterRun(display, key, false)

"A run shown nowhere: outside the live footer, without a fallback."
struct Hidden end

function setup(b::FooterBackend, snapshot)
    place = running_place()
    place === nothing || return FooterRun(place...)
    return b.fallback === nothing ? Hidden() : setup(b.fallback, snapshot)
end

# A failure to draw must not fail the run: MCMCProgress would rethrow it when
# the run ends, losing the sampler's result. Log it once and stop drawing.
function refresh(r::FooterRun, snapshot)
    r.failed && return nothing
    try
        draw!(r, snapshot, time_ns())
    catch exception
        r.failed = true
        @error "Drawing an MCMC run in the footer failed; the run continues without it." exception = (
            exception,
            catch_backtrace(),
        )
        clear_lines(r)
    end
    return nothing
end
teardown(r::FooterRun, snapshot) = clear_lines(r)

"""
Show the run in the footer: a run of one chain on its target's line, since the
target names it (as when each chain is its own target), else under it.
"""
function draw!(r::FooterRun, snapshot, now::UInt64)
    if length(snapshot.chains) == 1
        set_status!(r.display, r.key, single_chain_text(snapshot, now))
    else
        set_nested!(r.display, r.key, run_lines(snapshot, now))
    end
    return nothing
end

"Remove the run from the footer; never throws."
function clear_lines(r::FooterRun)
    try
        set_status!(r.display, r.key, nothing)
        set_nested!(r.display, r.key, nothing)
    catch
    end
    return nothing
end

refresh(::Hidden, snapshot) = nothing
teardown(::Hidden, snapshot) = nothing

## The lines of a run

"""
    run_lines(snapshot, now)

The run's label, then a line per chain, each followed by the chain's
diagnostics if it has any. `now` is a `time_ns()` reading.
"""
function run_lines(snapshot, now::UInt64)
    n = length(snapshot.chains)
    width = maximum(c -> phase_name_width(c), snapshot.chains; init = 0)
    lines = AbstractString[styled"{bold:$(snapshot.label)}"]
    for chain in snapshot.chains
        push!(lines, chain_line(chain, n, width, now))
        text = diagnostics_text(snapshot.diagnostics, chain.index)
        isempty(text) || push!(lines, "  " * text)
    end
    return lines
end

"The phase, progress and diagnostics of a run's only chain, on one line."
function single_chain_text(snapshot, now::UInt64)
    chain = only(snapshot.chains)
    text = chain_text(chain, 0, now)
    diagnostics = diagnostics_text(snapshot.diagnostics, chain.index)
    return isempty(diagnostics) ? text : text * "  " * diagnostics
end

phase_name_width(chain) = isempty(chain.phases) ? 0 : textwidth(last(chain.phases).name)

chain_line(chain, n::Int, width::Int, now::UInt64) = "chain $(chain.index)/$n  " *
    chain_text(chain, width, now)

"How far a chain has got: its phase (padded to `width`) and its progress in it."
function chain_text(chain, width::Int, now::UInt64)
    chain.outcome === nothing || return string(chain.outcome)
    isempty(chain.phases) && return "starting"
    phase = last(chain.phases)
    name = rpad(phase.name, width)
    phase.closed === nothing || return "$name  done"
    seconds = (max(now, phase.opened) - phase.opened) / 1.0e9
    return "$name  " * progress_text(phase.kind, phase.position, seconds)
end

"A bar, the position, and an estimate of the time left, for a phase of known length."
progress_text(kind::Determinate, position::Int, seconds::Real) = Archer.progress_text(
    position,
    kind.total,
    seconds,
)
progress_text(
    ::Counting,
    position::Int,
    seconds::Real,
) = "$position  $(format_seconds(seconds))"
progress_text(::Binary, ::Int, seconds::Real) = format_seconds(seconds)

"A chain's diagnostics as `name=value` pairs, or `\"\"` when it has none."
diagnostics_text(::Nothing, ::Int) = ""
diagnostics_text(rows, index::Int) = Archer.pairs_text(rows[index])

end
