# Run with `include("scripts/figures.jl")`. It reads the `analysis` pipeline
# whatever the session's current pipeline is, and leaves that unchanged.
using Archer
tar_use_locally!(:analysis)

@tar_load report                              # from _targets/analysis/
clean_values = tar_read(:clean; pipeline = :prep)  # from _targets/prep/
println("analysis report: ", report)
println("prep's clean values: ", clean_values)
