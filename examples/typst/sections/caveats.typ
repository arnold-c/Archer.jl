// Included by `report.typ` to demonstrate transitive `#include` + `read-target`
// dependency discovery (Archer discovers `:notes_yaml` without running Typst).

#import "@local/archer:0.1.0"
#let read-target = archer.connect(p => read(p, encoding: none))

#let notes = read-target("notes_yaml", yaml)

== Notes & Caveats

#text(weight: "bold")[#notes.heading]

#for item in notes.items [
  - #item
]
