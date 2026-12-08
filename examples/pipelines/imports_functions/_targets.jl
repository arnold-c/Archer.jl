# Several pipelines, with functions: a target imported from another pipeline.
# The macro form is in ../imports_macros/_targets.jl.
#
#     make_targets(pipeline = :basics_functions)   # first: builds the target imported here
#     make_targets(pipeline = :imports_functions)
#
# Each pipeline has its own store (`_targets/<name>/`). An import reads the
# other pipeline's stored value and never builds it; its consumers here rebuild
# when it changes there.

using Archer
using ArcherExamples

assemble_pipeline(
    target(:clean; from = :basics_functions),
    target(:largest_two, clean -> sort(clean; rev = true)[1:2]),
)
