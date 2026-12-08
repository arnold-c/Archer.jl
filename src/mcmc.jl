## Showing MCMC runs from targets
##
## MCMCProgress.jl reports the progress of a sampler to a backend chosen by the
## code that samples. ArcherMCMCProgressExt adds a backend that draws a run under
## the target that started it, in `tar_make`'s live footer, and hands the run to
## another backend anywhere else. `tar_mcmc_reporter` builds it, by default from
## Archer's preferences.

const MCMC_REPORTER_FALLBACKS = ("plain", "term", "logging", "none")

"""
    tar_mcmc_reporter(; footer = true, fallback = "plain")

Show the progress of MCMC samplers that run in targets: the
[MCMCProgress.jl](https://github.com/JuliaBayes/MCMCProgress.jl) backend to give
them, as in `progress(f; label, nchains, backend = tar_mcmc_reporter())`. It only
shows progress and never changes what a sampler returns. Requires
`using MCMCProgress`.

With `footer = true`, a run started by a target while [`tar_make`](@ref) shows
its live footer is drawn under that target: the run's label, then a line per
chain with its phase, a bar, its position, and an estimate of the time left in
the phase, and the chain's diagnostics if the run has any. A run of one chain,
as when each chain is its own target, goes on the target's own line instead.
When the footer has no room for them, only the targets are shown. Anywhere else (with
`progress = :lines`, outside a terminal, on another process, or outside a build)
the run is shown by `fallback`: `"plain"` (MCMCProgress's `PlainTextBackend`),
`"term"` (`TermBackend`, which needs `using Term`), `"logging"`
(`ProgressLoggingBackend`, which needs `using ProgressLogging, TerminalLoggers`),
`"none"`, or a backend. With `footer = false`, `fallback` always shows the run.

Passed as a keyword argument (`backend = tar_mcmc_reporter()`), it is left out of
the target's hash, as MCMCProgress's own backends are, so adding it rebuilds
nothing.

When not given, `footer` and `fallback` are the `mcmc_reporter_footer` and
`mcmc_reporter` preferences of Archer. Set them for a project in
`LocalPreferences.toml`:

```toml
[Archer]
mcmc_reporter = "term"        # how runs are shown outside the live footer
mcmc_reporter_footer = true   # draw runs under their target in the live footer
```
"""
function tar_mcmc_reporter(;
    footer::Bool = mcmc_reporter_footer_preference(),
    fallback = mcmc_reporter_preference(),
)
    ext = Base.get_extension(@__MODULE__, :ArcherMCMCProgressExt)
    ext === nothing &&
        error("tar_mcmc_reporter needs MCMCProgress.jl: run `using MCMCProgress` first")
    return ext.reporter_backend(footer, fallback)
end

"The `mcmc_reporter` preference of Archer: how MCMC runs are shown outside the live footer."
function mcmc_reporter_preference()
    name = Preferences.load_preference(@__MODULE__, "mcmc_reporter", "plain")
    name in MCMC_REPORTER_FALLBACKS && return name
    throw(ArgumentError(
        "the `mcmc_reporter` preference of Archer must be one of " *
            "$(join(repr.(MCMC_REPORTER_FALLBACKS), ", ")), got `$(repr(name))`",
    ))
end

"The `mcmc_reporter_footer` preference of Archer: whether MCMC runs are drawn in the live footer."
function mcmc_reporter_footer_preference()
    footer = Preferences.load_preference(@__MODULE__, "mcmc_reporter_footer", true)
    footer isa Bool && return footer
    throw(ArgumentError(
        "the `mcmc_reporter_footer` preference of Archer must be `true` or `false`, " *
            "got `$(repr(footer))`",
    ))
end

@testitem "tar_mcmc_reporter draws a run under its target in the live footer" begin
    using MCMCProgress
    using Archer: LiveDisplay, LIVE_DISPLAY, CURRENT_JOB
    d = LiveDisplay(IOContext(IOBuffer(), :displaysize => (20, 100)), 1; now = 0.0)
    push!(d.running, (key = "draws", reason = :missing, started = 0.0))
    backend = tar_mcmc_reporter(; footer = true, fallback = "none")
    diagnostics() = [(acceptance = 0.8123,), (;)]
    seen = Archer.with(LIVE_DISPLAY => d, CURRENT_JOB => "draws") do
        progress(; label = "model A", nchains = 2, backend, diagnostics) do run
            phases = [
                open_phase!(chain_at(run, c), "Sampling", Determinate(200))
                for c in 1:2
            ]
            advance!(phases[1], 50)
            advance!(phases[2], 100)
            sleep(0.35) # a few of MCMCProgress's refreshes
            lock(() -> String.(d.nested["draws"]), d.lock)
        end
    end
    @test seen[1] == "model A"
    @test startswith(seen[2], "chain 1/2  Sampling  " * "━"^5 * "─"^15)
    @test occursin("   50/200   25%  ~", seen[2]) && endswith(seen[2], " left")
    @test seen[3] == "  acceptance=0.812" # chain 2 has no diagnostics
    @test occursin("  100/200   50%  ~", seen[4])
    @test length(seen) == 4
    @test !haskey(d.nested, "draws") # gone when the run ends

    # anywhere else, the fallback shows the run
    io = IOBuffer()
    backend = tar_mcmc_reporter(; fallback = PlainTextBackend(io))
    progress(; label = "model B", nchains = 1, backend) do run
        p = open_phase!(chain_at(run, 1), "Sampling", Determinate(10))
        advance!(p, 10)
        close_phase!(p)
    end
    @test occursin("[model B] chain 1/1", String(take!(io)))
end

@testitem "a run of one chain goes on its target's line" begin
    using MCMCProgress
    using Archer: LiveDisplay, LIVE_DISPLAY, CURRENT_JOB, footer_lines
    d = LiveDisplay(IOContext(IOBuffer(), :displaysize => (20, 120)), 1; now = 0.0)
    push!(d.running, (key = "chain_1", reason = :missing, started = 0.0))
    backend = tar_mcmc_reporter(; fallback = "none")
    diagnostics() = [(acceptance = 0.25,)]
    lines = Archer.with(LIVE_DISPLAY => d, CURRENT_JOB => "chain_1") do
        progress(; label = "chain 1", nchains = 1, backend, diagnostics) do run
            p = open_phase!(chain_at(run, 1), "Sampling", Determinate(200))
            advance!(p, 50)
            sleep(0.35) # a few of MCMCProgress's refreshes
            String.(footer_lines(d, 1.0))
        end
    end
    @test length(lines) == 2 # the target's line and the counter: nothing nested
    @test occursin(
        r"chain_1 \(missing\) 1\.0s  Sampling  ━{5}─{15}   50/200   25%  ~.+ left  acceptance=0\.25$",
        lines[1],
    )
    @test !haskey(d.statuses, "chain_1") # gone when the run ends
end

@testitem "a run whose footer lines fail to draw goes on without them" begin
    using MCMCProgress
    using Archer: LiveDisplay
    ext = Base.get_extension(Archer, :ArcherMCMCProgressExt)
    d = LiveDisplay(IOBuffer(), 1; now = 0.0)
    push!(d.running, (key = "draws", reason = :missing, started = 0.0))
    run = ext.FooterRun(d, "draws")
    Archer.set_nested!(d, "draws", ["stale"])
    # a snapshot it cannot draw: logged, not thrown, and its lines removed
    @test_logs (:error, r"the run continues without it") ext.refresh(run, :not_a_snapshot)
    @test run.failed && !haskey(d.nested, "draws")
    @test_logs ext.refresh(run, :not_a_snapshot) # quiet from then on
    @test ext.teardown(run, :not_a_snapshot) === nothing
end

@testitem "tar_mcmc_reporter is chosen by preferences or arguments" begin
    using MCMCProgress
    footer = tar_mcmc_reporter() # the defaults: in the footer, else plain text
    @test nameof(typeof(footer)) == :FooterBackend
    @test footer.fallback isa PlainTextBackend
    @test tar_mcmc_reporter(; footer = false) isa PlainTextBackend
    @test tar_mcmc_reporter(; footer = false, fallback = "none") == ()
    @test tar_mcmc_reporter(; fallback = "none").fallback === nothing
    @test_throws "one of \"plain\"" tar_mcmc_reporter(; fallback = "fancy")
    @test_throws "needs `using Term` first" tar_mcmc_reporter(; fallback = "term")
end

@testitem "tar_make draws a target's MCMC run under it" setup = [SourceFixtures] begin
    code = """
    using MCMCProgress
    function sample()
        backend = tar_mcmc_reporter(; fallback = "none")
        progress(; label = "model A", nchains = 2, backend) do run
            @sync for c in 1:2
                Threads.@spawn begin
                    p = open_phase!(chain_at(run, c), "Sampling", Determinate(20))
                    for i in 1:20
                        sleep(0.02)
                        advance!(p, i)
                    end
                    close_phase!(p)
                end
            end
        end
        return 20
    end
    p = tar_pipeline(target(:draws, sample))
    """
    mktempdir() do dir
        io = IOBuffer()
        build_source(code, dir; io, progress = :live)
        out = String(take!(io))
        @test occursin("\e[2K    model A\n", out)
        @test occursin(r"\e\[2K    chain 2/2  Sampling  [━─]{20} +\d+/20", out)
    end
end
