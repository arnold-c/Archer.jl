const OFFSET = 0

drop_nan(xs) = filter(!isnan, xs) .+ OFFSET
