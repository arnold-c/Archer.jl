# Restoring earlier results

A store keeps one value per target: the latest. When you undo an edit (revert a commit,
switch back to a branch, put back a setting), the targets it touched are outdated again and
would be rebuilt, although their earlier values were computed once already. The historical
cache keeps those earlier values, so going back restores them instead of running anything.

The cache is off by default.

## Turning it on

For one call, pass `cache = true` to [`make_targets`](@ref), [`outdated_targets`](@ref),
[`restore_targets`](@ref) and [`read_target`](@ref). For a project, set the `cache` preference
(for example in `LocalPreferences.toml`), and every call uses it:

```toml
[Archer]
cache = true
cache_keep_last = 5        # after each build, keep the 5 latest versions of each target
cache_dir = "/scratch/me/targets-cache"   # optional; default <store>/cache
on_cache = "restore"       # what read_target does with a cached value: "ask" (default), "restore", "warn", "error"
```

With the cache on, every target a build runs is also kept in the cache, under a hash of
everything it was built from: its code, its seed, the values of its upstream targets and its
storage format. Objects are hard-linked where the filesystem allows, so a cached version of
an unchanged value costs no extra space.

## Going back

```julia
make_targets()               # builds with the current code
# ... edit, build, then undo the edit ...
outdated_targets()           # the reverted targets show `:cached` instead of a reason to rebuild
make_targets()               # restores them: `↺ model (cached)`, nothing runs
```

The [`BuildSummary`](@ref) lists them as `restored`. A target downstream of a restored one
is restored too when the cache has the version built from that value, and is rebuilt
otherwise.

[`restore_targets`](@ref) restores every target it can without running anything, and returns
what it restored, what was already up to date (`skipped`) and what has no cached version
(`uncached`, with the reason it is outdated). It takes `names`, `pipeline` and `script` as
`make_targets` does.

Reading a target whose current version is in the cache but not in the store depends on
`on_cache`: `:ask` (the default) offers to run `restore_targets()`, `:restore` does so,
`:warn` warns and returns the value in the store, and `:error` throws. A document a build is
rendering only warns.

## What is cached

Targets whose value is stored as an object, including branching targets. Not cached, and
so always rebuilt when outdated:

- file and URL targets, whose value lives outside the store;
- imports, whose value lives in another pipeline's store;
- targets whose code cannot be hashed, `cue = :always` targets, and `cue_force` targets
  whose condition holds;
- targets rebuilt with `force = true`, or after [`invalidate_targets`](@ref).

## Keeping it small

| Call | Does |
| --- | --- |
| [`target_cache_info`](@ref)`()` | Where the cache is, and how many targets, versions and files it holds, and their size |
| [`prune_target_cache`](@ref)`(; keep_last = 5)` | Keep the 5 most recently used versions of each target, and remove files nothing refers to any more; `dry_run = true` only reports |
| [`clear_target_cache`](@ref)`()` | Empty the cache, after asking; the store is untouched |

With the `cache_keep_last` preference, each build prunes the cache to that many versions
after it finishes. All three take `pipeline` or `store`: each pipeline has its own cache,
in its store unless `cache_dir` says otherwise, and [`destroy_target_store`](@ref) removes it with the
store. Pruning and clearing take the store's lock, so they fail while a build is running.

## Other cache backends

[`LocalTargetCache`](@ref) is the cache in a directory. A [`TargetCache`](@ref) subtype can keep it
elsewhere, for example on a shared server: implement the methods listed in its docstring,
and pass an instance as `cache`.
