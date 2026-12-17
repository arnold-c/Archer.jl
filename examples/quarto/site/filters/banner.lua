-- Standalone Lua filter tracked automatically by `quarto_project` via `_quarto.yml`.
function Pandoc(doc)
  table.insert(
    doc.blocks,
    pandoc.Para({ pandoc.Emph({ pandoc.Str("Site built by Archer.jl (`quarto_project`).") }) })
  )
  return doc
end
