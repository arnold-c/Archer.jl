# archer

Read cached targets from an [Archer.jl](https://github.com/arnold-c/Archer.jl)
pipeline store directly inside Typst documents (requires Typst `>= 0.13`).

## Usage

Bind a project-scoped byte loader once at the top of your document (or in a
shared preamble), then call `read-target(name, reader)` with the Typst reader
function for each target:

```typst
#import "@preview/archer:0.1.0"
#let read-target = archer.connect(p => read(p, encoding: none))

#let counts = read-target("counts", json)
#let excl   = read-target("exclusions", csv)
#let semi   = read-target("semi_table", csv.with(delimiter: ";"))
#let stats  = read-target("summary_stats", toml)
#let notes  = read-target("notes", read)
#read-target("fit_plot", image.with(width: 80%))

// Read from another pipeline in the same project
#let clean = read-target("clean", csv, pipeline: "prep")
```

### Supported target formats

- Value targets stored as `:json`, `:csv`, `:toml`, `:yaml` (and `:xml` / `:cbor`)
- File and document targets (`:file`, `:document`) — multi-file targets return an array
- Branching targets — return an array of reader results, one per branch
- Cross-pipeline imports (`format = :import`) and `pipeline: "..."` reads

Targets stored in binary Julia formats (`:jld2`, `:jls`, `:arrow`, `:parquet`)
emit a descriptive error explaining which formats Typst can read.
