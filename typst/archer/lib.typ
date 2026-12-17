// @preview/archer — read Archer.jl pipeline targets from Typst (Typst >= 0.13)

#import "src/resolve.typ": resolve-store, resolve-key, read-resolved, paths-resolved

/// Bind a project-scoped byte loader (`p => read(p, encoding: none)`) and return
/// a `read-target(name, reader, pipeline: none, store: none)` function.
///
/// Example:
/// ```typst
/// #import "@preview/archer:0.1.0"
/// #let read-target = archer.connect(p => read(p, encoding: none))
///
/// #let counts = read-target("counts", json)
/// #let excl   = read-target("exclusions", csv)
/// #read-target("fit_plot", image.with(width: 80%))
/// ```
#let connect(load-bytes, store: none, stores-dir: none, pipeline: none) = {
  if type(load-bytes) != function {
    panic("`archer.connect` expects a loader closure `p => read(p, encoding: none)`.")
  }
  let default-store = store
  let default-stores-dir = stores-dir
  let default-pipeline = pipeline
  (name, reader, pipeline: none, store: none) => {
    if type(name) != str {
      panic("`read-target` expects a target name string as its first argument, got " + str(type(name)) + ".")
    }
    if type(reader) != function {
      panic(
        "`read-target` requires a reader function (such as `csv`, `json`, `toml`, `yaml`, `image`, or `read`) " +
        "as its second argument, got " + str(type(reader)) + "."
      )
    }
    let resolved-store = resolve-store(
      default-store,
      default-stores-dir,
      default-pipeline,
      pipeline,
      store,
    )
    let resolved = resolve-key(load-bytes, resolved-store, default-stores-dir, name, name)
    read-resolved(load-bytes, resolved, reader, name)
  }
}

/// Like `connect`, but returns a `target-path(name, pipeline: none, store: none)`
/// function that resolves target file/blob paths (root-relative strings) without
/// reading their contents.
#let connect-path(load-bytes, store: none, stores-dir: none, pipeline: none) = {
  if type(load-bytes) != function {
    panic("`archer.connect-path` expects a loader closure `p => read(p, encoding: none)`.")
  }
  let default-store = store
  let default-stores-dir = stores-dir
  let default-pipeline = pipeline
  (name, pipeline: none, store: none) => {
    if type(name) != str {
      panic("`target-path` expects a target name string as its first argument, got " + str(type(name)) + ".")
    }
    let resolved-store = resolve-store(
      default-store,
      default-stores-dir,
      default-pipeline,
      pipeline,
      store,
    )
    let resolved = resolve-key(load-bytes, resolved-store, default-stores-dir, name, name)
    paths-resolved(resolved)
  }
}
