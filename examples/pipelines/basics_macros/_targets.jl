# Basics, with macros: `@target name = expression` declares a target, and its
# dependencies are the targets the expression refers to. The function form is
# in ../basics_functions/_targets.jl.
#
#     make_targets(pipeline = :basics_macros)
#
# See examples/README.md for what to try.

using Archer
using ArcherExamples

@pipeline begin
    # an input file: its consumers rebuild when its contents change
    @target numbers_file = "data/numbers.txt" format = :file
    @target numbers = read_numbers(numbers_file)
    @target clean = drop_missing(numbers)
    @target scaled = rescale(clean)
    @target summary = describe(scaled)
    # an output file: rebuilt when it is deleted or edited
    @target summary_file = write_summary(summary, "output/basics_macros.txt") format = :file
end
