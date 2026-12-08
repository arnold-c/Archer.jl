# A script that reads the results of pipelines, as an analysis or figure script
# would. Build both basics pipelines first, then, from the examples project:
#
#     include("scripts/compare_forms.jl")
#
# `use_pipeline_locally!` picks the pipeline that `read_target` and `@load_targets` use for
# this file only: once it has run, the session's own choice (`use_pipeline_globally!`,
# else `default`) is back. Any reading function can also name a pipeline.

using Archer

use_pipeline_locally!(:basics_macros)
@load_targets summary # from _targets/basics_macros/
from_functions = read_target(
    :summary;
    pipeline = :basics_functions,
) # from _targets/basics_functions/

println("basics_macros:    ", summary)
println("basics_functions: ", from_functions)
println(summary == from_functions ? "The two forms agree." : "The two forms differ!")
