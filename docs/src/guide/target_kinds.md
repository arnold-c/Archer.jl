# Kinds of targets

## Values

By default a target's value is stored with JLD2 in the pipeline's store (`_targets/default/`
at the project root). Even constants are targets, so changing a setting rebuilds exactly its consumers:

```julia
@target settings = (alpha = 0.05, n_boot = 1000)
```

`format` chooses another storage format, by name or as a [`StorageFormat`](@ref) value with
options:

| `format` | Stores | Needs |
| --- | --- | --- |
| `:jld2` (default) | any value, with JLD2 | |
| `:jls` | any value, with Julia's `Serialization`: fast, but tied to the Julia version, so an upgrade rebuilds the target | |
| `:arrow`, [`ArrowFormat`](@ref)`(; compress)` | Tables.jl tables, as Arrow IPC files | `using Arrow` |
| `:parquet`, [`ParquetFormat`](@ref)`()` | Tables.jl tables, as Parquet files | `using Parquet2` |
| `:csv`, [`CSVFormat`](@ref)`(; delim)` | Tables.jl tables, as CSV text | `using CSV` |
| `:json`, [`JSONFormat`](@ref)`(; pretty)` | structured values (dicts, named tuples, vectors, scalars), as deterministic JSON | `using JSON` |
| `:toml`, [`TOMLFormat`](@ref)`()` | mappings (`Dict` or `NamedTuple`), as deterministic TOML | |
| `:yaml`, [`YAMLFormat`](@ref)`()` | structured values, as deterministic YAML | |

Reading an Arrow or Parquet target returns the package's table type; use
`DataFrame(read_target(:x))` for a data frame. A package can add a format by defining the
methods listed under [`StorageFormat`](@ref). The [storage example](../examples/storage.md)
stores a value with `:jls` and writes a file.

A rebuilt value is compared by the hash of its stored file. A type whose stored bytes are not
deterministic can define `Archer.value_hash(x)`, returning a string to hash instead.

## Files

A file target (`format = :file`) returns a path, a vector of paths, or a directory. Its
value is the path, which consumers receive, and its contents decide what rebuilds:

```julia
@target raw_file = "data/raw.csv"  format = :file                  # an input file
@target raw      = CSV.read(raw_file, DataFrame)
@target figure   = save_plot(model, "output/fit.png")  format = :file   # an output file
```

- Editing an input file rebuilds its consumers; touching it without changing its contents
  does not.
- Deleting or editing an output file rebuilds the target that wrote it.
- Paths are relative to the project root, which is the working directory during a build.
- Files are re-checked on every run, cheaply: a file whose size and modification time are
  unchanged is not hashed again.

The [basics example](../examples/basics.md) reads an input file and writes an output file.

## URLs

A URL target (`format = :url`) returns one or more URLs. Nothing is downloaded: each URL is
checked with an HTTP `HEAD` request (its ETag, or else Last-Modified and Content-Length) on
every run, and consumers, which receive the URL, rebuild when it changes. When a URL cannot
be reached, the last check is kept with a warning, so working offline neither fails nor
rebuilds anything.

## Quarto reports and projects

A report renders one Quarto document with the `quarto` CLI, and a project renders a Quarto
project directory (containing `_quarto.yml`) as a single target:

```julia
@pipeline begin
    @target model   = fit_model(clean_data)
    @quarto_target report  = "reports/report.qmd"
    @quarto_target "reports/appendix.qmd"  params = (draft = true,)   # named :appendix
    @quarto_project site   = "docs"                                   # directory with _quarto.yml
end
# or, in the function form:
quarto_target(:report, "reports/report.qmd"; quarto_args = ["--to", "pdf"])
quarto_project(:site, "docs")
```

For both [`quarto_target`](@ref) and [`quarto_project`](@ref), dependencies are the targets
read with `read_target(:name)` or `@load_targets name`. They are found without running
anything, in executable Julia cells, inline `` `{julia} ...` `` code, documents included
with Quarto's `include` shortcode (including project-relative `/...` includes), and Julia
files loaded with `include("analysis.jl")`, recursively. Add any whose names are computed
with `deps = [...]`, and computed include paths with `extra_files`.

Single reports inside a Quarto project automatically inherit settings from enclosing
`_quarto.yml`, active `_quarto-<profile>.yml`, and `_metadata.yml` files—including shared
`format:` defaults, `project.output-dir`, and standalone Lua `filters:` or local YAML
assets (`.scss` themes, `css`, `bibliography`, `csl`, templates, `include-*`, and
`pre-render`/`post-render` scripts). A report rebuilds when one of its upstream targets
changes, when its document, included files, config YAML, referenced Lua filters/assets, or
output files change, or when `_quarto.yml`/`_metadata.yml` are added or removed. Code
loaded from packages (`using MyAnalysis`) is not tracked. `read_target(:report)` gives the
output paths followed by the source paths. Paths are relative to `_targets.jl`. A read of
another pipeline's target, `read_target(:clean; pipeline = :prep)`, is tracked too: the
report rebuilds when it changes there (see [Several pipelines](multiple_pipelines.md)).

[`quarto_project`](@ref) / [`@quarto_project`](@ref) renders an entire Quarto project
(such as a website, book, manuscript, or coupled `default` project) with `quarto render`.
It discovers renderable `.qmd` documents according to `book.chapters`/`book.appendices`
for books or `project.render` globs/exclusions otherwise, unions their upstream target
dependencies, tracks the project's `output-dir` (or per-document outputs for in-place
`default` projects) together with all `_quarto*.yml`, `_metadata.yml`, referenced Lua
filters/assets, and sources, and rebuilds automatically when new documents or configs are
added. Do not combine a `quarto_project` target with a `quarto_target` inside the same
project directory.

Inside a document, `read_target` and `@load_targets` read the store of the build that is
rendering it (this needs Quarto's `engine: julia`). When rendering by hand, they read the
current pipeline's store; name another pipeline, or a store relative to the document (or
project root), in the front matter or `_quarto.yml`:

```yaml
engine: julia
targets-pipeline: prep              # or: targets-store: ../_targets/prep
```

Each render restarts Quarto's Julia worker for the document, so edited code is never stale
(`restart = false` keeps it, which is faster), refreshes Quarto's cache, and overrides
`execute.freeze` when configured so upstream target updates are never masked by frozen
output. Quarto's output is shown only when a render fails. `quiet = false` prints it while
the render runs, but only when the build runs one job at a time, since the output of
concurrent renders would interleave. Rendering one document several times with different
parameters is not supported.

## Typst documents

A Typst target compiles a `.typ` file with the `typst` CLI (Typst `>= 0.13` when using the
`@preview/archer` package):

```julia
@pipeline begin
    @target counts = Dict("total" => 1200, "excluded" => 45) format = :json
    @target excl   = compute_exclusions(clean) format = :csv
    @target fig    = save_plot(model, "output/fit.svg") format = :file

    @typst_target flowchart = "charts/flowchart.typ" output = "output/flowchart.svg"
    @typst_target "reports/paper.typ" creation_timestamp = 0
end
# or, in the function form:
typst_target(:flowchart, "charts/flowchart.typ"; output = "output/flowchart.svg")
```

Inside a `.typ` document, bind a project-scoped byte loader once with the `archer` Typst
package, then read cached targets by passing the Typst reader function explicitly (`csv`,
`json`, `toml`, `yaml`, `xml`, `cbor`, `image`, `read`, or partially applied readers like
`csv.with(delimiter: ";")` and `image.with(width: 80%)`):

```typst
#import "@local/archer:0.1.0"     // or "@preview/archer:0.1.0" once published to Typst Universe
#let read-target = archer.connect(p => read(p, encoding: none))

#let counts = read-target("counts", json)
#let excl   = read-target("excl", csv)
#let prep   = read-target("clean", toml, pipeline: "prep")
#read-target("fig", image.with(width: 80%))
```

### Installing the Typst package

For pre-release testing (before `@preview/archer:0.1.0` is published to Typst Universe) or
on offline/airgapped machines, run [`install_typst_package`](@ref) once from Julia:

```julia
using Archer
install_typst_package()
```

This copies Archer's bundled `typst/archer/` package into Typst's standard `@local` package
directory (`~/Library/Application Support/typst/packages/local/archer/0.1.0/` on macOS,
`${XDG_DATA_HOME:-~/.local/share}/typst/packages/local/archer/0.1.0/` on Linux, or
`%APPDATA%\typst\packages\local\archer\0.1.0\` on Windows). No repository clone or
`--package-path` flag is needed, and `#import "@local/archer:0.1.0"` works immediately in
`make_targets()`, `typst compile`, and Tinymist live preview. Once `@preview/archer:0.1.0`
is published to Typst Universe, switch `@local/archer:0.1.0` to `@preview/archer:0.1.0` and
the install step is no longer required.

- **Static dependency discovery:** Archer scans `path` and any local `.typ` files it
  recursively `#include`s or `#import`s for `read-target` / `target-path` calls (including
  aliased `archer.connect` and `.with(pipeline: ...)` bindings) without invoking `typst`.
  Cross-pipeline `pipeline: "..."` reads are tracked automatically.
- **Supported target formats:** `:json`, `:csv`, `:toml`, `:yaml`, `:file`, `:document`,
  `:import`, and branching targets (which return an array of reader results). Incompatible
  formats (such as `:jld2`, `:jls`, `:arrow`, `:parquet`, or `:url`) and mismatched readers
  emit informative errors from Typst.
- **Outputs vs. inputs (`DocumentFormat`):** `typst_target` uses [`DocumentFormat`](@ref)
  (`format = :document`), so `read_target(:flowchart)` and downstream consumers receive only
  the compiled output path (or a vector of paths for multi-page `{p}`/`{0p}` templates, with
  stale pages cleaned on rebuild). Local `.typ`, bibliography, image, and data files read
  during compilation are tracked automatically via `typst compile --deps` (excluding
  `_targets/` and immutable `@preview` caches), and editing comments without changing output
  bytes triggers early cutoff (set `creation_timestamp = 0` for byte-deterministic PDFs).
- **Custom CLI / `Typst_jll`:** Pass `typst = Typst_jll.typst()` (or a path string) if
  `typst` is not on `PATH`.
