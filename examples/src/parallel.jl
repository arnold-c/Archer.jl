## parallel: running independent targets and branches at the same time

"`x` squared, slowly, as if it were a model fit that takes half a second."
slow_square(x) = (sleep(0.5); x^2)

"Stands in for code that must not run alongside itself, such as a call into a library that is not thread-safe."
not_thread_safe() = "ran in the task that called make_targets"
