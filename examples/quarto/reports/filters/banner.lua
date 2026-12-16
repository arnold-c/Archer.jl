-- Standalone Lua filter tracked automatically by Archer via `filters:` in _quarto.yml.
-- Edit the text below and run `outdated_targets(pipeline = :quarto_macros)` to see
-- `:summary_report` become outdated (`:file_changed`).
function Pandoc(doc)
  table.insert(
    doc.blocks,
    pandoc.Para({ pandoc.Emph({ pandoc.Str("Rendered via Archer.jl with banner.lua.") }) })
  )
  return doc
end
