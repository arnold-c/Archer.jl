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
Targets (relative to `root`, e.g. in `LocalPreferences.toml`), else `pipelines`.
"""
pipelines_dir(root::AbstractString = project_root()) = normpath(joinpath(
    root,
    dir_preference("pipelines_dir", "pipelines"),
))

"""
    stores_dir(root = project_root())

The directory of the project's stores, one per pipeline: the `stores_dir`
preference of Targets (relative to `root`), else `_targets`.
"""
stores_dir(root::AbstractString = project_root()) = normpath(joinpath(
    root,
    dir_preference("stores_dir", "_targets"),
))

function dir_preference(name::AbstractString, default::AbstractString)
    path = Preferences.load_preference(@__MODULE__, name, default)
    path isa AbstractString ||
        error("the `$name` preference of Targets must be a path, got `$(repr(path))`")
    return expanduser(path)
end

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
                join(tar_pipelines(; root, warn = false), ", "),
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

"The pipeline used when none is given."
current_pipeline() = DEFAULT_PIPELINE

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
        name === nothing && !strict && return (; name, script = path, store = default_store_path())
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
store_of(pipeline::Union{Nothing, Symbol}) = pipeline === nothing ? default_store_path() :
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
    tar_pipelines(; root = project_root(), warn = true)

The names of the project's pipelines: `default` (the project's `_targets.jl`,
or `pipelines/default/`), and one per directory of `pipelines/` with a
`_targets.jl`. With `warn`, anything else in `pipelines/` is reported, since
only pipeline code belongs there.
"""
function tar_pipelines(; root::AbstractString = project_root(), warn::Bool = true)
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
    tar_pipelines(; root) # warns about anything else in the pipelines directory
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
    using Targets
    export project, build, in_project

    "Call `f()` with `root` (given a Project.toml) as the active project."
    function in_project(f, root)
        file = joinpath(root, "Project.toml")
        isfile(file) || write(file, "[deps]\nTargets = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n")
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

    build(root; kwargs...) = tar_make(; root, io = devnull, kwargs...)
end

@testitem "each pipeline is found by name and builds into its own store" setup = [
    PipelineFixtures,
] begin
    using Targets: pipeline_script, read_store_info, open_store
    root = project(
        "_targets.jl" => "tar_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" => "tar_pipeline(target(:x, () -> 2))",
    )
    @test tar_pipelines(; root) == [:default, :prep]
    @test build(root).built == [:x]
    @test build(root; pipeline = :prep).built == [:x]
    store(name) = joinpath(root, "_targets", name)
    @test tar_read(:x; store = store("default")) == 1
    @test tar_read(:x; store = store("prep"), on_outdated = :ignore) == 2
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
    write(joinpath(root, "pipelines", "default", "_targets.jl"), "tar_pipeline()")
    @test_throws "two `default` pipelines" pipeline_script(:default, root)
end

@testitem "a store belongs to the pipeline that first built it" setup = [
    PipelineFixtures,
] begin
    using Targets: StoreOwned
    root = project(
        "_targets.jl" => "tar_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" => "tar_pipeline(target(:x, () -> 2))",
    )
    build(root)
    err = try
        build(root; pipeline = :prep, store = joinpath(root, "_targets", "default"))
    catch e
        e
    end
    @test err isa StoreOwned
    @test occursin("belongs to pipeline `default`, not `prep`", sprint(showerror, err))
    @test tar_read(:x; store = joinpath(root, "_targets", "default")) == 1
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
        tar_pipeline(target(:order, () -> join(ORDER, ",")))
        """,
        "pipelines/prep/cleaning.jl" => note("cleaning"),
        "pipelines/prep/utils/b.jl" => note("b"),
        "pipelines/prep/utils/a.jl" => note("a"),
        "pipelines/prep/utils/deeper/c.jl" => note("c"),
    )
    build(root; pipeline = :prep)
    @test tar_read(:order; store = joinpath(root, "_targets", "prep")) == "a,b,c,cleaning"
    @test_throws "only available while a pipeline script is loading" include_pipeline()
end

@testitem "anything that is not a pipeline's code in pipelines/ is reported" setup = [
    PipelineFixtures,
] begin
    root = project(
        "pipelines/prep/_targets.jl" =>
            """
        include("used.jl")
        tar_pipeline(target(:x, () -> used()))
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
    @test tar_pipelines(; root, warn = false) == [:prep]
end

@testitem "reads and inspections take the pipeline to look at" setup = [
    PipelineFixtures,
] begin
    root = project(
        "_targets.jl" => "tar_pipeline(target(:x, () -> 1))",
        "pipelines/prep/_targets.jl" =>
            "tar_pipeline(target(:x, () -> 2), target(:y, x -> x + 1))",
    )
    in_project(root) do
        tar_make(; io = devnull)
        tar_make(; pipeline = :prep, io = devnull)
        @test tar_read(:x) == 1 # the current pipeline, default
        @test tar_read(:x; pipeline = :prep) == 2
        @tar_load pipeline = :prep y
        @test y == 3
        @test isempty(tar_outdated(; pipeline = :prep))
        @test [r.name for r in tar_meta(; pipeline = :prep)] == ["x", "y"]
        @test [r.name for r in tar_manifest(; pipeline = :prep)] == [:x, :y]
        @test [r.key for r in tar_progress(; pipeline = :prep)] == ["x", "y"]
        @test isempty(tar_errored(; pipeline = :prep))
        @test occursin("y", string(tar_dot(; pipeline = :prep)))
        # a read checks against the script of the pipeline that built the store
        write(
            joinpath(root, "pipelines", "prep", "_targets.jl"),
            "tar_pipeline(target(:x, () -> 20), target(:y, x -> x + 1))",
        )
        @test_logs (:warn, r"`x` \(command_changed\)") tar_read(:x; pipeline = :prep)
        @test tar_read(:x) == 1 # the default pipeline is unaffected
        tar_delete(; names = :y, pipeline = :prep)
        @test [r.name for r in tar_meta(; pipeline = :prep)] == ["x"]
        @test tar_destroy(; pipeline = :prep, ask = false)
        @test !isdir(joinpath(root, "_targets", "prep"))
        @test isdir(joinpath(root, "_targets", "default"))
    end
end

@testitem "the stores and pipelines directories follow their preferences" begin
    using Targets: default_store_path, pipeline_store, pipelines_dir, project_root
    @test default_store_path() == joinpath(project_root(), "_targets", "default")
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nTargets = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
        )
        write(
            joinpath(dir, "LocalPreferences.toml"),
            "[Targets]\nstores_dir = \"../shared/stores\"\npipelines_dir = \"code/pipelines\"\n",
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
