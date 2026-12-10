module ArcherDebuggerExt

# Loaded automatically once Debugger.jl is loaded (`using Debugger`):
# enables `debug_target(...; backend = :debugger)` (and `d` inside `pick_errors`)
# with automatic `break_on(:error)` and configurable compilation levels
# (`:trace_guided` by default).

using Debugger: Debugger
using Archer: Archer, compute_debugger_plan, collect_loaded_modules, resolve_failing_method

function Archer.run_target_debugger(
    ::Val{:debugger},
    f,
    args::Vector{Any},
    target_mod::Module,
    ws::Dict{String, Any},
    key::String,
    traceback::Vector{String},
    root::String,
    compile::Symbol,
    stop::Symbol,
)
    JI = Debugger.JuliaInterpreter
    plan = compute_debugger_plan(compile, f, args, traceback, root; target_mod)

    saved_compiled = copy(JI.compiled_modules)
    saved_interpreted = copy(JI.interpreted_methods)
    saved_break_on_error = JI.break_on_error[]
    temp_bp = nothing

    try
        empty!(JI.compiled_modules)
        union!(JI.compiled_modules, plan.compiled_modules)
        empty!(JI.interpreted_methods)
        union!(JI.interpreted_methods, plan.interpreted_methods)
        Debugger.break_on(:error)

        if stop === :failing_frame
            all_mods = collect_loaded_modules(Module[target_mod])
            leaf_m = resolve_failing_method(f, args, traceback, all_mods)
            if leaf_m !== nothing
                push!(JI.interpreted_methods, leaf_m)
                temp_bp = JI.breakpoint(leaf_m)
            end
        end

        frame = Base.invokelatest(JI.enter_call, f, args...)
        frame === nothing && error(
            "Debugger.jl could not enter target `$key` (compile = :$compile); " *
                "try `debug_target($(repr(key)); compile = :all_interpreted)`",
        )
        frame = JI.maybe_step_through_kwprep!(frame)
        frame = JI.maybe_step_through_wrapper!(frame)

        initial_continue = stop !== :entry
        println(
            "Debugging target `$key` with Debugger.jl " *
                "(compile = :$compile, stop = :$stop; type `q` to quit)...",
        )
        flash = Archer.picker_key_flash_seconds()
        flash > 0 && sleep(flash)
        return Debugger.RunDebugger(frame; initial_continue)
    finally
        temp_bp === nothing || JI.remove(temp_bp)
        empty!(JI.compiled_modules)
        union!(JI.compiled_modules, saved_compiled)
        empty!(JI.interpreted_methods)
        union!(JI.interpreted_methods, saved_interpreted)
        saved_break_on_error ? Debugger.break_on(:error) : Debugger.break_off(:error)
    end
end

end
