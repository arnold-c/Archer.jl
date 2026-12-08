## Several pipelines in one project (see multiple-pipelines.md)
##
## A pipeline is named by its directory, `pipelines/<name>/_targets.jl`, or is
## `default` with the project's own `_targets.jl`. Each has its own store,
## `_targets/<name>/`, which records the pipeline that owns it.

const DEFAULT_PIPELINE = :default
const PIPELINE_SCRIPT = "_targets.jl"

"""
    pipelines_dir(root = project_root())

The directory of the project's pipelines: the `pipelines_dir` preference of
Archer (relative to `root`, e.g. in `LocalPreferences.toml`), else `pipelines`.
"""
pipelines_dir(root::AbstractString = project_root()) = normpath(joinpath(
    root,
    dir_preference("pipelines_dir", "pipelines"),
))

"""
    stores_dir(root = project_root())

The directory of the project's stores, one per pipeline: the `stores_dir`
preference of Archer (relative to `root`), else `_targets`.
"""
stores_dir(root::AbstractString = project_root()) = normpath(joinpath(
    root,
    dir_preference("stores_dir", "_targets"),
))

"The store of pipeline `name`."
pipeline_store(name::Symbol, root::AbstractString = project_root()) = joinpath(
    stores_dir(root),
    string(name),
)

"""
    pipeline_script(name, root = project_root())

The script of pipeline `name`: `pipelines/<name>/_targets.jl`, or for `default`
the project's `_targets.jl` (having both is an error).
"""
function pipeline_script(name::Symbol, root::AbstractString = project_root())
    in_dir = joinpath(pipelines_dir(root), string(name), PIPELINE_SCRIPT)
    name === DEFAULT_PIPELINE ||
        isfile(in_dir) ||
        error(
            "no pipeline `$name`: there is no $in_dir. Pipelines of this project: " *
                join(pipeline_list(; root, warn = false), ", "),
        )
    name === DEFAULT_PIPELINE || return in_dir
    at_root = joinpath(root, PIPELINE_SCRIPT)
    isfile(in_dir) &&
        isfile(at_root) &&
        error("two `default` pipelines: $at_root and $in_dir; keep one of them")
    return isfile(in_dir) ? in_dir : at_root
end

"The name of the pipeline whose script is `script`, or `nothing` if it is not at a pipeline's place."
function script_pipeline(script::AbstractString, root::AbstractString = project_root())
    path = normpath(abspath(script))
    path == normpath(joinpath(abspath(root), PIPELINE_SCRIPT)) && return DEFAULT_PIPELINE
    basename(path) == PIPELINE_SCRIPT || return nothing
    dir = dirname(path)
    same_path(dirname(dir), pipelines_dir(abspath(root))) || return nothing
    return Symbol(basename(dir))
end

same_path(a::AbstractString, b::AbstractString) = rstrip(normpath(a), ['/', '\\']) ==
    rstrip(normpath(b), ['/', '\\'])

## The current pipeline

const GLOBAL_PIPELINE = Ref{Union{Nothing, Symbol}}(nothing)
const BLOCK_PIPELINE = ScopedValue{Union{Nothing, Symbol}}(nothing)
const FILE_PIPELINES = Dict{String, Symbol}()
const FILE_PIPELINES_LOCK = ReentrantLock()

"The file `include` is running, or `nothing` (at the REPL, in a notebook or editor cell)."
function running_file()
    path = Base.source_path(nothing)
    return (path === nothing || isempty(path)) ? nothing : normpath(path)
end

"The pipeline `use_pipeline_locally!` chose for the file being run, if any."
function file_pipeline()
    file = running_file()
    file === nothing && return nothing
    return lock(() -> get(FILE_PIPELINES, file, nothing), FILE_PIPELINES_LOCK)
end

"An `include` callback: each run of a file starts without a choice of its own."
forget_file_pipeline(_, path) = lock(
    () -> (delete!(FILE_PIPELINES, normpath(path)); nothing),
    FILE_PIPELINES_LOCK,
)

"The pipeline named by the notebook's `targets-pipeline` metadata, or `nothing`."
function metadata_pipeline(options = notebook_options())
    value = notebook_value(options, "targets-pipeline")
    return (value isa AbstractString && !isempty(value)) ? Symbol(value) : nothing
end

"The pipeline in the `TARGETS_PIPELINE` environment variable, or `nothing`."
function env_pipeline()
    value = get(ENV, "TARGETS_PIPELINE", "")
    return isempty(value) ? nothing : Symbol(value)
end

"The pipeline chosen with `use_pipeline_*`, strongest first (a block, the file, the session), or `nothing`."
chosen_pipeline() = something(
    BLOCK_PIPELINE[],
    file_pipeline(),
    GLOBAL_PIPELINE[],
    Some(nothing),
)

"""
    current_pipeline()

The pipeline every function uses without `pipeline`, `script` or `store` (see
multiple-pipelines.md): in a document a build is rendering, that build's;
else the choice of [`use_pipeline_locally!`](@ref) or [`use_pipeline_globally!`](@ref);
else a notebook's `targets-pipeline:`; else the `TARGETS_PIPELINE`
environment variable; else `default`.
"""
function current_pipeline()
    options = notebook_options()
    if rendered_by_make(options)
        own = metadata_pipeline(options)
        own === nothing || return own
    end
    return something(
        chosen_pipeline(),
        metadata_pipeline(options),
        env_pipeline(),
        DEFAULT_PIPELINE,
    )
end

"""
    use_pipeline_globally!(name)

Make pipeline `name` the current one for the session (the REPL, a notebook, a
script run with `julia script.jl`), until the next call: every function
without `pipeline`, `script` or `store` then builds, reads or inspects it.
Returns `name`. To switch for one file or block only, see
[`use_pipeline_locally!`](@ref).

```julia
use_pipeline_globally!(:prep)
make_targets()           # pipelines/prep/_targets.jl, into _targets/prep/
read_target(:clean)     # from _targets/prep/
use_pipeline_globally!(:default)
```
"""
function use_pipeline_globally!(name::Symbol)
    check_use(name, "use_pipeline_globally!")
    GLOBAL_PIPELINE[] = name
    return name
end

"""
    use_pipeline_locally!(name)
    use_pipeline_locally!(f, name)

Make pipeline `name` the current one for the file being run only: in a file
run with `include` (or `julia file.jl`), until that run ends, when the earlier
choice is back; in a Quarto document, for the document. At the REPL or in an
editor cell, where no file is being run, it is an error (use
[`use_pipeline_globally!`](@ref)). Files it includes, and functions it defines that
run later, use the session's choice. With a function (a `do` block), the
choice holds while `f()` runs, anywhere.

In a document a build is rendering, naming the pipeline of that build changes
nothing, and naming another is an error: read another pipeline's targets with
`read_target(name; pipeline = ...)` instead. While a pipeline script is loading,
both functions are errors: a pipeline does not choose its own store.

```julia
# scripts/figures.jl
using Archer
use_pipeline_locally!(:analysis)
@load_targets fits summary          # from _targets/analysis/
```
"""
function use_pipeline_locally!(name::Symbol)
    check_use(name, "use_pipeline_locally!")
    options = notebook_options()
    rendered_by_make(options) && return name # the build's own pipeline (checked)
    if options !== nothing
        GLOBAL_PIPELINE[] = name # a notebook runs in its own process: for the document
        return name
    end
    file = running_file()
    file === nothing &&
        error(
            "use_pipeline_locally! switches the pipeline for the file being run, but no file is " *
                "being run here; at the REPL, use use_pipeline_globally!($(repr(name)))",
        )
    lock(() -> FILE_PIPELINES[file] = name, FILE_PIPELINES_LOCK)
    return name
end

function use_pipeline_locally!(f::Function, name::Symbol)
    check_use(name, "use_pipeline_locally!")
    return with(f, BLOCK_PIPELINE => name)
end

"Errors for switching to pipeline `name` with `fn` here (in a notebook with `options`)."
function check_use(name::Symbol, fn::AbstractString, options = notebook_options())
    LOADING[] === nothing ||
        error(
            "$fn: a pipeline script cannot choose its pipeline; it builds into its own store",
        )
    if rendered_by_make(options)
        own = notebook_store(options)
        (own === nothing || same_path(own, pipeline_store(name))) ||
            error(
                "$fn($(repr(name))): this document is rendered by the build of the pipeline " *
                    "whose store is $own, and reads that store; read another pipeline's " *
                    "targets with `read_target(name; pipeline = $(repr(name)))` instead",
            )
        return nothing
    end
    name === DEFAULT_PIPELINE || pipeline_script(name) # errors for an unknown pipeline
    return nothing
end

"""
    resolve_pipeline(; pipeline = nothing, script = nothing, store = nothing, root = nothing)

The `(; name, script, store)` that `pipeline`, `script` and `store` select (see
multiple-pipelines.md): `pipeline` names one; else `script`, whose place names
its pipeline; else the current pipeline. An explicit `store` always wins; a
script that is not at a pipeline's place needs one. `name` is `nothing` for
such a script.
"""
function resolve_pipeline(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    strict::Bool = true,
)
    rootdir = abspath(something(root, project_root()))
    (pipeline === nothing || script === nothing) ||
        throw(ArgumentError("give `pipeline` or `script`, not both"))
    name, path = if script === nothing
        chosen = something(pipeline, current_pipeline())
        chosen, pipeline_script(chosen, rootdir)
    else
        script_pipeline(script, rootdir), abspath(script)
    end
    if store === nothing
        # inspecting a script outside a pipeline's place: the default store, as ever
        name === nothing &&
            !strict && return (; name, script = path, store = default_store_path())
        name === nothing &&
            error(
                "$path is not the script of a pipeline of the project at $rootdir " *
                    "(`$PIPELINE_SCRIPT`, or `$(relpath(pipelines_dir(rootdir), rootdir))/<name>/$PIPELINE_SCRIPT`); " *
                    "pass `store`",
            )
        store = pipeline_store(name, rootdir)
    end
    return (; name, script = path, store)
end

"The store of `pipeline`, or the default store without one."
store_of(pipeline::Union{Nothing, Symbol}) = pipeline === nothing ?
    default_store_path() :
    pipeline_store(pipeline)

"""
    load_chosen(; pipeline, script, store, root)

The [`Pipeline`](@ref) that `pipeline` or `script` chooses (the current
pipeline without either), loaded, and its store: `store` if given, else the
pipeline's (or, for a script outside a pipeline's place, the default store).
For the functions that inspect a pipeline.
"""
function load_chosen(;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store = nothing,
    root::Union{Nothing, AbstractString} = nothing,
)
    chosen = resolve_pipeline(; pipeline, script, store, root, strict = false)
    return (; pipeline = load_pipeline(chosen.script), chosen.store)
end

"""
    on_chosen(f; pipeline, script, store, root, kwargs...)

`f(p; store, root, kwargs...)` for the pipeline and store
[`load_chosen`](@ref) chooses: the keyword form of the functions that inspect
a pipeline and its store.
"""
function on_chosen(
    f;
    pipeline::Union{Nothing, Symbol} = nothing,
    script::Union{Nothing, AbstractString} = nothing,
    store = nothing,
    root::Union{Nothing, AbstractString} = nothing,
    kwargs...,
)
    chosen = load_chosen(; pipeline, script, store, root)
    return f(chosen.pipeline; store = chosen.store, root, kwargs...)
end

"""
    pipeline_list(; root = project_root(), warn = true)

The names of the project's pipelines: `default` (the project's `_targets.jl`,
or `pipelines/default/`), and one per directory of `pipelines/` with a
`_targets.jl`. With `warn`, anything else in `pipelines/` is reported, since
only pipeline code belongs there.
"""
function pipeline_list(; root::AbstractString = project_root(), warn::Bool = true)
    dir = pipelines_dir(root)
    names = Symbol[]
    isfile(joinpath(root, PIPELINE_SCRIPT)) && push!(names, DEFAULT_PIPELINE)
    for entry in (isdir(dir) ? readdir(dir) : String[])
        startswith(entry, '.') && continue
        path = joinpath(dir, entry)
        if isdir(path) && isfile(joinpath(path, PIPELINE_SCRIPT))
            Symbol(entry) in names || push!(names, Symbol(entry))
        elseif warn
            what = isdir(path) ? "a directory without a $PIPELINE_SCRIPT" : "a file"
            @warn "$path is $what in the pipelines directory, which holds only pipelines " *
                "(`<name>/$PIPELINE_SCRIPT` and the code it includes); move it out" _id = Symbol(
                path,
            ) maxlog = 1
        end
    end
    return sort!(names; by = n -> (n !== DEFAULT_PIPELINE, string(n)))
end

## Ownership: a store belongs to the pipeline that first built it

"Raised when a pipeline builds a store that belongs to another."
struct StoreOwned <: Exception
    root::String
    owner::String
    pipeline::Symbol
end
Base.showerror(io::IO, e::StoreOwned) = print(
    io,
    "the store at $(e.root) belongs to pipeline `$(e.owner)`, not `$(e.pipeline)`; ",
    "each pipeline has its own store (use `pipeline = :$(e.owner)` to build that one, ",
    "or import its targets)",
)

"""
    claim_store!(store, name, script, root)

Record that pipeline `name` (with `script`) owns `store`, or throw
[`StoreOwned`](@ref) if another pipeline does.
"""
function claim_store!(s::Store, name::Symbol, script::AbstractString, root::AbstractString)
    info = read_store_info(s)
    owner = get(info, "pipeline", nothing)
    (owner === nothing || owner == string(name)) || throw(StoreOwned(s.root, owner, name))
    claim = Dict{String, Any}(
        "pipeline" => string(name),
        "script" => replace(relpath(abspath(script), abspath(root)), '\\' => '/'),
    )
    all(k -> get(info, k, nothing) == claim[k], keys(claim)) ||
        write_store_info(s, merge(info, claim))
    return nothing
end

## Loading a pipeline's files

"A pipeline script being loaded: its module, the file it splits top-level blocks with, and every file included so far."
struct PipelineLoad
    mod::Module
    script::String
    split::Function
    included::Set{String}
end

const LOADING = ScopedValue{Union{Nothing, PipelineLoad}}(nothing)

"Include `path` into the pipeline being loaded, and note it."
function include_into(load::PipelineLoad, path::AbstractString)
    full = normpath(abspath(path))
    push!(load.included, full)
    return Base.include(load.split, load.mod, full)
end

"""
    include_pipeline(parts...)

In a pipeline script (or a file it includes), include the pipeline's own files,
relative to its directory: with no arguments, every `.jl` file in it,
recursively; with a directory, every `.jl` file under it; with a file, that
file. Files are included in a fixed order (a directory's files by name, then
its subdirectories by name), each at most once per load, and never the
pipeline's script itself.

```julia
include_pipeline()                    # every file of the pipeline
include_pipeline("utils")             # everything under utils/
include_pipeline("utils", "io.jl")    # one file
```
"""
function include_pipeline(parts::AbstractString...)
    load = LOADING[]
    load === nothing &&
        error("include_pipeline is only available while a pipeline script is loading")
    path = normpath(joinpath(dirname(load.script), parts...))
    files = isdir(path) ? pipeline_files(path) : [path]
    isdir(path) || isfile(path) || error("include_pipeline: no file or directory $path")
    for f in files
        (f == load.script || f in load.included) && continue
        include_into(load, f)
    end
    return nothing
end

"The `.jl` files under `dir`: each directory's files by name, then its subdirectories by name."
function pipeline_files(dir::AbstractString)
    files = String[]
    entries = filter(e -> !startswith(e, '.'), readdir(dir))
    for e in entries
        path = joinpath(dir, e)
        isfile(path) && endswith(e, ".jl") && push!(files, normpath(path))
    end
    for e in entries
        path = joinpath(dir, e)
        isdir(path) && append!(files, pipeline_files(path))
    end
    return files
end

"""
Warn about what does not belong in a pipeline's directory (only when `script` is
in the pipelines directory): files that are not Julia code, and Julia files the
load never `included`.
"""
function check_pipeline_dir(script::AbstractString, included, root::AbstractString)
    dir = dirname(normpath(abspath(script)))
    same_path(dirname(dir), pipelines_dir(root)) || return nothing
    pipeline_list(; root) # warns about anything else in the pipelines directory
    for (d, subdirs, files) in walkdir(dir)
        filter!(s -> !startswith(s, '.'), subdirs)
        for f in files
            startswith(f, '.') && continue
            path = normpath(joinpath(d, f))
            path == normpath(abspath(script)) && continue
            if !endswith(f, ".jl")
                @warn "$path is not Julia code, but is in the directory of pipeline " *
                    "`$(basename(dir))`, which holds only the code that sets up its targets; " *
                    "move it (e.g. to data/, scripts/ or reports/)" _id = Symbol(
                    path,
                ) maxlog = 1
            elseif !(path in included)
                @warn "$path is in the directory of pipeline `$(basename(dir))` but its " *
                    "$PIPELINE_SCRIPT never includes it; include it (e.g. with " *
                    "`include_pipeline()`) or move it out" _id = Symbol(path) maxlog = 1
            end
        end
    end
    return nothing
end

@testmodule PipelineFixtures begin
    using Archer
    export project, build, in_project

    "Call `f()` with `root` (given a Project.toml) as the active project."
    function in_project(f, root)
        file = joinpath(root, "Project.toml")
        isfile(file) ||
            write(file, "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n")
        previous = Base.active_project()
        Base.set_active_project(file)
        try
            return f()
        finally
            Base.set_active_project(previous)
        end
    end

    """
    A throwaway project: `files` maps paths, relative to its root, to their
    contents. Returns the root.
    """
    function project(files::Pair...)
        dir = mktempdir()
        for (path, text) in files
            full = joinpath(dir, path)
            mkpath(dirname(full))
            write(full, text)
        end
        return dir
    end

    build(root; kwargs...) = make_targets(; root, io = devnull, kwargs...)
end

@testitem "each pipeline is found by name and builds into its own store" setup = [
    PipelineFixtures,
] begin
    using Archer: pipeline_script, read_store_info, open_store
    root = project(
        "_targets.jl" => "assemble_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" => "assemble_pipeline(target(:x, () -> 2))",
    )
    @test pipeline_list(; root) == [:default, :prep]
    @test build(root).built == [:x]
    @test build(root; pipeline = :prep).built == [:x]
    store(name) = joinpath(root, "_targets", name)
    @test read_target(:x; store = store("default")) == 1
    @test read_target(:x; store = store("prep"), on_outdated = :ignore) == 2
    info = read_store_info(open_store(store("prep")))
    @test info["pipeline"] == "prep" && info["script"] == "pipelines/prep/_targets.jl"
    # a script given by path builds into its pipeline's store
    script = joinpath(root, "pipelines", "prep", "_targets.jl")
    @test isempty(build(root; script).built)
    @test_throws "give `pipeline` or `script`" build(root; pipeline = :prep, script)
    @test_throws "no pipeline `analysis`" build(root; pipeline = :analysis)
    elsewhere = joinpath(root, "scripts", "_targets.jl")
    mkpath(dirname(elsewhere))
    cp(script, elsewhere)
    @test_throws "pass `store`" build(root; script = elsewhere)
    @test build(root; script = elsewhere, store = joinpath(root, "other")).built == [:x]
    # `default` is the project's _targets.jl or pipelines/default/, not both
    mkpath(joinpath(root, "pipelines", "default"))
    write(joinpath(root, "pipelines", "default", "_targets.jl"), "assemble_pipeline()")
    @test_throws "two `default` pipelines" pipeline_script(:default, root)
end

@testitem "a store belongs to the pipeline that first built it" setup = [
    PipelineFixtures,
] begin
    using Archer: StoreOwned
    root = project(
        "_targets.jl" => "assemble_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" => "assemble_pipeline(target(:x, () -> 2))",
    )
    build(root)
    err = try
        build(root; pipeline = :prep, store = joinpath(root, "_targets", "default"))
    catch e
        e
    end
    @test err isa StoreOwned
    @test occursin("belongs to pipeline `default`, not `prep`", sprint(showerror, err))
    @test read_target(:x; store = joinpath(root, "_targets", "default")) == 1
end

@testitem "include_pipeline includes a pipeline's own files, each once, in order" setup = [
    PipelineFixtures,
] begin
    note(name) = "push!(ORDER, $(repr(name)))\n"
    root = project(
        "pipelines/prep/_targets.jl" =>
            """
        const ORDER = String[]
        include_pipeline("utils")
        include_pipeline()
        include_pipeline("utils", "a.jl")
        assemble_pipeline(target(:order, () -> join(ORDER, ",")))
        """,
        "pipelines/prep/cleaning.jl" => note("cleaning"),
        "pipelines/prep/utils/b.jl" => note("b"),
        "pipelines/prep/utils/a.jl" => note("a"),
        "pipelines/prep/utils/deeper/c.jl" => note("c"),
    )
    build(root; pipeline = :prep)
    @test read_target(:order; store = joinpath(root, "_targets", "prep")) == "a,b,c,cleaning"
    @test_throws "only available while a pipeline script is loading" include_pipeline()
end

@testitem "anything that is not a pipeline's code in pipelines/ is reported" setup = [
    PipelineFixtures,
] begin
    root = project(
        "pipelines/prep/_targets.jl" =>
            """
        include("used.jl")
        assemble_pipeline(target(:x, () -> used()))
        """,
        "pipelines/prep/used.jl" => "used() = 1",
        "pipelines/prep/unused.jl" => "unused() = 2",
        "pipelines/prep/notes.csv" => "a,b",
        "pipelines/stray.jl" => "",
        "pipelines/empty/readme.md" => "",
        "pipelines/.hidden" => "",
    )
    @test_logs (:warn, r"stray\.jl is a file") (:warn, r"empty is a directory") (
        :warn,
        r"notes\.csv is not Julia code",
    ) (
        :warn,
        r"unused\.jl is in the directory of pipeline `prep` but",
    ) match_mode = :any build(root; pipeline = :prep)
    @test pipeline_list(; root, warn = false) == [:prep]
end

@testitem "reads and inspections take the pipeline to look at" setup = [
    PipelineFixtures,
] begin
    root = project(
        "_targets.jl" => "assemble_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" =>
            "assemble_pipeline(target(:x, () -> 2), target(:y, x -> x + 1))",
    )
    in_project(root) do
        make_targets(; io = devnull)
        make_targets(; pipeline = :prep, io = devnull)
        @test read_target(:x) == 1 # the current pipeline, default
        @test read_target(:x; pipeline = :prep) == 2
        @load_targets pipeline = :prep y
        @test y == 3
        @test isempty(outdated_targets(; pipeline = :prep))
        @test [r.name for r in target_metadata(; pipeline = :prep)] == ["x", "y"]
        @test [r.name for r in target_manifest(; pipeline = :prep)] == [:x, :y]
        @test [r.key for r in target_progress(; pipeline = :prep)] == ["x", "y"]
        @test isempty(errored_targets(; pipeline = :prep))
        @test occursin("y", string(dot_graph(; pipeline = :prep)))
        # a read checks against the script of the pipeline that built the store
        write(
            joinpath(root, "pipelines", "prep", "_targets.jl"),
            "assemble_pipeline(target(:x, () -> 20), target(:y, x -> x + 1))",
        )
        # default store-only check does not reload the pipeline script
        @test (@test_logs read_target(:x; pipeline = :prep)) == 2
        # opt-in pipeline check reloads prep's script and detects code edits
        @test_logs (:warn, r"`x` \(command_changed\)") read_target(
            :x;
            pipeline = :prep,
            check = :pipeline,
        )
        @test read_target(:x; check = :pipeline) == 1 # the default pipeline is unaffected
        delete_targets(; names = :y, pipeline = :prep)
        @test [r.name for r in target_metadata(; pipeline = :prep)] == ["x"]
        @test destroy_target_store(; pipeline = :prep, ask = false)
        @test !isdir(joinpath(root, "_targets", "prep"))
        @test isdir(joinpath(root, "_targets", "default"))
    end
end

@testmodule UseFixtures begin
    using Archer: Archer
    export two_pipelines, reset_use!

    "A project with pipelines `default` (x = 1) and `prep` (x = 2), both built."
    function two_pipelines(in_project, project)
        root = project(
            "_targets.jl" => "assemble_pipeline(target(:x, () -> 1))",
            "pipelines/prep/_targets.jl" => "assemble_pipeline(target(:x, () -> 2))",
        )
        in_project(root) do
            Archer.make_targets(; io = devnull)
            Archer.make_targets(; pipeline = :prep, io = devnull)
        end
        return root
    end

    "Forget every use_pipeline_* choice, as at the start of a session."
    reset_use!() = (
        Archer.GLOBAL_PIPELINE[] = nothing;
        empty!(Archer.FILE_PIPELINES);
        nothing
    )
end

@testitem "use_pipeline_globally! switches the session's pipeline" setup = [
    PipelineFixtures,
    UseFixtures,
] begin
    using Archer: current_pipeline
    root = two_pipelines(in_project, project)
    in_project(root) do
        try
            @test use_pipeline_globally!(:prep) == :prep
            @test read_target(:x) == 2
            @test isempty(make_targets(; io = devnull).built) # builds prep, which is up to date
            @test isempty(outdated_targets())
            @test read_target(:x; pipeline = :default) == 1 # an explicit pipeline wins
            use_pipeline_globally!(:default)
            @test read_target(:x) == 1
            @test_throws "no pipeline `analysis`" use_pipeline_globally!(:analysis)
            @test current_pipeline() === :default
            withenv("TARGETS_PIPELINE" => "prep") do
                reset_use!()
                @test current_pipeline() === :prep # the environment, without a choice
                use_pipeline_globally!(:default)
                @test current_pipeline() === :default # a choice beats the environment
            end
        finally
            reset_use!()
        end
    end
end

@testitem "use_pipeline_locally! switches only the file being run, or a block" setup = [
    PipelineFixtures,
    UseFixtures,
] begin
    using Archer: current_pipeline
    root = two_pipelines(in_project, project)
    scripts = joinpath(root, "scripts")
    mkpath(scripts)
    write(
        joinpath(scripts, "figures.jl"),
        """
        using Archer
        use_pipeline_locally!(:prep)
        X = read_target(:x)
        Base.include(@__MODULE__, "inner.jl")
        AFTER_INNER = Archer.current_pipeline()
        later() = Archer.current_pipeline()
        """,
    )
    write(joinpath(scripts, "inner.jl"), "INNER = Archer.current_pipeline()\n")
    # what a run defined (newer than this test's code)
    run(file) = (m = Module(); Base.include(m, file); m)
    got(m, name) = Base.invokelatest(getfield, m, name)
    in_project(root) do
        try
            m = run(joinpath(scripts, "figures.jl"))
            @test got(m, :X) == 2
            @test got(m, :INNER) ===
                :default # an included file starts from the session's choice
            @test got(m, :AFTER_INNER) === :prep  # and the including file keeps its own
            @test current_pipeline() === :default # the run is over: back to the session's
            @test Base.invokelatest(got(m, :later)) === :default
            # back to whatever the session had chosen, not necessarily default
            use_pipeline_globally!(:prep)
            write(
                joinpath(scripts, "figures.jl"),
                "using Archer\nuse_pipeline_locally!(:default)\nX = read_target(:x)\n",
            )
            @test got(run(joinpath(scripts, "figures.jl")), :X) == 1
            @test current_pipeline() === :prep
            # each run starts afresh: a run without the call uses the session's choice
            write(joinpath(scripts, "figures.jl"), "using Archer\nX = read_target(:x)\n")
            @test got(run(joinpath(scripts, "figures.jl")), :X) == 2
            use_pipeline_globally!(:default)
            # a block, anywhere
            @test use_pipeline_locally!(() -> read_target(:x), :prep) == 2
            @test current_pipeline() === :default
            # where no file is being run (the REPL), it is an error
            task_local_storage(:SOURCE_PATH, nothing) do
                @test_throws "at the REPL, use use_pipeline_globally!" use_pipeline_locally!(:prep)
            end
        finally
            reset_use!()
        end
    end
end

@testitem "a pipeline script, or a document a build renders, cannot switch pipelines" setup = [
    PipelineFixtures,
] begin
    using Archer: check_use, pipeline_store
    root = project(
        "_targets.jl" => "use_pipeline_globally!(:prep)\nassemble_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" => "assemble_pipeline(target(:x, () -> 2))",
    )
    in_project(root) do
        @test_throws "a pipeline script cannot choose its pipeline" make_targets(; io = devnull)
        rendering(store) = Dict{String, Any}(
            "targets-rendering" => true,
            "targets-store" => store,
        )
        own = pipeline_store(:default)
        @test check_use(:default, "use_pipeline_locally!", rendering(own)) === nothing
        @test_throws "read another pipeline's targets with `read_target" check_use(
            :prep,
            "use_pipeline_locally!",
            rendering(own),
        )
    end
end

@testitem "the stores and pipelines directories follow their preferences" begin
    using Archer: default_store_path, pipeline_store, pipelines_dir, project_root
    @test default_store_path() == joinpath(project_root(), "_targets", "default")
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        write(
            joinpath(dir, "LocalPreferences.toml"),
            "[Archer]\nstores_dir = \"../shared/stores\"\npipelines_dir = \"code/pipelines\"\n",
        )
        pushfirst!(LOAD_PATH, dir)
        try
            root = project_root()
            @test pipeline_store(:prep) ==
                normpath(joinpath(root, "..", "shared", "stores", "prep"))
            @test pipelines_dir() == normpath(joinpath(root, "code", "pipelines"))
        finally
            popfirst!(LOAD_PATH)
        end
    end
end
