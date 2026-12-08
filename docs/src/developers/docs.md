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

Each change runs the whole of `make.jl`, including the Vitepress build, so a reload takes a
few seconds. If a build fails, the error is printed in the terminal and the server keeps
running; fix the source and save again. Changes Revise cannot apply, such as redefining a
struct, need a restart of the script.
