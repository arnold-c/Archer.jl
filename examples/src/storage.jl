## storage: how values are stored, and when targets are rebuilt (cues)

"A table of `n` rows, as a vector of named tuples."
make_table(n) = [(id = i, value = round(sin(i); digits = 4)) for i in 1:n]

"Write `rows` to the CSV file at `path` and return the path."
function write_csv(rows, path)
    mkpath(dirname(path))
    open(path, "w") do io
        println(io, join(keys(first(rows)), ","))
        foreach(row -> println(io, join(row, ",")), rows)
    end
    return path
end

"The sum of the table's values, slowly, as if it were an expensive simulation."
expensive_total(rows) = (sleep(1); sum(row.value for row in rows))
