## Deprecated aliases from 0.2 (scheduled for removal in 0.4)
##
## Uses `Base.depwarn(...; force = true)` so everyday REPL and script users see
## deprecation warnings without passing `--depwarn=yes` (Base.depwarn still
## deduplicates per call site).

macro deprecate_alias(old::Symbol, new::Symbol, zeroarg::Bool = false)
    msg = "`$old` is deprecated, use `$new` instead."
    if zeroarg
        return esc(quote
            export $old
            @noinline function $old()
                Base.depwarn($msg, $(QuoteNode(old)); force = true)
                return $new()
            end
        end)
    end
    return esc(quote
        export $old
        @noinline function $old(args...; kwargs...)
            Base.depwarn($msg, $(QuoteNode(old)); force = true)
            return $new(args...; kwargs...)
        end
    end)
end

# Functions
@deprecate_alias tar_pipeline assemble_pipeline
@deprecate_alias tar_map map_targets
@deprecate_alias tar_combine combine_targets
@deprecate_alias tar_read read_target
@deprecate_alias tar_dot dot_graph
@deprecate_alias tar_visnetwork plot_graph
@deprecate_alias tar_meta target_metadata
@deprecate_alias tar_status target_status
@deprecate_alias tar_list target_list
@deprecate_alias tar_rep replicate_targets
@deprecate_alias tar_map_rep map_replicate_targets
@deprecate_alias tar_quarto quarto_target
@deprecate_alias tar_seed target_seed true
@deprecate_alias tar_destroy destroy_target_store
@deprecate_alias tar_make make_targets
@deprecate_alias tar_outdated outdated_targets
@deprecate_alias tar_invalidate invalidate_targets
@deprecate_alias tar_delete delete_targets
@deprecate_alias tar_prune prune_targets
@deprecate_alias tar_restore restore_targets
@deprecate_alias tar_rerun rerun_target
@deprecate_alias tar_errored errored_targets
@deprecate_alias tar_traceback target_traceback
@deprecate_alias tar_workspace target_workspace
@deprecate_alias tar_progress target_progress
@deprecate_alias tar_poll poll_targets
@deprecate_alias tar_slots target_slots true
@deprecate_alias tar_picker pick_targets
@deprecate_alias tar_manifest target_manifest
@deprecate_alias tar_pipelines pipeline_list
@deprecate_alias tar_use_globally! use_pipeline_globally!
@deprecate_alias tar_use_locally! use_pipeline_locally!
@deprecate_alias tar_cache_info target_cache_info
@deprecate_alias tar_cache_prune prune_target_cache
@deprecate_alias tar_cache_clear clear_target_cache
@deprecate_alias tar_reporter progress_reporter
@deprecate_alias tar_mcmc_reporter mcmc_progress_reporter

# Macros
export @tar_load, @tar_workspace, @map, @rep, @quarto

macro tar_load(args...)
    Base.depwarn(
        "`@tar_load` is deprecated, use `@load_targets` instead.",
        Symbol("@tar_load");
        force = true,
    )
    return var"@load_targets"(__source__, __module__, args...)
end

macro tar_workspace(args...)
    Base.depwarn(
        "`@tar_workspace` is deprecated, use `@target_workspace` instead.",
        Symbol("@tar_workspace");
        force = true,
    )
    return var"@target_workspace"(__source__, __module__, args...)
end

macro map(args...)
    Base.depwarn(
        "`@map` is deprecated, use `@map_targets` instead.",
        Symbol("@map");
        force = true,
    )
    return var"@map_targets"(__source__, __module__, args...)
end

macro rep(args...)
    Base.depwarn(
        "`@rep` is deprecated, use `@replicate_targets` instead.",
        Symbol("@rep");
        force = true,
    )
    return var"@replicate_targets"(__source__, __module__, args...)
end

macro quarto(args...)
    Base.depwarn(
        "`@quarto` is deprecated, use `@quarto_target` instead.",
        Symbol("@quarto");
        force = true,
    )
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
