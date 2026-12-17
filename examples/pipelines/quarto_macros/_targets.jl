# Quarto reports and projects, with macros: `@quarto_target` renders one `.qmd`
# (inheriting shared `_quarto.yml` / `_metadata.yml` settings and tracking Lua
# filters and themes), and `@quarto_project` renders a whole Quarto project
# directory (`_quarto.yml`) as a single target. The function form is in
# ../quarto_functions/_targets.jl.
#
#     make_targets(pipeline = :quarto_macros)
#
# See examples/README.md for what to try.

using Archer
using ArcherExamples

@pipeline begin
    @target numbers_file = "data/numbers.txt" format = :file
    @target numbers = read_numbers(numbers_file)
    @target clean = drop_missing(numbers)
    @target scaled = rescale(clean)
    @target summary = describe(scaled)
    # Single document inside a Quarto project (inherits _quarto.yml, _metadata.yml,
    # output-dir, theme SCSS, and standalone Lua filter)
    @quarto_target summary_report = "../../quarto/reports/chapters/summary.qmd"
    # Whole Quarto website project rendered as one target
    @quarto_project site = "../../quarto/site"
end
