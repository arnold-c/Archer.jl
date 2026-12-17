// @preview/archer — read Archer.jl pipeline targets from Typst (Typst >= 0.13)

#let _READABLE_FORMATS = ("csv", "json", "toml", "yaml", "xml", "cbor")

#let _KNOWN_READERS = (
  ("csv", csv, "csv"),
  ("json", json, "json"),
  ("toml", toml, "toml"),
  ("yaml", yaml, "yaml"),
  ("xml", xml, "xml"),
  ("cbor", cbor, "cbor"),
)

#let _strip-trailing-slash(s) = {
  if s.len() > 1 and s.ends-with("/") {
    s.slice(0, s.len() - 1)
  } else {
    s
  }
}

#let _ensure-leading-slash(s) = {
  if s.starts-with("/") { s } else { "/" + s }
}

#let _is-external-path(p) = {
  p.starts-with("/") or p.starts-with("\\") or (p.len() >= 2 and p.at(1) == ":")
}

#let _stores-dir(default-stores-dir) = {
  let raw = if default-stores-dir != none {
    default-stores-dir
  } else {
    sys.inputs.at("archer-stores-dir", default: "/_targets")
  }
  _strip-trailing-slash(_ensure-leading-slash(raw))
}

#let _resolve-store(default-store, default-stores-dir, default-pipeline, pipeline, store) = {
  if store != none {
    _strip-trailing-slash(_ensure-leading-slash(store))
  } else if pipeline != none {
    _stores-dir(default-stores-dir) + "/" + pipeline
  } else {
    let from-cli = sys.inputs.at("archer-store", default: none)
    if from-cli != none {
      _strip-trailing-slash(_ensure-leading-slash(from-cli))
    } else if default-store != none {
      _strip-trailing-slash(_ensure-leading-slash(default-store))
    } else if default-pipeline != none {
      _stores-dir(default-stores-dir) + "/" + default-pipeline
    } else {
      _stores-dir(default-stores-dir) + "/default"
    }
  }
}

#let _check-reader-compat(name, fmt, reader) = {
  if reader == read or reader == str {
    return
  }
  for entry in _KNOWN_READERS {
    let (r-fmt, r-fn, r-label) = entry
    if reader == r-fn and r-fmt != fmt {
      panic(
        "Archer target '" + name + "' is stored in format ':" + fmt +
        "', which does not match the `" + r-label + "` reader. Pass `" +
        fmt + "` (or `read`) instead."
      )
    }
  }
}

#let _apply-reader(load-bytes, path, reader, fmt, format-options) = {
  let raw = load-bytes(path)
  if reader == read {
    return str(raw)
  }
  if fmt == "csv" and reader == csv {
    let delim = format-options.at("delim", default: none)
    if delim != none {
      return csv(raw, delimiter: delim)
    }
  }
  reader(raw)
}

#let _resolve-key(load-bytes, store, default-stores-dir, key, display-name) = {
  let meta-path = store + "/meta/" + key + ".toml"
  let meta = toml(load-bytes(meta-path))

  let err = meta.at("error", default: "")
  if err != "" {
    panic("Archer target '" + display-name + "' failed in its last build: " + err)
  }

  let branches = meta.at("branches", default: ())
  if branches.len() > 0 {
    return (
      kind: "branches",
      items: branches.map(id => _resolve-key(
        load-bytes,
        store,
        default-stores-dir,
        key + "/" + id,
        display-name + "/" + id,
      )),
    )
  }

  let fmt = meta.at("format", default: "jld2")

  if fmt == "import" {
    let from = meta.at("import_from", default: "")
    if from == "" {
      panic("Archer imported target '" + display-name + "' has no recorded source pipeline.")
    }
    if _is-external-path(from) {
      panic(
        "Archer target '" + display-name + "' is imported from external store '" + from +
        "' outside the project root, which Typst's sandbox cannot read."
      )
    }
    let next-store = _stores-dir(default-stores-dir) + "/" + from
    return _resolve-key(load-bytes, next-store, default-stores-dir, key, display-name)
  }

  if fmt == "file" or fmt == "document" {
    let files = meta.at("files", default: ())
    if files.len() == 0 {
      panic("Archer target '" + display-name + "' recorded no files.")
    }
    let paths = files.map(f => {
      if _is-external-path(f) {
        panic(
          "Archer target '" + display-name + "' references file '" + f +
          "' outside the project root, which Typst's sandbox cannot read."
        )
      }
      _ensure-leading-slash(f)
    })
    return (
      kind: "files",
      format: fmt,
      format-options: (:),
      scalar: meta.at("file_scalar", default: true),
      paths: paths,
    )
  }

  if fmt == "url" {
    panic(
      "Archer target '" + display-name + "' has format ':url'; Typst cannot fetch URLs directly. " +
      "Download it into a ':file' target first."
    )
  }

  if fmt in _READABLE_FORMATS {
    let ref-text = str(load-bytes(store + "/refs/" + key + ".ref")).trim()
    let parts = ref-text.split("\t")
    if parts.len() != 2 {
      panic("Archer ref file for target '" + display-name + "' is malformed.")
    }
    let blob-hash = parts.at(0)
    let ext = parts.at(1)
    let blob-path = store + "/blobs/" + blob-hash.slice(0, 2) + "/" + blob-hash + "." + ext
    return (
      kind: "blob",
      format: fmt,
      format-options: meta.at("format_options", default: (:)),
      scalar: true,
      paths: (blob-path,),
    )
  }

  panic(
    "Archer target '" + display-name + "' is stored in format ':" + fmt +
    "', which Typst cannot read directly. Change the target's format to a Typst-readable " +
    "format (':json', ':csv', ':toml', ':yaml', or ':file'), or add a downstream target " +
    "that converts it."
  )
}

#let _read-resolved(load-bytes, resolved, reader, display-name) = {
  if resolved.kind == "branches" {
    return resolved.items.map(item => _read-resolved(load-bytes, item, reader, display-name))
  }
  if resolved.kind == "blob" {
    _check-reader-compat(display-name, resolved.format, reader)
  }
  if resolved.scalar {
    return _apply-reader(
      load-bytes,
      resolved.paths.at(0),
      reader,
      resolved.format,
      resolved.format-options,
    )
  }
  resolved.paths.map(p => _apply-reader(
    load-bytes,
    p,
    reader,
    resolved.format,
    resolved.format-options,
  ))
}

#let _paths-resolved(resolved) = {
  if resolved.kind == "branches" {
    return resolved.items.map(_paths-resolved)
  }
  if resolved.scalar {
    return resolved.paths.at(0)
  }
  resolved.paths
}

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
    let resolved-store = _resolve-store(
      default-store,
      default-stores-dir,
      default-pipeline,
      pipeline,
      store,
    )
    let resolved = _resolve-key(load-bytes, resolved-store, default-stores-dir, name, name)
    _read-resolved(load-bytes, resolved, reader, name)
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
    let resolved-store = _resolve-store(
      default-store,
      default-stores-dir,
      default-pipeline,
      pipeline,
      store,
    )
    let resolved = _resolve-key(load-bytes, resolved-store, default-stores-dir, name, name)
    _paths-resolved(resolved)
  }
}
