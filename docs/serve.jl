# Serve the docs with live reload: run `julia docs/serve.jl [port]` (or
# `just docs [port]`) from anywhere; the port defaults to 8000. Saving a file
# under docs/src, docs/make.jl or src/ rebuilds the site and reloads the browser.
const USAGE = "usage: julia docs/serve.jl [port]"

function parse_port(args)
    isempty(args) && return 8000
    length(args) == 1 || error(USAGE)
    port = tryparse(Int, only(args))
    port !== nothing && 0 < port < 65536 || error("invalid port $(only(args)); $USAGE")
    return port
end

const PORT = parse_port(ARGS)

import Pkg
Pkg.activate(@__DIR__)
Pkg.instantiate()

# Revise must be loaded before make.jl loads Archer, so that make.jl's
# `revise()` call can apply docstring edits on each rebuild.
using Revise
using LiveServer

cd(dirname(@__DIR__)) do
    # DocumenterVitepress writes a local build to docs/build/1
    # src for docstrings; the examples, whose files the Examples pages show
    include_dirs = [
        "src",
        "examples/src",
        "examples/pipelines",
        "examples/scripts",
        "examples/.test-progress-bar",
    ]
    servedocs(; buildfoldername = "build/1", include_dirs, port = PORT)
end
