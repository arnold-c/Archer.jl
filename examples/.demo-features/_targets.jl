using Archer
using CairoMakie
Base.include(@__MODULE__, joinpath(@__DIR__, "features.jl"))

assemble_pipeline(
    target(:mus, () -> [0.0, 10.0, 20.0]),
    target(:sizes, () -> [1, 2]),
    # seeded branches: the same draws however and wherever they are built
    target(:draws, mus -> simulate(mus); pattern = :mus),
    # pattern combinators
    target(:combos, (mus, sizes) -> mus * sizes; pattern = Cross(:mus, :sizes)),
    target(:paired, (mus, sizes) -> (mus, sizes); pattern = Map(Head(:mus, 2), :sizes)),
    target(:sampled, mus -> mus; pattern = Sample(:mus, 2)),
    # batched replication: 2 branches of 5 reps
    replicate_targets(:reps, () -> randn(); batches = 2, reps = 5),
    # error modes and retries
    target(:fragile_fits, mus -> fragile(mus); pattern = :mus, error = :trim),
    target(:maybe, () -> maybe_value(); error = :null),
    target(:uses_maybe, maybe -> maybe === nothing ? "no value" : "value $maybe"),
    target(:flaky, () -> flaky(); retries = 2),
    # warnings are recorded
    target(:noisy, draws -> noisy_sum(draws)),
    # concurrency options
    target(:exclusive, () -> target_slots(); slots = :all),
    target(:on_main, () -> "ran in the calling task"; deployment = :main),
    # cues and formats
    target(:cached_total, mus -> total(mus); cue = Cue(code = false)),
    target(:fast, () -> Dict(:a => [1, 2, 3]); format = :jls);
    seed = 1234,
)
