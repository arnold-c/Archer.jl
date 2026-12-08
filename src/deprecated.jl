## Deprecated aliases from 0.2 (scheduled for removal in 0.4)

# Functions
Base.@deprecate tar_pipeline(args...; kwargs...) assemble_pipeline(args...; kwargs...)
Base.@deprecate tar_map(args...; kwargs...) map_targets(args...; kwargs...)
Base.@deprecate tar_combine(args...; kwargs...) combine_targets(args...; kwargs...)
Base.@deprecate tar_read(args...; kwargs...) read_target(args...; kwargs...)
Base.@deprecate tar_dot(args...; kwargs...) dot_graph(args...; kwargs...)
Base.@deprecate tar_visnetwork(args...; kwargs...) plot_graph(args...; kwargs...)
Base.@deprecate tar_meta(args...; kwargs...) target_metadata(args...; kwargs...)
Base.@deprecate tar_status(args...; kwargs...) target_status(args...; kwargs...)
Base.@deprecate tar_list(args...; kwargs...) target_list(args...; kwargs...)
Base.@deprecate tar_rep(args...; kwargs...) replicate_targets(args...; kwargs...)
Base.@deprecate tar_map_rep(args...; kwargs...) map_replicate_targets(args...; kwargs...)
Base.@deprecate tar_quarto(args...; kwargs...) quarto_target(args...; kwargs...)
Base.@deprecate tar_seed() target_seed()
Base.@deprecate tar_destroy(args...; kwargs...) destroy_target_store(args...; kwargs...)
Base.@deprecate tar_make(args...; kwargs...) make_targets(args...; kwargs...)
Base.@deprecate tar_outdated(args...; kwargs...) outdated_targets(args...; kwargs...)
Base.@deprecate tar_invalidate(args...; kwargs...) invalidate_targets(args...; kwargs...)
Base.@deprecate tar_delete(args...; kwargs...) delete_targets(args...; kwargs...)
Base.@deprecate tar_prune(args...; kwargs...) prune_targets(args...; kwargs...)
Base.@deprecate tar_restore(args...; kwargs...) restore_targets(args...; kwargs...)
Base.@deprecate tar_rerun(args...; kwargs...) rerun_target(args...; kwargs...)
Base.@deprecate tar_errored(args...; kwargs...) errored_targets(args...; kwargs...)
Base.@deprecate tar_traceback(args...; kwargs...) target_traceback(args...; kwargs...)
Base.@deprecate tar_workspace(args...; kwargs...) target_workspace(args...; kwargs...)
Base.@deprecate tar_progress(args...; kwargs...) target_progress(args...; kwargs...)
Base.@deprecate tar_poll(args...; kwargs...) poll_targets(args...; kwargs...)
Base.@deprecate tar_slots() target_slots()
Base.@deprecate tar_picker(args...; kwargs...) pick_targets(args...; kwargs...)
Base.@deprecate tar_manifest(args...; kwargs...) target_manifest(args...; kwargs...)
Base.@deprecate tar_pipelines(args...; kwargs...) pipeline_list(args...; kwargs...)
Base.@deprecate tar_use_globally!(args...; kwargs...) use_pipeline_globally!(args...; kwargs...)
Base.@deprecate tar_use_locally!(args...; kwargs...) use_pipeline_locally!(args...; kwargs...)
Base.@deprecate tar_cache_info(args...; kwargs...) target_cache_info(args...; kwargs...)
Base.@deprecate tar_cache_prune(args...; kwargs...) prune_target_cache(args...; kwargs...)
Base.@deprecate tar_cache_clear(args...; kwargs...) clear_target_cache(args...; kwargs...)
Base.@deprecate tar_reporter(args...; kwargs...) progress_reporter(args...; kwargs...)
Base.@deprecate tar_mcmc_reporter(args...; kwargs...) mcmc_progress_reporter(args...; kwargs...)

# Macros
export @tar_load, @tar_workspace, @map, @rep, @quarto

macro tar_load(args...)
    Base.depwarn("`@tar_load` is deprecated, use `@load_targets` instead.", Symbol("@tar_load"))
    return var"@load_targets"(__source__, __module__, args...)
end

macro tar_workspace(args...)
    Base.depwarn(
        "`@tar_workspace` is deprecated, use `@target_workspace` instead.",
        Symbol("@tar_workspace"),
    )
    return var"@target_workspace"(__source__, __module__, args...)
end

macro map(args...)
    Base.depwarn("`@map` is deprecated, use `@map_targets` instead.", Symbol("@map"))
    return var"@map_targets"(__source__, __module__, args...)
end

macro rep(args...)
    Base.depwarn("`@rep` is deprecated, use `@replicate_targets` instead.", Symbol("@rep"))
    return var"@replicate_targets"(__source__, __module__, args...)
end

macro quarto(args...)
    Base.depwarn("`@quarto` is deprecated, use `@quarto_target` instead.", Symbol("@quarto"))
    return var"@quarto_target"(__source__, __module__, args...)
end

# Types
Base.@deprecate_binding Cache TargetCache
Base.@deprecate_binding LocalCache LocalTargetCache

@testitem "deprecated aliases warn and delegate to the new names" begin
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        p = @test_deprecated tar_pipeline(
            target(:a, () -> 10),
            tar_map((x = 1, y = 2)) do v
                target(:b, a -> a + v)
            end,
            tar_rep(:r, () -> rand(); batches = 1, reps = 2),
        )
        @test p isa Archer.Pipeline
        @test [r.name for r in (@test_deprecated tar_manifest(p))] ==
            [r.name for r in target_manifest(p)]
        @test (@test_deprecated tar_list(p)).components == target_list(p).components
        @test occursin("b_x", string(@test_deprecated tar_dot(p; store, root = dir)))
        @test !isempty(@test_deprecated tar_outdated(p; store, root = dir))

        s = @test_deprecated tar_make(p; store, root = dir, io = devnull)
        @test :a in s.built
        @test (@test_deprecated tar_read(:a; store)) == 10
        @test (@test_deprecated tar_status(p; store, root = dir)).status[:a] == :uptodate
        @test !isempty(@test_deprecated tar_meta(; store))
        @test !isempty(@test_deprecated tar_progress(; store))
        @test isempty(@test_deprecated tar_errored(; store))

        # Macros
        m = Module(:DeprecatedMacros)
        Core.eval(m, :(using Archer))
        loaded = @test_deprecated Core.eval(m, :(@tar_load store = $store a; a))
        @test loaded == 10

        # Failing target -> workspace / @tar_workspace / traceback / rerun
        bad_p = assemble_pipeline(
            target(:x, () -> 3),
            target(:boom, x -> error("kaboom $x")),
        )
        bad_store = joinpath(dir, "_bad")
        @test_throws Exception make_targets(bad_p; store = bad_store, root = dir, io = devnull)
        @test !isempty(@test_deprecated tar_errored(; store = bad_store))
        @test !isempty(@test_deprecated tar_traceback(:boom; store = bad_store))
        @test (@test_deprecated tar_workspace(:boom; store = bad_store)) == (x = 3,)
        ws = @test_deprecated Core.eval(m, :(@tar_workspace boom store = $bad_store))
        @test ws == (x = 3,)
        @test Core.eval(m, :x) == 3
        @test_deprecated @test_throws "kaboom 3" tar_rerun(bad_p, :boom; store = bad_store, root = dir)

        # Store & cache management
        @test_deprecated tar_invalidate(; names = :a, store)
        @test_deprecated tar_delete(; names = :a, store)
        @test_deprecated tar_prune(p; store)
        @test Base.isdeprecated(Archer, :Cache)
        @test Base.isdeprecated(Archer, :LocalCache)
        c = LocalCache(joinpath(dir, "cache"))
        @test c isa Cache
        @test c isa LocalTargetCache
        @test (@test_deprecated tar_cache_info(; store, cache = c)).actions == 0
        @test_deprecated tar_cache_prune(; store, cache = c, keep_last = 1)
        @test_deprecated tar_cache_clear(; store, cache = c, ask = false)
        @test (@test_deprecated tar_destroy(; store, ask = false))

        # Seed, slots, reporter, pipelines
        @test Archer.call_target(() -> (@test_deprecated tar_seed()), (), UInt64(42)) == UInt64(42)
        @test Archer.with(() -> (@test_deprecated tar_slots()), Archer.CURRENT_SLOTS => 2) == 2
        @test (@test_deprecated tar_reporter(5)) isa ProgressReporter
        @test isempty(@test_deprecated tar_pipelines(; root = dir, warn = false))
    end
end

@testitem "migrating declarations rebuilds nothing; migrating target body calls rebuilds once" setup = [
    SourceFixtures,
] begin
    # 1. Function-form declarations: tar_pipeline/tar_map/tar_combine/tar_rep -> new names
    mktempdir() do dir
        old_fn = """
        m = tar_map((a = 1, b = 2)) do v
            target(:x, () -> v + 10)
        end
        p = tar_pipeline(
            target(:base, () -> 5),
            m,
            tar_combine(:total, (xs...) -> sum(xs), m.x),
            tar_rep(:draws, base -> base + rand(); batches = 1, reps = 2),
        )
        """
        new_fn = """
        m = map_targets((a = 1, b = 2)) do v
            target(:x, () -> v + 10)
        end
        p = assemble_pipeline(
            target(:base, () -> 5),
            m,
            combine_targets(:total, (xs...) -> sum(xs), m.x),
            replicate_targets(:draws, base -> base + rand(); batches = 1, reps = 2),
        )
        """
        @test !isempty(build_source(old_fn, dir).built)
        @test isempty(outdated_source(new_fn, dir))
        @test isempty(build_source(new_fn, dir).built)
    end

    # 2. Macro-form declarations: @map/@rep -> @map_targets/@replicate_targets
    mktempdir() do dir
        old_macro = """
        p = @pipeline begin
            @target base = 5
            @map((a = 1, b = 2)) do v
                @target x = base + v
            end
            @rep draws = base + rand() batches = 1 reps = 2
        end
        """
        new_macro = """
        p = @pipeline begin
            @target base = 5
            @map_targets((a = 1, b = 2)) do v
                @target x = base + v
            end
            @replicate_targets draws = base + rand() batches = 1 reps = 2
        end
        """
        @test !isempty(build_source(old_macro, dir).built)
        @test isempty(outdated_source(new_macro, dir))
        @test isempty(build_source(new_macro, dir).built)
    end

    # 3. Target-body calls: tar_reporter rebuilds nothing; tar_seed/tar_slots rebuild once
    mktempdir() do dir
        old_body = """
        work(x; progress = nothing) = x + 1
        p = @pipeline begin
            @target untouched = 42
            @target with_prog = work(untouched; progress = tar_reporter(2))
            @target with_seed = tar_seed()
            @target with_slots = tar_slots()
            @target after_seed = with_seed + 1
        end
        """
        new_body = """
        work(x; progress = nothing) = x + 1
        p = @pipeline begin
            @target untouched = 42
            @target with_prog = work(untouched; progress = progress_reporter(2))
            @target with_seed = target_seed()
            @target with_slots = target_slots()
            @target after_seed = with_seed + 1
        end
        """
        @test !isempty(build_source(old_body, dir).built)
        outdated = outdated_source(new_body, dir)
        outdated_names = [o.name for o in outdated]
        @test !(:untouched in outdated_names)
        @test !(:with_prog in outdated_names)
        @test :with_seed in outdated_names
        @test :with_slots in outdated_names
        # Rebuilding once updates the command hash; early cutoff skips after_seed since seed value matches
        rebuilt = build_source(new_body, dir).built
        @test Set(rebuilt) == Set([:with_seed, :with_slots])
        @test isempty(build_source(new_body, dir).built)
    end
end
