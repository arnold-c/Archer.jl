## Imports: a target read from another pipeline's store
##
## (see multiple-pipelines.md) An import has no job. Each build checks it in
## the other store, takes the value hash recorded there, and records that in a
## record of its own (format "import"), so its consumers rebuild exactly when
## it changes there. Its value is read from the other store, never copied.

const IMPORT_CHECKS = (:recorded, :current)

"""
    Import(from, name, check)

The function of an imported target: target `name` in the store of pipeline
`from` (a `Symbol`, in this project) or in the store at path `from`, checked as
`check` says (see [`target`](@ref)).
"""
struct Import
    from::Union{Symbol, String}
    name::Symbol
    check::Symbol
end

is_import(t::Target) = t.f isa Import

"""
    target(name; from, check = :recorded)

Import target `name` from another pipeline, whose store holds it: `from` names
a pipeline of this project (`from = :prep`) or gives the path of a store
(`from = "/data/shared/_targets/prep"`). Its consumers receive its value, read
from that store, and rebuild exactly when it changes there.

Before a build uses it, it must be recorded there and its last build must not
have failed (`check = :recorded`). With `check = :current` (for a pipeline of
this project), it must also be up to date in its own pipeline, which loads that
pipeline's script. Otherwise the build stops, before any target runs, asking to
build it there first. A build never builds the other pipeline.

```julia
assemble_pipeline(
    target(:clean; from = :prep),
    target(:model, clean -> fit(clean)),
)
```
"""
function target(
    name::Symbol;
    from::Union{Symbol, AbstractString},
    check::Symbol = :recorded,
)
    validate_name(name)
    check in IMPORT_CHECKS ||
        throw(ArgumentError(
            "target `$name`: check must be one of $IMPORT_CHECKS, got `$check`",
        ))
    (check === :current && !(from isa Symbol)) &&
        throw(ArgumentError(
            "target `$name`: check = :current needs `from` to name a pipeline of this project",
        ))
    source = from isa Symbol ? from : abspath(String(from))
    return Target(
        name,
        Import(source, name, check),
        Symbol[],
        :import,
        nothing,
        :thorough,
        nothing, # source
        nothing, # group
        nothing, # expansion
        nothing, # seed
        1,
        :main,
        :stop,
        0,
        0.0,
    )
end

"The store an import reads from."
import_store(from::Symbol, root::AbstractString) = Store(pipeline_store(from, root))
import_store(from::AbstractString, ::AbstractString) = Store(from)

"An import's source as recorded: a pipeline name, or a store path."
recorded_source(from::AbstractString) = isabspath(from) ? String(from) : Symbol(from)

describe_source(from::Symbol) = "pipeline `$from`"
describe_source(from::AbstractString) = "the store at $from"

"The record of `name` in the import's store, or `nothing`."
function source_record(imp::Import, root::AbstractString)
    s = import_store(imp.from, root)
    return isfile(joinpath(s.root, "store.toml")) ? read_meta(s, imp.name) : nothing
end

"The value hash of an import's source, or `nothing` if it is not recorded or failed."
function source_hash(imp::Import, root::AbstractString)
    record = source_record(imp, root)
    (record === nothing || !isempty(record.error)) && return nothing
    return record.value_hash
end

"""
    check_import(imp, root)

The value hash of an import's source, after its checks; an error naming what
to build first otherwise.
"""
function check_import(imp::Import, root::AbstractString)
    where = describe_source(imp.from)
    record = source_record(imp, root)
    record === nothing &&
        error("import `$(imp.name)`: $where has no `$(imp.name)`; build it there first")
    isempty(record.error) ||
        error(
            "import `$(imp.name)`: its last build in $where failed; fix it and build it there first",
        )
    if imp.check === :current
        outdated = outdated_targets(; pipeline = imp.from::Symbol, names = [imp.name], root)
        isempty(outdated) ||
            error(
                "import `$(imp.name)` is outdated in $where ($(first(outdated).reason)); " *
                    "build it there first",
            )
    end
    return record.value_hash
end

"""
Why imported target `t` is outdated in `store`: `:import_missing` (its source is
not recorded, or failed), `:missing`, `:import_changed` (its value or source
changed), or `nothing`.
"""
function import_reason(store::Store, t::Target, root::AbstractString)
    imp = t.f::Import
    source = source_hash(imp, root)
    source === nothing && return :import_missing
    record = read_meta(store, t.name)
    record === nothing && return :missing
    (record.value_hash == source && record.import_from == string(imp.from)) ||
        return :import_changed
    return nothing
end

"""
    plan_import!(ctx, t)

Settle imported target `t`: check its source, take its value hash, and record
it (a target built) if it changed since the last build (else up to date).
"""
function plan_import!(ctx::BuildContext, t::Target)
    imp = t.f::Import
    hash = check_import(imp, ctx.root)
    previous = read_meta(ctx.store, t.name)
    changed = previous === nothing ||
        previous.value_hash != hash ||
        previous.import_from != string(imp.from)
    changed &&
        write_meta(
            ctx.store,
            t.name,
            Record(;
                value_hash = hash,
                format = "import",
                import_from = string(imp.from),
                built_at = string(Dates.now(Dates.UTC)),
            ),
        )
    ctx.value_hashes[t.name] = hash
    if changed
        push!(ctx.summary.built, t.name)
        event!(ctx, t.name, :built)
        log!(ctx, "✔ $(t.name) imported from $(describe_source(imp.from))")
    else
        push!(ctx.summary.skipped, t.name)
        event!(ctx, t.name, :skipped)
        log!(ctx, "· $(t.name) up to date")
    end
    return ScheduledJob[]
end

"The value of an import, from its source store."
read_import(imp::Import, root::AbstractString) = retrieve_value(
    import_store(imp.from, root),
    imp.name,
)

## Reads of other pipelines by a target's function (a report's documents)

"The `(pipeline, name)` of other pipelines' targets that `f` reads itself (none by default)."
report_imports(f) = Tuple{Symbol, Symbol}[]

import_key(from, name::Symbol) = "$from/$name"

"The source value hash of each import, by [`import_key`](@ref) (empty if a source is missing)."
import_hashes(imports, root::AbstractString) = Dict{String, String}(
    import_key(from, name) => something(
        source_hash(Import(from, name, :recorded), root),
        "",
    )
    for (from, name) in imports
)

"Record fields of `f`'s reads of other pipelines, as of now (none by default)."
import_fields(f, ::AbstractString) = (;)

"Whether a source that `t`'s function reads changed since `record` was written."
function imports_changed(t::Target, record::Record, root::AbstractString)
    imports = report_imports(t.f)
    isempty(imports) && return false
    return import_hashes(imports, root) != record.import_hashes
end

"The value of an imported target outside a build, from the source its record names."
read_import(s::Store, name::Symbol) = read_import(
    Import(recorded_source((read_meta(s, name)::Record).import_from), name, :recorded),
    project_root(),
)

@testitem "an import reads another pipeline's target, and its consumers follow it" setup = [
    PipelineFixtures,
] begin
    prep(value) = "assemble_pipeline(target(:clean, () -> $value))"
    analysis(; options = "") = """
    assemble_pipeline(
        target(:clean; from = :prep$options),
        target(:model, clean -> clean * 10),
    )
    """
    root = project("pipelines/prep/_targets.jl" => prep(1), "_targets.jl" => analysis())
    set_prep(value) = write(joinpath(root, "pipelines", "prep", "_targets.jl"), prep(value))
    in_project(root) do
        build(; kwargs...) = make_targets(; io = devnull, kwargs...)
        @test_throws "pipeline `prep` has no `clean`; build it there first" build()
        @test isempty(target_metadata()) # stopped before anything ran
        build(; pipeline = :prep)
        @test build().built == [:clean, :model]
        @test read_target(:model) == 10
        @test read_target(:clean) == 1 # read from prep's store
        @test isempty(build().built)
        @test occursin("clean ← prep", string(dot_graph()))
        # an edit to prep changes nothing here until prep is built
        set_prep(2)
        @test isempty(outdated_targets())
        @test isempty(build().built)
        build(; pipeline = :prep)
        @test [r.reason for r in outdated_targets()] == [:import_changed, :upstream_outdated]
        @test build().built == [:clean, :model]
        @test read_target(:model) == 20
        # check = :current also requires it to be up to date in prep
        write(joinpath(root, "_targets.jl"), analysis(; options = ", check = :current"))
        set_prep(3)
        @test_throws "import `clean` is outdated in pipeline `prep`" build()
        build(; pipeline = :prep)
        @test read_target(:model) == 20 # (the failed build changed nothing)
        @test build().built == [:clean, :model]
        @test read_target(:model) == 30
        # a failed build of the source stops the import
        set_prep("error(\"boom\")")
        @test_throws "boom" build(; pipeline = :prep)
        @test_throws "its last build in pipeline `prep` failed" build()
        # a store given by path
        set_prep(4)
        build(; pipeline = :prep)
        store = joinpath(root, "_targets", "prep")
        write(
            joinpath(root, "_targets.jl"),
            "assemble_pipeline(target(:clean; from = $(repr(store))), target(:model, clean -> clean * 10))",
        )
        @test build().built == [:clean, :model]
        @test read_target(:model) == 40
    end
end

@testitem "a document's reads of other pipelines are imports, not dependencies" begin
    using Archer: code_reads
    imports = Tuple{Symbol, Symbol}[]
    code = """
    a = read_target(:own)
    b = read_target(:clean; pipeline = :prep)
    c = read_target(:other, pipeline = :prep)
    @load_targets pipeline = :analysis fits summary
    d = read_target(:x; pipeline = p)
    @load_targets pipeline = q y
    """
    names, dynamic = code_reads(code; imports)
    @test names == [:own]
    @test imports ==
        [(:prep, :clean), (:prep, :other), (:analysis, :fits), (:analysis, :summary)]
    @test length(dynamic) == 2 # the pipeline is not a literal: not tracked
end

@testitem "a report reading another pipeline's target rebuilds when it changes there" setup = [
    PipelineFixtures,
] begin
    using Archer: read_meta, open_store
    prep(value) = "assemble_pipeline(target(:clean, () -> $value))"
    root = project(
        "pipelines/prep/_targets.jl" => prep(1),
        "reports/report.qmd" => "```{julia}\nread_target(:clean; pipeline = :prep)\n```\n",
        "_targets.jl" =>
            """
        fake(args, dir) = write(splitext(args[2])[1] * ".html", "rendered")
        assemble_pipeline(
            target(:n, () -> 1),
            quarto_target(:report, "reports/report.qmd"; render = fake),
        )
        """,
    )
    in_project(root) do
        build(; kwargs...) = make_targets(; io = devnull, kwargs...)
        build(; pipeline = :prep)
        @test build().built == [:n, :report]
        record = read_meta(open_store(joinpath(root, "_targets", "default")), :report)
        @test collect(keys(record.import_hashes)) == ["prep/clean"]
        @test isempty(build().built)
        write(joinpath(root, "pipelines", "prep", "_targets.jl"), prep(2))
        @test isempty(outdated_targets()) # until prep is built
        build(; pipeline = :prep)
        @test outdated_targets() == [(name = :report, reason = :import_changed)]
        @test build().built == [:report]
        @test isempty(build().built)
    end
end

@testitem "import options are checked" begin
    @test_throws "check must be one of" target(:clean; from = :prep, check = :sometimes)
    @test_throws "needs `from` to name a pipeline" target(
        :clean;
        from = "/some/store",
        check = :current,
    )
    @test_throws "valid target name" target(Symbol("not valid"); from = :prep)
end
