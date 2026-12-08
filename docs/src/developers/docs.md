# Writing the docs

The site is built by `docs/make.jl` with Documenter.jl and DocumenterVitepress.jl. While
editing it, serve it with live reload:

```sh
julia docs/serve.jl      # or: just docs
```

and open the URL it prints (by default `http://localhost:8000/`). Stop it with `Ctrl-C`.
To use another port, pass it as an argument:

```sh
julia docs/serve.jl 8080 # or: just docs 8080
```

This needs only Julia: the script installs the docs environment on its first run, and
DocumenterVitepress brings its own Node.js. It can be run from any directory.

Saving a file rebuilds the site and reloads the page. The script runs LiveServer.jl's
`servedocs`, which watches:

- `docs/src`, including new pages and `docs/src/.vitepress`. Add a new page to `pages` in
  `docs/make.jl` for it to appear in the sidebar.
- `docs/make.jl`.
- the package's `src`, so docstring edits show up in the [API reference](../api.md). The script
  loads Revise before Archer, and `make.jl` calls `Revise.revise()` to apply the edits before
  each rebuild.
- the files of `examples/` that the [Examples](../examples/index.md) pages show.

Each change runs the whole of `make.jl`, including the Vitepress build, so a reload takes a
few seconds. If a build fails, the error is printed in the terminal and the server keeps
running; fix the source and save again. Changes Revise cannot apply, such as redefining a
struct, need a restart of the script.

## Example pages

The [Examples](../examples/index.md) pages show the files of `examples/` as they are, rather
than copies that could drift. `docs/make.jl` defines two helpers for `@eval` blocks, which
read the files when the docs are built:

````md
```@eval
Main.example_forms("basics")    # both forms of pipelines/basics_*, as tabs
```

```@eval
Main.example_source("src/basics.jl")   # any file under examples/
```
````

`example_source` takes `title` (to label the block) and `language` (`"julia"` by default).
When you add an example to `examples/`, add a page for it under `docs/src/examples/`, list
it in the table of `docs/src/examples/index.md` and in `pages` in `docs/make.jl`, and link
to it from the guide pages about its feature.
