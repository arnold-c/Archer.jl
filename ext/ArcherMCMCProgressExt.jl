module ArcherMCMCProgressExt

# A backend for MCMCProgress.jl that draws a run under the target that started
# it, in `tar_make`'s live footer, built only on MCMCProgress's documented
# backend interface. MCMCProgress calls `setup` in the task that starts the run
# (a target's), and `refresh` and `teardown` from its own refresh task, which
# only hands finished lines to the footer: Archer's ticker draws them.

using Archer: Archer, LiveDisplay, format_seconds, running_place, set_nested!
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

Draws a run under the target that started it in `tar_make`'s live footer.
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

"The backend `tar_mcmc_backend` returns."
function mcmc_backend(footer::Bool, fallback)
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
            "$(join(repr.(Archer.MCMC_FALLBACKS), ", ")), got `$(repr(name))`",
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
        set_nested!(r.display, r.key, run_lines(snapshot, time_ns()))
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

"Remove the run's lines from the footer; never throws."
function clear_lines(r::FooterRun)
    try
        set_nested!(r.display, r.key, nothing)
    catch
    end
    return nothing
end

refresh(::Hidden, snapshot) = nothing
teardown(::Hidden, snapshot) = nothing

## The lines of a run

const BAR_WIDTH = 20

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

phase_name_width(chain) = isempty(chain.phases) ? 0 : textwidth(last(chain.phases).name)

function chain_line(chain, n::Int, width::Int, now::UInt64)
    label = "chain $(chain.index)/$n"
    chain.outcome === nothing || return "$label  $(chain.outcome)"
    isempty(chain.phases) && return "$label  starting"
    phase = last(chain.phases)
    name = rpad(phase.name, width)
    phase.closed === nothing || return "$label  $name  done"
    seconds = (max(now, phase.opened) - phase.opened) / 1.0e9
    return "$label  $name  " * progress_text(phase.kind, phase.position, seconds)
end

"A bar, the position, and an estimate of the time left, for a phase of known length."
function progress_text(kind::Determinate, position::Int, seconds::Real)
    total = kind.total
    fraction = total == 0 ? 1.0 : position / total
    count = lpad("$position/$total", 2 * ndigits(total) + 1)
    percent = lpad("$(round(Int, 100 * fraction))%", 4)
    return bar(fraction) * "  $count  $percent" * time_left(fraction, seconds)
end
progress_text(
    ::Counting,
    position::Int,
    seconds::Real,
) = "$position  $(format_seconds(seconds))"
progress_text(::Binary, ::Int, seconds::Real) = format_seconds(seconds)

"A bar `fraction` full, readable without colour too."
function bar(fraction::Real)
    filled = clamp(round(Int, fraction * BAR_WIDTH), 0, BAR_WIDTH)
    done, rest = "━"^filled, "─"^(BAR_WIDTH - filled)
    return styled"{success:$done}{shadow:$rest}"
end

"The time left at the rate so far, or nothing before the first step and after the last."
time_left(fraction::Real, seconds::Real) = 0 < fraction < 1 ?
    "  ~$(format_seconds(seconds * (1 - fraction) / fraction)) left" :
    ""

"A chain's diagnostics as `name=value` pairs, or `\"\"` when it has none."
diagnostics_text(::Nothing, ::Int) = ""
function diagnostics_text(rows, index::Int)
    text = join(("$name=$(short(value))" for (name, value) in pairs(rows[index])), ", ")
    return replace(text, r"\s" => " ")
end

short(x::AbstractFloat) = round(x; sigdigits = 3)
short(x) = x

end
