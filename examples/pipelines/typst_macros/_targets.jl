# Typst documents, with macros: `@typst_target` compiles `.typ` files using the
# `typst` CLI, statically discovers targets read via `@preview/archer` (or
# `@local/archer` here until published), tracks local `#import`/`#include` files
# via `--deps`, and exposes only the compiled output path via `DocumentFormat`.
# The function form is in ../typst_functions/_targets.jl.
#
#     make_targets(pipeline = :typst_macros)
#
# See examples/README.md for what to try.

using Archer
using ArcherExamples
using JSON # activates ArcherJSONExt (`format = :json`)

const TYPST_ARGS = archer_typst_args(pkgdir(Archer))

@pipeline begin
    @target numbers_file = "data/numbers.txt" format = :file
    @target numbers = read_numbers(numbers_file)
    @target clean = drop_missing(numbers)
    @target scaled = rescale(clean)

    # Structured formats readable directly inside Typst
    @target summary_json = summary_dict(scaled) format = :json
    @target meta_toml = Dict(
        "title" => "Archer.jl Typst Report",
        "pipeline" => "typst_macros",
        "source" => "data/numbers.txt",
    ) format = :toml
    @target notes_yaml = Dict(
        "heading" => "Pipeline reproducibility notes",
        "items" => [
            "Values are loaded directly from the Archer store via `read-target`.",
            "Editing a comment in `report.typ` triggers early cutoff for `report_size`.",
        ],
    ) format = :yaml
    @target exclusions_csv = write_exclusions_csv(
        numbers,
        clean,
        "output/exclusions_macros.csv",
    ) format = :file

    # Dynamic branching target — `read-target("threshold_counts", json)` returns an array
    @target thresholds = [2.0, 4.0, 6.0]
    @target threshold_counts = count_above(scaled, thresholds) pattern = thresholds format = :json

    # Intermediate Typst target: exclusion flowchart compiled to SVG
    @typst_target flowchart = "../../typst/flowchart.typ" output = "../../output/flowchart_macros.svg" typst_args = TYPST_ARGS

    # Final Typst PDF report consuming JSON, TOML, YAML, branching JSON, and `flowchart` SVG
    @typst_target report = "../../typst/report.typ" output = "../../output/report_macros.pdf" typst_args = TYPST_ARGS creation_timestamp = 0

    # Downstream Julia target receives only `"output/report_macros.pdf"` (DocumentFormat)
    @target report_size = filesize(report)
end
