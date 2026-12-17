// Full PDF report reading `:json`, `:toml`, `:yaml`, a branching `:json`
// target (returned as an array), and the SVG produced by the `flowchart`
// Typst target.
//
// Try editing this comment line and re-running `make_targets()`: because
// `creation_timestamp = 0` makes the PDF deterministic and `DocumentFormat`
// hashes only the output, `report` rebuilds while downstream `report_size`
// is skipped via early cutoff!

#import "@local/archer:0.1.0"
#import "/typst/theme.typ": accent, muted

#let read-target = archer.connect(p => read(p, encoding: none))

#let stats = read-target("summary_json", json)
#let meta = read-target("meta_toml", toml)
#let thresholds = read-target("threshold_counts", json)

#set page(paper: "a4", margin: 2cm)
#set text(size: 11pt)

#text(size: 18pt, weight: "bold", fill: accent)[#meta.title] \
#text(size: 9.5pt, fill: muted)[Pipeline: `#meta.pipeline` · Source: `#meta.source`]

#v(1em)

== Cohort Summary

The cleaned and scaled dataset contains *#stats.n* observations
(min = #stats.min, mean = #calc.round(stats.mean, digits: 2), max = #stats.max).

#figure(
  read-target("flowchart", image.with(width: 65%)),
  caption: [Exclusion flowchart compiled by the upstream `flowchart` Typst target.],
)

== Threshold Breakdown (Branching Target)

Reading a branching target returns an array of branch results:

#table(
  columns: (1fr, 1fr),
  stroke: 0.5pt + luma(180),
  inset: 6pt,
  [*Threshold*], [*Count >= threshold*],
  ..thresholds.map(b => (str(b.threshold), str(b.count))).flatten(),
)

#include "sections/caveats.typ"
