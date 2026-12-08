## Cues: when a target counts as outdated
##
## `cue` is `:thorough` (every rule), `:always` or `:never`, or one of the cue
## values below.

"Supertype of cue values: [`Cue`](@ref) (including [`cue_age`](@ref) and [`cue_force`](@ref)) and custom rules."
abstract type CueRule end

"""
    Cue(; command = true, code = true, depend = true, file = true,
          age = nothing, force = false)

Thorough checking with optional rules turned off or added: `command = false`
ignores edits to the target's own code (and its seed), `code = false` edits to
the code it calls, `depend = false` changes upstream, and `file = false`
changes to its external files or URLs. `age` (a `Dates.Period`) rebuilds once
the last build is older than `age`, and `force = true` always rebuilds with
reason `:condition`. Rules compose freely, e.g. `Cue(code = false, age = Day(7))`.
Missing or failed targets are always rebuilt.
"""
Base.@kwdef struct Cue <: CueRule
    command::Bool = true
    code::Bool = true
    depend::Bool = true
    file::Bool = true
    age::Union{Nothing, Dates.Period} = nothing
    force::Bool = false
end

"""
    cue_age(age::Dates.Period)

Rebuild the target (reason `:expired`) once its last build is older than `age`,
for scraped or remote data, e.g. `cue = cue_age(Day(7))`.
"""
cue_age(age::Dates.Period) = Cue(; age)

"""
    cue_force(condition::Bool)

Rebuild the target (reason `:condition`) whenever `condition` is true; it is
evaluated when the pipeline is loaded.
"""
cue_force(condition::Bool) = Cue(; force = condition)

"Whether the cue of a target forces a rebuild unconditionally with reason `:condition`."
is_forced(cue::Cue) = cue.force
is_forced(::Any) = false

"Whether the cue of a target checks `rule` (`:command`, `:code`, `:depend` or `:file`)."
checks(cue::Cue, rule::Symbol) = getfield(cue, rule)::Bool
checks(::Any, ::Symbol) = true

"Whether a target built at `built_at` has expired under `cue` at time `now`."
function expired(cue::Cue, built_at::AbstractString, now::Dates.DateTime)
    cue.age === nothing && return false
    built = tryparse(Dates.DateTime, built_at)
    return built === nothing || built + cue.age < now
end
expired(::Any, ::AbstractString, ::Dates.DateTime) = false

@testitem "cues: age, condition and switched-off rules" begin
    using Archer: outdated_reason, open_store, write_object, write_meta, Record, CommandHash
    using Dates
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        built = DateTime(2024, 1, 1)
        good = Record(;
            command_hash = "c1",
            code_hash = "k1",
            dep_hashes = Dict("a" => "h1"),
            value_hash = "v",
            built_at = string(built),
        )
        write_object(s, :m, 1)
        write_meta(s, :m, good)
        reason(
            cue;
            cmd = "c1",
            code = "k1",
            up = "h1",
            now = built + Day(1),
        ) = outdated_reason(
            s,
            target(:m, a -> a; cue),
            CommandHash(cmd, :source),
            code,
            Dict(:a => up);
            seed = "",
            now,
        )
        @test reason(:thorough) === nothing
        @test reason(cue_age(Day(7))) === nothing
        @test reason(cue_age(Day(7)); now = built + Day(8)) == :expired
        @test reason(cue_force(true)) == :condition
        @test reason(cue_force(false)) === nothing
        @test reason(Cue(command = false); cmd = "c2") === nothing
        @test reason(Cue(command = false); code = "k2") == :code_changed
        @test reason(Cue(code = false); code = "k2") === nothing
        @test reason(Cue(depend = false); up = "h2") === nothing
        @test reason(:thorough; up = "h2") == :upstream_changed
    end
    @test_throws "cue must be" target(:x, () -> 1; cue = :sometimes)
end


@testitem "Cue composes rule flags, age, and force in one struct" begin
    using Archer: outdated_reason, open_store, write_object, write_meta, Record, CommandHash
    using Dates
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        built = DateTime(2024, 1, 1)
        rec = Record(;
            command_hash = "cmd",
            code_hash = "old_code",
            value_hash = "v",
            built_at = string(built),
        )
        write_object(s, :a, 1)
        write_meta(s, :a, rec)
        c = Cue(; code = false, age = Day(7))
        t = target(:a, () -> 1; cue = c)
        cmd = CommandHash("cmd", :source)
        # Code change ignored while within age window
        @test outdated_reason(
            s,
            t,
            cmd,
            "new_code",
            Dict{Symbol, String}();
            seed = "",
            now = built + Day(3),
        ) === nothing
        # Expires after age window even with code = false
        @test outdated_reason(
            s,
            t,
            cmd,
            "new_code",
            Dict{Symbol, String}();
            seed = "",
            now = built + Day(10),
        ) === :expired
        # Forced beats everything
        tf = target(:a, () -> 1; cue = Cue(; code = false, force = true))
        @test outdated_reason(
            s,
            tf,
            cmd,
            "new_code",
            Dict{Symbol, String}();
            seed = "",
            now = built + Day(1),
        ) === :condition
    end
end
