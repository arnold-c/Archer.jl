// Shared theme imported by both `flowchart.typ` and `report.typ`.
// Edit `accent` and run `outdated_targets(pipeline = :typst_macros)` to see
// both Typst targets detect the change via `--deps`.

#let accent = rgb("#1d4ed8")
#let accent-light = rgb("#eff6ff")
#let muted = luma(100)

#let flow-box(title, detail) = rect(
  width: 100%,
  inset: 10pt,
  radius: 4pt,
  fill: accent-light,
  stroke: 1pt + accent,
)[
  #text(weight: "bold", fill: accent)[#title] \
  #text(size: 9pt, fill: luma(40))[#detail]
]

#let arrow-down = align(center)[
  #stack(
    dir: ttb,
    spacing: 0pt,
    line(angle: 90deg, length: 14pt, stroke: 1.2pt + accent),
    polygon(fill: accent, (0pt, 0pt), (8pt, 0pt), (4pt, 6pt)),
  )
]
