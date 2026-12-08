const NOISE = 1.0

simulate(mu) = mu + NOISE * randn()
fragile(x) = isfile("fail_$(round(Int, x))") ? error("element $x failed") : 10x
maybe_value() = isfile("fail_maybe") ? error("no value today") : 42
total(xs) = sum(xs)

# fails on the first attempt only (the attempt count lives in a file, not in code)
function flaky()
    n = isfile("attempts") ? parse(Int, read("attempts", String)) : 0
    write("attempts", string(n + 1))
    n == 0 && error("flaky connection")
    return n + 1
end

function noisy_sum(xs)
    length(xs) < 5 && @warn "only $(length(xs)) values"
    return sum(xs)
end
