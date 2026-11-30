using TestItemRunner

@testitem "Code quality (Aqua.jl)" tags = [:quality] begin
    using Aqua
    Aqua.test_all(Targets)
end

# Analyses every method for its declared argument types. Unit tests check the
# calls they make with JETChecks' `@test_call`, which this misses.
@testitem "Code linting (JET.jl)" tags = [:quality] setup = [JETChecks] begin
    if JET_ENABLED
        using JET
        JET.test_package(Targets; target_modules = (Targets,))
    end
end

# `TARGETS_TEST_TAGS=concurrency,verification` runs only the test items with one
# of those tags; CI runs those under one thread and under four this way.
const TAGS = Symbol.(filter!(!isempty, split(get(ENV, "TARGETS_TEST_TAGS", ""), ',')))

@run_package_tests filter = ti -> isempty(TAGS) || any(in(ti.tags), TAGS)
