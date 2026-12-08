## basics: an input file, a few steps, and an output file

"The numbers in the text file at `path`, separated by whitespace (`NaN` marks a missing one)."
read_numbers(path) = parse.(Float64, split(read(path, String)))

"`xs` without its missing (`NaN`) values."
drop_missing(xs) = filter(!isnan, xs)

"`xs` in other units. Change the factor and `scaled`, `summary` and `summary_file` rebuild."
rescale(xs) = 2 .* xs

"The count, mean and largest value of `xs`."
describe(xs) = (n = length(xs), mean = sum(xs) / length(xs), max = maximum(xs))

"Write `summary` to the text file at `path` and return the path, as a file target must."
function write_summary(summary, path)
    mkpath(dirname(path))
    write(path, join(("$k = $v" for (k, v) in pairs(summary)), "\n") * "\n")
    return path
end
