# Build every example pipeline in both forms, check what each example promises,
# and check that the function and macro forms store the same values. From the
# repository root:
#
#     julia --project=examples -t 4 examples/check.jl
#
# The builds run in a copy of the examples, so your own stores and output files
# are left alone. Exits with status 1 if a check fails.

using Archer
using ArcherExamples # loaded here, so the copy's pipelines use this one
using JSON # loaded here so `typst_*` pipelines can use ArcherJSONExt in the copy
using Logging: NullLogger, with_logger

const FEATURES = (
    :basics,
    :branching,
    :mapping,
    :replication,
    :errors,
    :parallel,
    :progress,
    :storage,
    :imports, # after basics, whose `clean` it imports
)
const FORMS = (:functions, :macros)
const JOBS = 4

# Values that differ between the forms by design: output paths named after
# their pipeline, and times.
const VARYING = (:summary_file, :table_file, :checked_at, :build_time)

## Running checks

const RESULTS = Bool[]

function check(label, passed::Bool, detail = "")
    println(passed ? "  ✓ " : "  ✗ ", label, passed || isempty(detail) ? "" : ": $detail")
    push!(RESULTS, passed)
    return passed
end

"Whether `f()` throws an exception of type `T`."
throws(f, ::Type{T}) where {T} = try
    f()
    false
catch e
    e isa T
end

build(pipeline; kwargs...) = with_logger(NullLogger()) do
    make_targets(; pipeline, io = devnull, jobs = JOBS, kwargs...)
end

read_value(name, pipeline) = read_target(name; pipeline, on_outdated = :ignore)

"Every target's stored value (or `:unreadable`), but those in `VARYING`."
function stored_values(pipeline)
    names = [row.name for row in target_manifest(; pipeline) if !(row.name in VARYING)]
    readable(name) = try
        read_value(name, pipeline)
    catch
        :unreadable
    end
    return Dict(name => readable(name) for name in names)
end

"Run `f()` with the project in `dir` active, as if Julia had started there."
function in_project(f, dir)
    previous = Base.active_project()
    Base.set_active_project(joinpath(dir, "Project.toml"))
    try
        return cd(f, dir)
    finally
        Base.set_active_project(previous)
    end
end

## What each example promises, given the summary of its first build

expect(::Val, pipeline, summary) = nothing

function expect(::Val{:basics}, pipeline, summary)
    check(
        "the summary of the clean, scaled numbers",
        read_value(:summary, pipeline) == (n = 4, mean = 5.5, max = 8.0),
    )
    check("the output file is written", isfile(read_value(:summary_file, pipeline)))
    return check("a second build builds nothing", isempty(build(pipeline).built))
end

function expect(::Val{:branching}, pipeline, summary)
    check(
        "a branch per size, and per branch of those",
        length(read_value(:means, pipeline)) == 3,
    )
    check("cross: every combination", length(read_value(:grid_means, pipeline)) == 6)
    check("map: elements paired", read_value(:paired, pipeline) == [(10, 0.5), (100, 2.0)])
    return check("sample: two of the sizes", length(read_value(:picked, pipeline)) == 2)
end

function expect(::Val{:mapping}, pipeline, summary)
    check(
        "a target per window",
        all(w -> Symbol(:error_, w) in summary.built, (:short, :medium, :long)),
    )
    best = read_value(:best, pipeline)
    check("the best window is one of them", best.window in (:short, :medium, :long))
    return check(
        "the fragment's target is built",
        startswith(read_value(:report, pipeline), "best window: "),
    )
end

function expect(::Val{:replication}, pipeline, summary)
    check("4 batches of 25 replications", length(read_value(:boot_means, pipeline)) == 100)
    power = read_value(:power, pipeline)
    return check(
        "replications for each mapped value",
        keys(power) == (:small, :large) && all(p -> 0 <= p <= 1, power),
        "got $power",
    )
end

function expect(::Val{:errors}, pipeline, summary)
    check("the build finishes despite failures", sort(summary.errored) == [:strict, :value])
    check(":trim leaves the failed branch out", read_value(:roots, pipeline) == [2.0, 3.0])
    check(":null gives consumers nothing", read_value(:value_text, pipeline) == "no value")
    check(":continue blocks the descendants", summary.blocked == [:after_strict])
    check("a retry recovers", read_value(:connection, pipeline) == "connected")
    check(
        "errored_targets lists the failures",
        issubset(["strict", "value"], [row.name for row in errored_targets(; pipeline)]),
    )
    return check(
        "rerun_target reproduces a failure",
        throws(() -> rerun_target(:strict; pipeline), DomainError),
    )
end

function expect(::Val{:parallel}, pipeline, summary)
    check("the branches add up", read_value(:total, pipeline) == sum(abs2, 1:8))
    check("slots = :all gets every job", read_value(:exclusive, pipeline) == JOBS)
    noise = read_value(:noise, pipeline)
    build(pipeline; jobs = 1, force = true)
    return check(
        "seeded values do not depend on the jobs",
        read_value(:noise, pipeline) == noise,
    )
end

function expect(::Val{:progress}, pipeline, summary)
    check("every chain is built", all(k -> Symbol(:draws_, k) in summary.built, 1:4))
    return check("every pause", read_value(:paused, pipeline) == [0.5, 1.5, 2.5, 3.5])
end

function expect(::Val{:storage}, pipeline, summary)
    check("a table stored with Serialization", length(read_value(:table, pipeline)) == 1000)
    return check(
        "a second build rebuilds only the :always target",
        build(pipeline).built == [:build_time],
    )
end

function expect(::Val{:imports}, pipeline, summary)
    check("the import is read from the other pipeline", :clean in summary.built)
    return check("its consumer is built", read_value(:largest_two, pipeline) == [4.0, 3.0])
end

## Checking every example

function check_feature(feature)
    values = map(FORMS) do form
        pipeline = Symbol(feature, :_, form)
        println(pipeline)
        expect(Val(feature), pipeline, build(pipeline))
        stored_values(pipeline)
    end
    println(feature, ": both forms")
    return check(
        "the same targets and values",
        isequal(values...),
        "functions: $(first(values)), macros: $(last(values))",
    )
end

function check_quarto()
    manifests = map(FORMS) do form
        pipeline = Symbol(:quarto_, form)
        println(pipeline)
        rows = target_manifest(; pipeline)
        by_name = Dict(r.name => r for r in rows)
        check(
            "summary_report depends on :summary",
            haskey(by_name, :summary_report) && by_name[:summary_report].deps == [:summary],
        )
        check(
            "site depends on :clean, :scaled and :summary",
            haskey(by_name, :site) && Set(by_name[:site].deps) == Set([:clean, :scaled, :summary]),
        )
        if Sys.which("quarto") !== nothing
            build(pipeline; jobs = 1)
            report_files = read_value(:summary_report, pipeline)
            site_files = read_value(:site, pipeline)
            check(
                "summary_report writes to _quarto.yml output-dir",
                "quarto/reports/_output/chapters/summary.html" in report_files &&
                    isfile("quarto/reports/_output/chapters/summary.html"),
            )
            check(
                "site renders website into _site",
                "quarto/site/_site" in site_files && isfile("quarto/site/_site/index.html"),
            )
            check("a second build builds nothing", isempty(build(pipeline; jobs = 1).built))
        end
        return [(r.name, sort(r.deps)) for r in rows]
    end
    println("quarto: both forms")
    check("the same targets and dependencies", isequal(manifests...))
    Sys.which("quarto") === nothing &&
        println("  (skipped quarto render: `quarto` CLI not found on PATH)")
    return nothing
end

function has_typst_013()
    exe = Sys.which("typst")
    exe === nothing && return false
    ver = try
        read(`$exe --version`, String)
    catch
        return false
    end
    m = match(r"typst\s+(\d+)\.(\d+)", lowercase(ver))
    m === nothing && return false
    return parse(Int, something(m.captures[1], "0")) > 0 ||
        parse(Int, something(m.captures[2], "0")) >= 13
end

function check_typst()
    can_compile = has_typst_013()
    manifests = map(FORMS) do form
        pipeline = Symbol(:typst_, form)
        println(pipeline)
        rows = target_manifest(; pipeline)
        by_name = Dict(r.name => r for r in rows)
        check(
            "flowchart depends on :exclusions_csv and :summary_json",
            haskey(by_name, :flowchart) &&
                Set(by_name[:flowchart].deps) == Set([:exclusions_csv, :summary_json]),
        )
        check(
            "report discovers targets across report.typ and included caveats.typ",
            haskey(by_name, :report) && Set(by_name[:report].deps) == Set([
                :summary_json,
                :meta_toml,
                :threshold_counts,
                :flowchart,
                :notes_yaml,
            ]),
        )
        check(
            "report_size depends on :report",
            haskey(by_name, :report_size) && by_name[:report_size].deps == [:report],
        )
        if can_compile
            build(pipeline; jobs = 1)
            expected_svg = "output/flowchart_$(form).svg"
            expected_pdf = "output/report_$(form).pdf"
            check(
                "flowchart returns only its SVG output path",
                read_value(:flowchart, pipeline) == expected_svg && isfile(expected_svg),
            )
            check(
                "report returns only its PDF output path",
                read_value(:report, pipeline) == expected_pdf && isfile(expected_pdf),
            )
            check("report_size reads the compiled PDF", read_value(:report_size, pipeline) > 0)
            check("a second build builds nothing", isempty(build(pipeline; jobs = 1).built))
        end
        return [(r.name, sort(r.deps)) for r in rows]
    end
    println("typst: both forms")
    check("the same targets and dependencies", isequal(manifests...))
    can_compile ||
        println("  (skipped typst compile: `typst` >= 0.13 not found on PATH)")
    return nothing
end

function check_examples()
    copy = mktempdir()
    for entry in ("Project.toml", "src", "data", "pipelines", "scripts", "quarto", "typst")
        cp(joinpath(@__DIR__, entry), joinpath(copy, entry))
    end
    println(
        "Checking the examples in a copy at ",
        copy,
        " (",
        Threads.nthreads(),
        " threads)",
    )
    in_project(copy) do
        foreach(check_feature, FEATURES)
        check_quarto()
        check_typst()
    end
    passed = all(RESULTS)
    println(passed ? "All $(length(RESULTS)) checks passed." : "Some checks failed.")
    return passed
end

check_examples() || exit(1)
