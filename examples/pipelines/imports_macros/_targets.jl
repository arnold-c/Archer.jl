# Several pipelines, with macros: a target imported from another pipeline. The
# function form is in ../imports_functions/_targets.jl.
#
#     make_targets(pipeline = :basics_macros)   # first: builds the target imported here
#     make_targets(pipeline = :imports_macros)
#
# Each pipeline has its own store (`_targets/<name>/`). An import reads the
# other pipeline's stored value and never builds it; its consumers here rebuild
# when it changes there.

using Archer
using ArcherExamples

@pipeline begin
    @target clean from = :basics_macros
    @target largest_two = sort(clean; rev = true)[1:2]
end
