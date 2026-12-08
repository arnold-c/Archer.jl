# Basics, with functions: `target(name, f)` declares a target, and its
# dependencies are the argument names of `f`. The macro form is in
# ../basics_macros/_targets.jl.
#
#     tar_make(pipeline = :basics_functions)
#
# See examples/README.md for what to try.

using Archer
using ArcherExamples

tar_pipeline(
    # an input file: its consumers rebuild when its contents change
    target(:numbers_file, () -> "data/numbers.txt"; format = :file),
    # `numbers_file` is an argument name, so it is a dependency (a function
    # such as `read_numbers` on its own would depend on its argument `path`)
    target(:numbers, numbers_file -> read_numbers(numbers_file)),
    target(:clean, numbers -> drop_missing(numbers)),
    target(:scaled, clean -> rescale(clean)),
    target(:summary, scaled -> describe(scaled)),
    # an output file: rebuilt when it is deleted or edited
    target(
        :summary_file,
        summary -> write_summary(summary, "output/basics_functions.txt");
        format = :file,
    ),
)
