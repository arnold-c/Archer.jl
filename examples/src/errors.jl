## errors: targets that fail, and what a failure does

"The square root of `x`, which fails for a negative `x`."
checked_sqrt(x) = x >= 0 ?
    sqrt(x) :
    throw(DomainError(x, "no square root of a negative number"))

const TABLE = Dict("a" => 1, "b" => 2)

"The value of `key` in a small table; fails for a key it does not have."
lookup(key) = TABLE[key]

describe_lookup(value) = value === nothing ? "no value" : "value $value"

"""
    flaky_connection(name)

Fails on its first call in each Julia session (for each `name`), like a
connection that needs a second try. How many calls there have been is kept in
a file, not in a global, since Archer would track a global's value as code.
"""
function flaky_connection(name)
    marker = joinpath(tempdir(), "archer-examples-$(getpid())-$name")
    isfile(marker) && return "connected"
    touch(marker)
    return error("connection reset by peer (this happens once per session)")
end
