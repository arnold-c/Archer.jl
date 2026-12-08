using Archer
using Documenter
using DocumenterVitepress
using Markdown

# under docs/serve.jl, apply source edits (e.g. to docstrings) before each rebuild
isdefined(Main, :Revise) && Main.Revise.revise()

## The Examples pages show the files of examples/ as they are, from `@eval` blocks

const EXAMPLES_DIR = joinpath(dirname(@__DIR__), "examples")

"The file at `path` under `examples/`, as a code block with the info string `info`."
example_code(path, info = "julia") = Markdown.Code(
    info,
    rstrip(read(joinpath(EXAMPLES_DIR, path), String)),
)

"""
    example_source(path; title = nothing, language = "julia")

The file at `path` under `examples/`, as a code block, titled `title` if given.
"""
function example_source(path; title = nothing, language = "julia")
    info = title === nothing ? language : "$language [$title]"
    return Markdown.MD([example_code(path, info)])
end

"""
    example_forms(feature)

The macro and function forms of the example pipeline `feature`, as a VitePress code
group with a tab for each.
"""
example_forms(feature) = Markdown.MD([
    Markdown.Paragraph(["::: code-group"]),
    example_code("pipelines/$(feature)_macros/_targets.jl", "julia [Macros]"),
    example_code("pipelines/$(feature)_functions/_targets.jl", "julia [Functions]"),
    Markdown.Paragraph([":::"]),
])

## Terminal recordings, played by the AsciinemaPlayer component (docs/src/components)

"Registers the docs' own Vue components in DocumenterVitepress's theme."
struct DocsComponents <: Documenter.Plugin end
DocumenterVitepress.vitepress_components(::DocsComponents) = [
    (name = "AsciinemaPlayer", import_path = "@/AsciinemaPlayer.vue"),
]

"""
    warn_unrecorded_casts(src = joinpath(@__DIR__, "src"))

Warn about every recording a page plays that is not in `docs/src/public/casts/` yet. Pages
show a note in its place until `just casts` (docs/casts.jl) records it.
"""
function warn_unrecorded_casts(src = joinpath(@__DIR__, "src"))
    for (root, _, files) in walkdir(src), file in filter(endswith(".md"), files)
        page = joinpath(root, file)
        # names only, so that a placeholder such as `/casts/<name>.cast` is not a recording
        for m in eachmatch(
                r"<AsciinemaPlayer src=\"/(casts/[\w.-]+\.cast)\"",
                read(page, String),
            )
            name = relpath(page, src)
            isfile(joinpath(src, "public", m[1])) ||
                @warn "$(m[1]) is not recorded yet: run `just casts`" page = name
        end
    end
    return nothing
end

warn_unrecorded_casts()

makedocs(;
    plugins = [DocsComponents()],
    modules = [Archer],
    authors = "Callum Arnold",
    sitename = "Archer.jl",
    format = DocumenterVitepress.MarkdownVitepress(
        repo = "github.com/arnold-c/Archer.jl",
        devbranch = "main",
        devurl = "dev",
        # the site is served from the root of its own domain, not under /Archer.jl/
        deploy_url = "https://targets.callumarnold.com",
    ),
    # internal docstrings (most of the package) are for developers, not the site
    checkdocs = :exports,
    pages = [
        "Home" => "index.md",
        "Quick start" => "tutorial.md",
        "Guide" => [
            "Declaring pipelines" => "guide/pipelines.md",
            "Several pipelines" => "guide/multiple_pipelines.md",
            "Branching" => "guide/branching.md",
            "Kinds of targets" => "guide/target_kinds.md",
            "Running builds" => "guide/builds.md",
            "Parallel and distributed builds" => "guide/parallel.md",
            "Running on a Slurm cluster" => "guide/slurm.md",
            "What triggers a rebuild" => "guide/rebuilds.md",
            "Restoring earlier results" => "guide/cache.md",
            "Inspecting a pipeline" => "guide/inspecting.md",
            "Large pipelines" => "guide/large_pipelines.md",
        ],
        "Examples" => [
            "Overview" => "examples/index.md",
            "Basics" => "examples/basics.md",
            "Dynamic branching" => "examples/branching.md",
            "Static branching and fragments" => "examples/mapping.md",
            "Replication and seeds" => "examples/replication.md",
            "Errors" => "examples/errors.md",
            "Parallel builds" => "examples/parallel.md",
            "MCMC chains with progress" => "examples/mcmc_chains.md",
            "MCMC samplers with MCMCProgress.jl" => "examples/mcmc_samplers.md",
            "Storage and cues" => "examples/storage.md",
            "Several pipelines" => "examples/imports.md",
        ],
        "API reference" => "api.md",
        "Developers" => ["Writing the docs" => "developers/docs.md"],
    ],
)

DocumenterVitepress.deploydocs(;
    repo = "github.com/arnold-c/Archer.jl",
    target = joinpath(@__DIR__, "build"),
    branch = "docs-page",
    devbranch = "main",
    push_preview = true,
)
