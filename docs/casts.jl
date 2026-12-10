# Record the terminal recordings (asciicasts) that the Examples pages play:
#
#     just casts                    # all of them
#     just casts chains-footer      # some of them, by name
#
# or `julia docs/casts.jl [name ...]`. Each one runs a build of an example in a real
# terminal, recorded with asciinema 3 (https://docs.asciinema.org/manual/cli/installation/),
# into docs/src/public/casts/<name>.cast. Run it in a terminal, and record again whenever
# the footer or the log of `make_targets` changes.

const REPO = dirname(@__DIR__)
const CASTS_DIR = joinpath(@__DIR__, "src", "public", "casts")
const EXAMPLES = joinpath(REPO, "examples")
const SAMPLERS = joinpath(EXAMPLES, ".test-progress-bar")

"A recording: `command`, run in the Julia project `project`, in a terminal of `size`."
struct Cast
    name::String
    project::String
    command::Cmd
    size::String # columns x rows
end

"""
    julia_cast(name, project, shown, code, args...; size)

Julia running `code` (with `args`) in `project`, with threads and an interactive thread
for the footer. It first prints `shown`, the command as a reader would type it.
"""
function julia_cast(name, project, shown, code, args...; size = "100x16")
    julia = `julia --project=. --threads=4,1 --startup-file=no`
    return Cast(name, project, `$julia -e "println($(repr(shown))); $code" $args`, size)
end

"A call at the REPL of the examples project."
examples_cast(name, call; kwargs...) = julia_cast(
    name,
    EXAMPLES,
    "julia> $call",
    "using Archer; $call";
    kwargs...,
)

"The MCMCProgress example script, in one of its modes."
samplers_cast(mode; size = "100x24") = julia_cast(
    "samplers-$mode",
    SAMPLERS,
    "\$ julia --project=. --threads=4,1 script.jl $mode",
    "include(\"script.jl\")",
    mode;
    size,
)

"The `errors_macros` build followed by a scripted `pick_errors` walkthrough."
function errors_picker_cast(; size = "100x22")
    code = """
    using Archer
    println("julia> make_targets(pipeline = :errors_macros, force = true)")
    make_targets(pipeline = :errors_macros, force = true)
    println()
    println("julia> pick_errors(pipeline = :errors_macros)")
    sleep(0.5)
    feeder = Base.BufferStream()
    steps = [
        (0.9, "\\r"),     # Enter: inspect `analysis` (deep nested stacktrace)
        (0.9, "\\x04"),   # Ctrl-D: jump half-page down
        (0.6, "\\x05"),   # Ctrl-E: scroll down one line
        (0.5, "\\x19"),   # Ctrl-Y: scroll up one line
        (0.6, "\\x15"),   # Ctrl-U: jump half-page up
        (0.6, "r"),       # r: rerun `analysis` on its saved workspace
        (1.2, " "),       # return to error picker
        (0.6, "\\e"),     # Esc: back to list of broken targets
        (0.7, "v"),
        (0.2, "a"),
        (0.2, "l"),       # fuzzy-filter to `value`
        (0.6, "\\r"),     # Enter: inspect `value`
        (1.0, "q"),       # q: exit stacktrace viewer -> exit prompt
        (1.0, "l"),       # l: log all stacktraces to .targets.log
    ]
    @async begin
        for (wait_s, bytes) in steps
            sleep(wait_s)
            write(feeder, bytes)
            flush(feeder)
        end
        close(feeder)
    end
    try
        Archer.with(Archer.ERROR_VIEWER_NON_TTY => true) do
            pick_errors(pipeline = :errors_macros; input = feeder)
        end
    finally
        rm(".targets.log"; force = true)
    end
    """
    julia = `julia --project=. --threads=4,1 --startup-file=no`
    return Cast("errors-picker", EXAMPLES, `$julia -e $code`, size)
end

const CASTS = [
    examples_cast(
        "chains-footer",
        "make_targets(pipeline = :progress_macros, jobs = 3, force = true)",
    ),
    examples_cast(
        "chains-lines",
        "make_targets(pipeline = :progress_macros, jobs = 3, force = true, progress = :lines)";
        size = "100x30",
    ),
    errors_picker_cast(),
    samplers_cast("footer"),
    samplers_cast("lines"; size = "100x30"),
    samplers_cast("term"),
    samplers_cast("logging"),
]

"Install and precompile `project`'s packages, so that no recording shows it."
function prepare(project)
    println("Preparing ", relpath(project, REPO))
    code = "using Pkg; Pkg.instantiate(); Pkg.precompile()"
    run(`julia --project=$project --startup-file=no -e $code`)
    return nothing
end

function record(cast::Cast)
    out = joinpath(CASTS_DIR, cast.name * ".cast")
    println("Recording ", cast.name, " into ", relpath(out, REPO))
    asciinema = `asciinema rec --overwrite --return --idle-time-limit 1
        --window-size $(cast.size) --title $(cast.name)
        --command $(Base.shell_escape(cast.command)) $out`
    cd(() -> run(asciinema), cast.project)
    return out
end

function main(names)
    Sys.which("asciinema") === nothing &&
        error(
            "asciinema is not installed: see https://docs.asciinema.org/manual/cli/installation/",
        )
    known = [c.name for c in CASTS]
    unknown = setdiff(names, known)
    isempty(unknown) ||
        error("no recordings named $(join(unknown, ", ")); there are $(join(known, ", "))")
    chosen = isempty(names) ? CASTS : filter(c -> c.name in names, CASTS)
    mkpath(CASTS_DIR)
    foreach(prepare, unique(c.project for c in chosen))
    foreach(record, chosen)
    return nothing
end

main(ARGS)
