# Plan: drop the `tar_` prefix

Status: proposed, not started.
Target release: 0.3.0.
At 0.x, a minor version may contain breaking changes.

## Goal

Make the API clean and easy to type, without names that clash with functions users are likely to call themselves.
Names should describe what the function does rather than copy the R `targets` package.

## Decisions

- **Naming rule.**
  Every function and macro that acts on or reports about targets says so in its name, even where the bare verb would be free: `_targets` for a selection or set (`delete_targets(names = ...)`), `_target` or `target_` for a single target (`rerun_target(:x)`, `target_traceback(:x)`).
  Names about something other than targets name that object instead (`use_pipeline_globally!`, `target_cache_info`, `destroy_target_store`, `dot_graph`, `progress_reporter`).
  Three patterns:
  - verb + object, "do X to the targets": `delete_targets`, `rerun_target`, `clear_target_cache`;
  - adjective + `_targets`, "the X targets" (returns targets): `errored_targets`, `outdated_targets`;
  - `target_` + noun, "the target's X" (returns something about a target): `target_traceback`, `target_status`, `target_cache_info`.
- **Macros match their functions** (`map_targets` / `@map_targets`, `quarto_target` / `@quarto_target`, `replicate_targets` / `@replicate_targets`).
  The two block macros, `@pipeline` and `@targets`, are the exception: they are declaration blocks rather than calls, they are what users type at the top of every script, and `@targets` has no matching function.
- **Keep the word "pipeline", but stop exporting the `Pipeline` type.**
  MLJ exports `Pipeline`, so `using Archer, MLJ` makes it ambiguous.
  Users rarely write the type name: scripts use `@pipeline`, and the function form is `assemble_pipeline(...)`.
  `Archer.Pipeline` stays the type, marked `public` (the `public` keyword needs Julia 1.11, so guard it with a version check or `Compat.@compat public Pipeline`, since the compat floor is 1.10).
  The concept, the `pipelines/` directory and the `pipeline = :name` keyword are unchanged.
  Renaming the concept (`Workflow`, `Plan`, `TargetGraph`) was considered and rejected: it would touch the directory layout, a keyword on most functions, and the docs.
- **`assemble_pipeline`, not a `Pipeline(targets...)` constructor.**
  It says what the function does: it collects targets, fragments and `map_targets` results, resolves names across them and checks the result.
  Not "build", which suggests running targets.
  A varargs `Pipeline` constructor would also collide with the struct's default 8-field constructor and with the validating `Pipeline(::Vector{Target}, ...)` method (`src/pipeline.jl:48`).
- **Keep the deprecations.**
  Archer has outside users, so the old names stay as deprecated aliases for one minor release.
- **Every function stays exported.**
  Making some function names `public` only was considered and rejected.
  It would mean two naming rules, `read` would become `Archer.read(:x)` (longer to type), and any `map`/`read` defined in Archer hides Base's for Archer's own ~150 calls.
  `public` also needs Julia 1.11, but the compat floor is 1.10.
- **No CamelCase functions.**
  Julia reads CamelCase as types.
- **Keywords inside blocks** (`@target`, `@map`, `@rep`, `@quarto`) are matched by name and never looked up, so they cannot clash.
  The qualified forms (`Archer.@map`) are not supported inside blocks.

## Name mapping

| Current | Proposed | Reason |
|---|---|---|
| `tar_pipeline` | `assemble_pipeline` | Says what it does; avoids `Base.pipeline` |
| `@pipeline` | unchanged | Block macro; see Decisions |
| `Pipeline` (type) | `Archer.Pipeline`, public, not exported | Avoids MLJ's `Pipeline` |
| `tar_map` | `map_targets` | Avoids `Base.map`; descriptive |
| `@map` | `@map_targets` | Aligns macro with function |
| `tar_combine` | `combine_targets` | Avoids `DataFrames.combine` |
| `tar_read` | `read_target` | Avoids `Base.read`; still unique for Quarto dependency detection |
| `@tar_load` | `@load_targets` | Avoids `@load` (JLD2, BSON) |
| `tar_dot` | `dot_graph` | Avoids `LinearAlgebra.dot` |
| `tar_visnetwork` | `plot_graph` | Descriptive (a Makie plot); pairs with `dot_graph` |
| `tar_meta` | `target_metadata` | Avoids `metadata` (FileIO, DataFrames) and confusion with `Base.Meta` |
| `tar_status` | `target_status` | Avoids `status` (DataStructures); returns `TargetStatus` |
| `tar_list` | `target_list` | Avoids `list` (DataStructures); returns `TargetList` |
| `tar_rep` | `replicate_targets` | Descriptive; follows the naming rule |
| `@rep` | `@replicate_targets` | Aligns macro with function |
| `tar_map_rep` | `map_replicate_targets` | Descriptive; follows the naming rule |
| `tar_quarto` | `quarto_target` | Descriptive |
| `@quarto` | `@quarto_target` | Aligns macro with function |
| `tar_seed` | `target_seed` | `seed()` alone is vague inside target code |
| `tar_destroy` | `destroy_target_store` | Says what is destroyed |
| `tar_make` | `make_targets` | Builds the selected or outdated targets |
| `tar_outdated` | `outdated_targets` | Lists the targets that would rebuild |
| `tar_invalidate` | `invalidate_targets` | Acts on a selection of targets |
| `tar_delete` | `delete_targets` | Acts on a selection of targets |
| `tar_prune` | `prune_targets` | Deletes stored targets no longer in the pipeline |
| `tar_restore` | `restore_targets` | Restores targets from the cache |
| `tar_rerun` | `rerun_target` | Takes one target |
| `tar_errored` | `errored_targets` | Lists the failed targets |
| `tar_traceback` | `target_traceback` | One target's traceback |
| `tar_workspace` | `target_workspace` | One target's (or branch's) arguments |
| `@tar_workspace` | `@target_workspace` | Aligns macro with function |
| `tar_progress` | `target_progress` | Latest status of every target |
| `tar_poll` | `poll_targets` | Polls the targets' progress during a build |
| `tar_slots` | `target_slots` | Slots the running target was given |
| `tar_picker` | `pick_targets` | Picks targets, then runs an action on them |
| `tar_manifest` | `target_manifest` | One row per target |
| `tar_pipelines` | `pipeline_list` | Lists the project's pipelines; pairs with `target_list` |
| `tar_use_globally!` | `use_pipeline_globally!` | Says it chooses a pipeline |
| `tar_use_locally!` | `use_pipeline_locally!` | Says it chooses a pipeline |
| `tar_cache_info` | `target_cache_info` | About the cache of earlier target values |
| `tar_cache_prune` | `prune_target_cache` | Verb + object, as `prune_targets` |
| `tar_cache_clear` | `clear_target_cache` | Verb + object |
| `tar_reporter` | `progress_reporter` | Says what it reports; `reporter` alone is vague |
| `tar_mcmc_reporter` | `mcmc_progress_reporter` | Matches `progress_reporter` |
| `Cache` (type) | `TargetCache` | `Cache` is generic and may clash with other packages |
| `LocalCache` (type) | `LocalTargetCache` | Matches `TargetCache` |
| `target`, `@target`, `@targets` | unchanged | No clash |
| `include_pipeline`, `cue_age`, `cue_force` | unchanged | No clash |

Clashes were checked against Base, Core, the standard libraries, DataStructures and FileIO (Julia 1.13); none of the `_target(s)` names clash.
Those for DataFrames, JLD2 and BSON are from memory.
MLJ's `Pipeline` export is confirmed.

## Open questions

None.

## Steps

Each step is its own revision, with tests passing (`juliati`).

1. **Check the remaining clashes.**
   In a scratch environment, load DataFrames, CSV, JLD2, BSON, Makie, Turing, MLJ and AbstractFFTs, and check every proposed name against what they export.
2. **Error on qualified keywords inside blocks** (behavioral, separate from the rename).
   In `parse_line` (`src/macros.jl:297`), reject `Archer.@map`, `Archer.@target`, `Archer.@rep` and `Archer.@quarto` with "write `@map`, not `Archer.@map`, inside @pipeline/@targets".
   Add a test.
   Today they fall through to the stubs, which wrongly say the macro is not inside a block.
3. **Rename the implementations** (structural): definitions, exports in `src/Archer.jl`, internal calls, docstrings, error messages and tests.
   `tar_pipeline` becomes `assemble_pipeline` and `tar_pipelines` becomes `pipeline_list`.
   Remove `Pipeline` from the exports and mark it `public` (version-guarded for Julia 1.10).
4. **Accept both names where names are matched as text:**
   - the Quarto scanner (`src/quarto.jl:191`, `:203`): `read_target` and `@load_targets`, as well as `tar_read` and `@tar_load`;
   - the progress functions left out of hashing (`src/hashing.jl:216`): `progress_reporter` and `mcmc_progress_reporter`, as well as `tar_reporter` and `tar_mcmc_reporter`;
   - keywords inside blocks (`parse_line`): `@map_targets`, `@replicate_targets` and `@quarto_target`, as well as `@map`, `@rep` and `@quarto`, with a deprecation warning.
5. **Deprecated aliases** in `src/deprecated.jl`:
   - functions: `Base.@deprecate tar_read(args...; kwargs...) read_target(args...; kwargs...)`, one line each;
   - macros: written by hand, calling `Base.depwarn` and then the new macro (`var"@load_targets"(__source__, __module__, args...)`);
   - types: `Base.@deprecate_binding Cache TargetCache`, and the same for `LocalCache`;
   - `Pipeline` cannot be deprecated this way, since its name does not change; code that names the type writes `Archer.Pipeline` from 0.3.
     Say so in the CHANGELOG;
   - warnings show only under `--depwarn=yes`, which `Pkg.test` turns on.
     Use `force = true` if every user should see them.
6. **Test migration rebuilds.**
   Changing `tar_map`/`tar_pipeline` to the new names in declarations should not rebuild anything.
   Changing calls inside target code (`tar_seed`, `tar_slots`) changes that code's hash and rebuilds those targets once.
   Document this in the CHANGELOG.
7. **Docs and examples:** README, `docs/src` (guide, tutorial, examples, API page), `examples/` pipelines and their READMEs.
   `plan.md`: record the naming decision and add a note that earlier phases use the old names.
8. **CHANGELOG** (0.3.0): the renames table, the deprecation period, `Pipeline` no longer being exported (write `Archer.Pipeline`), and the one-time rebuild for targets whose code calls renamed functions.

## Later (0.4.0)

Remove `src/deprecated.jl` and the old names accepted in step 4.
