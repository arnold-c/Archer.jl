// Standalone Typst flowchart compiled to SVG (`output/flowchart_*.svg`) and
// embedded downstream by `report.typ`.
//
// Once `@preview/archer:0.1.0` is published to Typst Universe, replace
// `@local/archer:0.1.0` with `@preview/archer:0.1.0` and drop `typst_args`.

#import "@local/archer:0.1.0"
#import "theme.typ": accent, flow-box, arrow-down

#let read-target = archer.connect(p => read(p, encoding: none))

#let stages = read-target("exclusions_csv", csv.with(row-type: dictionary))
#let stats  = read-target("summary_json", json)

#set page(width: 9cm, height: auto, margin: 10pt)
#set text(size: 10pt)

#align(center)[
  #text(size: 11pt, weight: "bold", fill: accent)[Sample Exclusion Flowchart]
]

#v(4pt)

#let items = ()
#for (i, row) in stages.enumerate() {
  let detail = "n = " + row.count + if row.excluded != "0" {
    " (excluded: " + row.excluded + ")"
  } else {
    ""
  }
  items.push(flow-box(row.stage, detail))
  if i < stages.len() - 1 {
    items.push(arrow-down)
  }
}

#stack(dir: ttb, spacing: 2pt, ..items)

#v(4pt)
#align(center)[
  #text(size: 8.5pt, fill: luma(90))[
    Scaled cohort: mean = #calc.round(stats.mean, digits: 2), max = #stats.max
  ]
]
