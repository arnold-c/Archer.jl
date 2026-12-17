// Internal store resolution and reader helpers for @preview/archer (Typst >= 0.13)

#let readable-formats = ("csv", "json", "toml", "yaml", "xml", "cbor")

#let known-readers = (
  ("csv", csv, "csv"),
  ("json", json, "json"),
  ("toml", toml, "toml"),
  ("yaml", yaml, "yaml"),
  ("xml", xml, "xml"),
  ("cbor", cbor, "cbor"),
)

#let strip-trailing-slash(s) = {
  if s.len() > 1 and s.ends-with("/") {
    s.slice(0, s.len() - 1)
  } else {
    s
  }
}

#let ensure-leading-slash(s) = {
  if s.starts-with("/") { s } else { "/" + s }
}

#let is-external-path(p) = {
  p.starts-with("/") or p.starts-with("\\") or (p.len() >= 2 and p.at(1) == ":")
}

#let stores-dir(default-stores-dir) = {
  let raw = if default-stores-dir != none {
    default-stores-dir
  } else {
    sys.inputs.at("archer-stores-dir", default: "/_targets")
  }
  strip-trailing-slash(ensure-leading-slash(raw))
}

#let resolve-store(default-store, default-stores-dir, default-pipeline, pipeline, store) = {
  if store != none {
    strip-trailing-slash(ensure-leading-slash(store))
  } else if pipeline != none {
    stores-dir(default-stores-dir) + "/" + pipeline
  } else {
    let from-cli = sys.inputs.at("archer-store", default: none)
    if from-cli != none {
      strip-trailing-slash(ensure-leading-slash(from-cli))
    } else if default-store != none {
      strip-trailing-slash(ensure-leading-slash(default-store))
    } else if default-pipeline != none {
      stores-dir(default-stores-dir) + "/" + default-pipeline
    } else {
      stores-dir(default-stores-dir) + "/default"
    }
  }
}

#let check-reader-compat(name, fmt, reader) = {
  if reader == read or reader == str {
    return
  }
  for entry in known-readers {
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

#let apply-reader(load-bytes, path, reader, fmt, format-options) = {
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

#let resolve-key(load-bytes, store, default-stores-dir, key, display-name) = {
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
      items: branches.map(id => resolve-key(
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
    if is-external-path(from) {
      panic(
        "Archer target '" + display-name + "' is imported from external store '" + from +
        "' outside the project root, which Typst's sandbox cannot read."
      )
    }
    let next-store = stores-dir(default-stores-dir) + "/" + from
    return resolve-key(load-bytes, next-store, default-stores-dir, key, display-name)
  }

  if fmt == "file" or fmt == "document" {
    let files = meta.at("files", default: ())
    if files.len() == 0 {
      panic("Archer target '" + display-name + "' recorded no files.")
    }
    let paths = files.map(f => {
      if is-external-path(f) {
        panic(
          "Archer target '" + display-name + "' references file '" + f +
          "' outside the project root, which Typst's sandbox cannot read."
        )
      }
      ensure-leading-slash(f)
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

  if fmt in readable-formats {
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

#let read-resolved(load-bytes, resolved, reader, display-name) = {
  if resolved.kind == "branches" {
    return resolved.items.map(item => read-resolved(load-bytes, item, reader, display-name))
  }
  if resolved.kind == "blob" {
    check-reader-compat(display-name, resolved.format, reader)
  }
  if resolved.scalar {
    return apply-reader(
      load-bytes,
      resolved.paths.at(0),
      reader,
      resolved.format,
      resolved.format-options,
    )
  }
  resolved.paths.map(p => apply-reader(
    load-bytes,
    p,
    reader,
    resolved.format,
    resolved.format-options,
  ))
}

#let paths-resolved(resolved) = {
  if resolved.kind == "branches" {
    return resolved.items.map(paths-resolved)
  }
  if resolved.scalar {
    return resolved.paths.at(0)
  }
  resolved.paths
}
