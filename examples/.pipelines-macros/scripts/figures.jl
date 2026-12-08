# Run with `include("scripts/figures.jl")`. It reads the `analysis` pipeline
# whatever the session's current pipeline is, and leaves that unchanged.
using Archer
use_pipeline_locally!(:analysis)

@load_targets report                              # from _targets/analysis/
clean_values = read_target(:clean; pipeline = :prep)  # from _targets/prep/
println("analysis report: ", report)
println("prep's clean values: ", clean_values)
