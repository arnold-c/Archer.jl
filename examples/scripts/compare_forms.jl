# A script that reads the results of pipelines, as an analysis or figure script
# would. Build both basics pipelines first, then, from the examples project:
#
#     include("scripts/compare_forms.jl")
#
# `tar_use_locally!` picks the pipeline that `tar_read` and `@tar_load` use for
# this file only: once it has run, the session's own choice (`tar_use_globally!`,
# else `default`) is back. Any reading function can also name a pipeline.

using Archer

tar_use_locally!(:basics_macros)
@tar_load summary # from _targets/basics_macros/
from_functions = tar_read(
    :summary;
    pipeline = :basics_functions,
) # from _targets/basics_functions/

println("basics_macros:    ", summary)
println("basics_functions: ", from_functions)
println(summary == from_functions ? "The two forms agree." : "The two forms differ!")
